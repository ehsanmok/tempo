---
title: TimeZones & DST
section: Guides
order: 2
summary: Pure-Mojo RFC 8536 TZif loading, POSIX TZ rules for post-2038 DST, gap and fold disambiguation, and RFC 9557 IXDTF serialization.
---

# Timezones and DST

`tempo/tzif.mojo` implements a pure-Mojo RFC 8536 TZif (v1, v2, and v3) binary parser and POSIX TZ rule engine. It reads compiled IANA zone files directly from `$TZDIR`, `/usr/share/zoneinfo`, or `/var/db/timezone/zoneinfo` without calling libc `tzset()`, without touching process-wide environment variables, and with full post-2038 DST coverage via TZif v2/v3 footers.

## Loading and sharing `TimeZone`

```mojo
from tempo import Offset, TimeZone, Timestamp, ZonedDateTime

# Zero-allocation inline fast paths
var utc = TimeZone.utc()
var ist = TimeZone.fixed(Offset.from_hours_minutes(5, 30), "IST")

# IANA database lookup (path-traversal validation rejects "..", leading "/", "\")
var ny = TimeZone.load("America/New_York")
var tokyo = TimeZone.load("Asia/Tokyo")
var lord_howe = TimeZone.load("Australia/Lord_Howe")  # 30-minute DST shift

# Host local timezone (inspects $TZ, /etc/localtime symlink, or raw /etc/localtime)
var local = TimeZone.local()

# Direct POSIX TZ rule or raw TZif bytes (useful for embedded or sandboxed targets)
var posix_us = TimeZone.from_posix_tz("EST5EDT,M3.2.0,M11.1.0", "US/Eastern")
```

`TimeZone` stores its parsed `TzifData` behind an `ArcPointer[TzifData]`. Copying a `TimeZone` into a `ZonedDateTime` executes one atomic refcount increment, keeping `ZonedDateTime.from_timestamp(ts, ny)` at 26.0 ns.

### RFC 8536 validation guarantees

`TzifData.parse` rejects malformed or crafted TZif payloads before allocating transition tables. Every check is formally proved in `formal/Tempo/Tzif.lean` (`parseTzif_valid`):

- Version byte must be `0x00` (v1), `'2'`, or `'3'`, and v2/v3 second headers must match the v1 version byte.
- Header counts are checked against payload length before computing offsets to prevent integer overflow.
- `typecnt >= 1`, `charcnt >= 1`, `isstdcnt` in `{0, typecnt}`, and `isutcnt` in `{0, typecnt}`.
- The designation array must end with a NUL byte (`chars[charcnt - 1] == 0x00`, RFC 8536 section 3.2).
- Transition timestamps must be strictly ascending, `isdst` must be `0` or `1`, `utoff` must lie in `[-86399, 86399]` (excluding `Int32.MIN`), and `desig < charcnt`.
- Trailing POSIX TZ footers must be newline-terminated (RFC 8536 section 3.3), and both standard and DST offsets must lie within `[-86399, 86399]`.

## DST gap and fold disambiguation

When converting a naive civil `DateTime` into a `ZonedDateTime`, a local wall-clock time can correspond to 0 physical instants (a spring-forward gap) or 2 physical instants (a fall-back fold). `tempo` implements all four standard `Disambiguation` modes used by TC39 Temporal and Rust `jiff`, proved in `formal/Tempo/Disambiguation.lean`:

![DST civil-to-instant resolution and disambiguation](diagrams/dst-resolution.excalidraw.svg)

| Mode | Spring-forward gap (`2026-03-08 02:30` NY) | Fall-back fold (`2026-11-01 01:30` NY) |
|---|---|---|
| `Disambiguation.COMPATIBLE` (default) | Push forward to `03:30-04:00` (EDT) | First occurrence: `01:30-04:00` (EDT) |
| `Disambiguation.EARLIER` | Pull back to `01:30-05:00` (EST) | First occurrence: `01:30-04:00` (EDT) |
| `Disambiguation.LATER` | Push forward to `03:30-04:00` (EDT) | Second occurrence: `01:30-05:00` (EST) |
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

On `ZonedDateTime`, operators and calendar methods follow two distinct rules:

- `zdt + Duration` adds exact physical elapsed time. Adding `Duration.from_hours(24)` across a 23-hour spring-forward day moves `12:00 EST` to `13:00 EDT`.
- `zdt.add_days(1)`, `add_months(1)`, and `add_years(1)` preserve civil wall-clock time (`12:00 EST` becomes `12:00 EDT`, 23 physical hours later) and resolve any resulting gap or fold through `Disambiguation`.

## RFC 9557 IXDTF serialization and parsing

`format_rfc9557()` and `parse_rfc9557()` handle Internet Extended Date/Time Format (RFC 9557) strings carrying both an RFC 3339 timestamp and bracketed timezone or suffix-tag annotations. Behavior is formally proved in `formal/Tempo/Rfc9557.lean`:

- Critical timezone flags (`[!America/New_York]`, `[!+05:30]`) and strict 6-byte `±HH:MM` bracketed numeric offsets are supported; malformed offsets like `[+0530]` or `[+05:30:00]` are rejected.
- Per RFC 9557 section 4.3, `Z` and `-00:00` indicate an exact UTC instant with an unspecified local offset, so `parse_rfc9557` projects that instant into the bracketed IANA zone. Any explicit numeric offset (such as `-05:00`) must match the zone's actual offset at that instant, or parsing raises an `Error`.
- Trailing suffix tags `[key=value]` and `[!key=value]` are validated against the RFC 9557 section 3.1 ABNF. Valid non-critical tags are ignored, `[!u-ca=iso8601]` and `[!u-ca=gregory]` are accepted, and unknown critical tags raise an `Error`.

```mojo
var wire = shifted.format_rfc9557()
# "2026-03-08T03:30:00-04:00[America/New_York]"

var restored = ZonedDateTime.parse_rfc9557(wire)

# RFC 9557 section 4.3: Z projects the exact UTC instant into America/New_York
var projected = ZonedDateTime.parse_rfc9557(
    "2026-07-04T12:00:00Z[!America/New_York][u-ca=iso8601]"
)
print(projected.format_rfc9557())  # 2026-07-04T08:00:00-04:00[America/New_York]
```
