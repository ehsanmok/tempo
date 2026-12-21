---
title: TimeZones & DST
section: Guides
order: 2
summary: Pure-Mojo RFC 8536 TZif loading, POSIX TZ rules for post-2038 DST, gap and fold disambiguation, and RFC 9557 IXDTF serialization.
---

# TimeZones & DST

`tempo` ships a pure-Mojo **RFC 8536 TZif (v1/v2/v3)** binary parser and **POSIX TZ rule engine** in `tempo/tzif.mojo`. It reads the operating system's compiled IANA database directly from `$TZDIR`, `/usr/share/zoneinfo`, or `/var/db/timezone/zoneinfo` — no libc `tzset()` global locks, no environment mutation, and full post-2038 DST coverage via TZif v2/v3 footers.

## Loading and sharing `TimeZone`

```mojo
from tempo import Offset, TimeZone, Timestamp, ZonedDateTime

# Zero-allocation inline fast paths
var utc = TimeZone.utc()
var ist = TimeZone.fixed(Offset.from_hours_minutes(5, 30), "IST")

# IANA database lookup (strict path-traversal validation rejects "..", leading "/", "\")
var ny = TimeZone.load("America/New_York")
var tokyo = TimeZone.load("Asia/Tokyo")
var lord_howe = TimeZone.load("Australia/Lord_Howe")  # 30-minute DST shift!

# Host local timezone (inspects $TZ, /etc/localtime symlink, or raw /etc/localtime)
var local = TimeZone.local()

# Direct POSIX TZ rule or raw TZif bytes (great for embedded/sandboxed targets)
var posix_us = TimeZone.from_posix_tz("EST5EDT,M3.2.0,M11.1.0", "US/Eastern")
```

Internally, `TimeZone` stores its parsed `TzifData` behind an `ArcPointer[TzifData]`. Copying a `TimeZone` into a `ZonedDateTime` performs a single atomic refcount increment — `ZonedDateTime.from_timestamp(ts, ny)` completes in **26.0 ns**.

## DST Gap & Fold Disambiguation

When constructing a `ZonedDateTime` from a naive civil `DateTime`, a local wall-clock time can map to **0 instants** (a spring-forward gap) or **2 instants** (a fall-back fold). `tempo` models all four standard `Disambiguation` policies (matching TC39 Temporal and Rust `jiff`):

![DST civil-to-instant resolution and disambiguation](diagrams/dst-resolution.excalidraw.svg)

| Mode | Spring-Forward Gap (`2026-03-08 02:30` NY) | Fall-Back Fold (`2026-11-01 01:30` NY) |
|---|---|---|
| `Disambiguation.COMPATIBLE` *(default)* | Push forward → `03:30-04:00` (EDT) | First occurrence → `01:30-04:00` (EDT) |
| `Disambiguation.EARLIER` | Pull back → `01:30-05:00` (EST) | First occurrence → `01:30-04:00` (EDT) |
| `Disambiguation.LATER` | Push forward → `03:30-04:00` (EDT) | Second occurrence → `01:30-05:00` (EST) |
| `Disambiguation.REJECT` | Raises `Error` | Raises `Error` |

```mojo
from tempo import DateTime, Disambiguation, TimeZone, ZonedDateTime

var ny = TimeZone.load("America/New_York")

# Spring-forward gap: 02:00 EST jumps straight to 03:00 EDT
var gap = DateTime.new(2026, 3, 8, 2, 30, 0)
var shifted = ZonedDateTime.from_civil(gap, ny, Disambiguation.COMPATIBLE)
print(shifted)  # 2026-03-08T03:30:00-04:00[America/New_York]

# Fall-back fold: 01:30 occurs twice (EDT then EST)
var fold = DateTime.new(2026, 11, 1, 1, 30, 0)
var first = ZonedDateTime.from_civil(fold, ny, Disambiguation.EARLIER)
var second = ZonedDateTime.from_civil(fold, ny, Disambiguation.LATER)
print(second - first)  # 1h0m0s
```

## Physical vs. civil arithmetic across DST

On `ZonedDateTime`, operators and calendar methods intentionally behave differently:

- **`zdt + Duration`** adds exact physical elapsed time: adding `Duration.from_hours(24)` across a 23-hour spring-forward day moves `12:00 EST` to `13:00 EDT`.
- **`zdt.add_days(1)` / `add_months(1)` / `add_years(1)`** preserve civil wall-clock time (`12:00 EST` → `12:00 EDT`, 23 physical hours elapsed) and re-resolve through `Disambiguation`.

## RFC 9557 IXDTF round-trips

`format_rfc9557()` and `parse_rfc9557()` serialize and validate Internet Extended Date/Time Format strings carrying both the exact numeric offset and the IANA bracket annotation:

```mojo
var wire = shifted.format_rfc9557()
# "2026-03-08T03:30:00-04:00[America/New_York]"

var restored = ZonedDateTime.parse_rfc9557(wire)
# Raises if the embedded offset disagrees with America/New_York at that instant!
```
