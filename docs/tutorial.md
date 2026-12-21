---
title: Tutorial
section: Guides
order: 0
summary: Complete walkthrough of tempo's core types, monotonic deadlines, civil calendars, IANA DST scheduling, collections, and zero-allocation codecs.
---

# Tutorial

This tutorial walks through every part of `tempo`, from UTC wall-clock instants and monotonic deadlines to civil calendar math, IANA DST scheduling, `Dict` bucketing, and zero-allocation formatting. Every example imports only from `tempo` and the Mojo standard library.

## 1. Choosing the right type

`tempo` separates physical instants, monotonic measurements, and human calendar values into distinct structs. Keeping them apart prevents two common classes of bugs: measuring elapsed time across a backwards NTP wall-clock jump, and adding 24 physical hours when you meant "same wall-clock time tomorrow" across a DST switch.

- Use `Timestamp` (16 bytes, UTC nanoseconds) to record when an event happened in logs, wire protocols, or databases.
- Use `Instant` + `Duration` (16 bytes each) to time code, enforce timeouts, and sleep.
- Use `Date`, `Time`, `DateTime`, and `Weekday` for explicitly naive calendar values that have no timezone (birthdays, billing dates, daily opening hours).
- Use `Offset` (4 bytes) when you only need a fixed UTC offset such as `+05:30`.
- Use `TimeZone` + `ZonedDateTime` when you need a local wall clock tied to an IANA zone with historical and post-2038 DST rules.

## 2. Working with UTC timestamps

`Timestamp` represents a UTC instant with nanosecond resolution stored as normalized `(Int64, Int32)`. Construct one from the host clock, from Unix epochs, from validated UTC calendar fields, or from a parsed string:

```mojo
from tempo import Duration, Offset, Timestamp


def timestamp_basics() raises:
    var now = Timestamp.now()
    var coarse = Timestamp.now_coarse()  # 3.5 ns Linux CLOCK_REALTIME_COARSE

    var from_ms = Timestamp.from_unix_ms(1_775_485_800_123)
    var from_utc = Timestamp.from_utc(2026, 4, 6, 14, 30, 0, 123_000_000)
    print(from_ms == from_utc)  # True

    # Arithmetic with Duration
    var expires = from_utc + Duration.from_minutes(15)
    var span = expires.since(from_utc)
    print("expires:", expires.format_iso8601(), "in", span)

    # Truncation for time-series buckets
    print("minute bucket:", from_utc.truncate_to_minutes())
    print("day bucket:   ", from_utc.truncate_to_days())

    # Project into a fixed offset without loading TZif
    var ist = Offset.from_hours_minutes(5, 30)
    print("IST RFC 3339: ", from_utc.format_rfc3339(offset=ist))
```

Pre-1970 timestamps work cleanly too: `Timestamp.from_unix_ms(-500)` stores `_secs = -1` and `_nsecs = 500_000_000`, so ordering and subtraction stay branchless across the Unix epoch.

## 3. Signed durations and codecs

`Duration` stores a signed nanosecond span. All arithmetic is normalized so `0 <= raw_nsecs() < 1_000_000_000`, while the signed accessors `secs()` and `subsec_nanos()` truncate toward zero. The Lean 4 theorem `Tempo.Duration.secs_subsec_identity` proves that `d.secs() * 1_000_000_000 + Int64(d.subsec_nanos()) == d.nanos()` holds for every positive and negative duration.

```mojo
from tempo import Duration


def duration_basics() raises:
    var d1 = Duration.from_hours(2) + Duration.from_minutes(30) + Duration.from_millis(500)
    print("compact:", d1)                    # 2h30m0.5s
    print("ISO:    ", d1.format_iso8601())   # PT2H30M0.5S
    print("millis: ", d1.millis())           # 9000500

    # Parse Go-style compact strings or ISO 8601 durations
    var parsed = Duration.parse("1d2h30m45.25s")
    var iso = Duration.parse_iso8601("P1DT2H30M45.25S")
    print("equal:", parsed == iso)           # True

    # Negative durations truncate toward zero in secs() and subsec_nanos()
    var neg = Duration.from_millis(-1_500)
    print(neg.secs(), neg.subsec_nanos())    # -1 -500000000

    # Compile-time duration literal (zero runtime parsing cost)
    comptime DEFAULT_TIMEOUT = Duration.parse_comptime["5m30s"]()
    print("default timeout secs:", DEFAULT_TIMEOUT.secs())
```

Both `Duration.parse` and `Duration.parse_iso8601` guard against `Int128` and `Int64` overflow, raising an `Error` on oversized inputs such as `"9223372036854775808s"` instead of silently wrapping.

## 4. Monotonic stopwatches, deadlines, and `sleep()`

Wall clocks jump backwards or forwards when NTP adjusts system time. Use `Instant` (`CLOCK_MONOTONIC`) whenever you measure latency or enforce a timeout:

```mojo
from tempo import Duration, Instant, sleep


def poll_with_deadline(budget: Duration) -> Bool:
    var started = Instant.now()
    var deadline = started + budget

    while not deadline.is_past():
        if check_ready():
            print("ready after", started.elapsed())
            return True
        var left = deadline.remaining()
        var step = Duration.from_millis(5)
        sleep(step if step < left else left)

    return False
```

`sleep()` retries POSIX `nanosleep` automatically if a signal interrupts it (`EINTR`). For high-frequency rate limiters or metrics loops where 1 to 4 ms resolution is enough, `Instant.now_coarse()` and `Timestamp.now_coarse()` read Linux's `CLOCK_*_COARSE` vDSO clock in 3.5 ns (about 6x faster than fine-grained `clock_gettime`) and fall back to the fine clock on macOS.

## 5. Naive civil calendars (`Date`, `Time`, `DateTime`, `Weekday`)

Civil types carry no timezone and never apply DST shifts. Under the hood, `Date` uses branchless Neri-Schneider Euclidean Affine Function (EAF) math, proved bijective in `formal/Tempo/Calendar.lean` across ±400 million years and exhaustively tested across all 3,652,425 days from `0000-01-01` through `9999-12-31`.

`Date.add_months` and `Date.add_years` clamp overflowing day numbers to the target month's last valid day:

```mojo
from tempo import Date, DateTime, Duration, Time, Weekday


def civil_calendar_examples() raises:
    var jan31 = Date.new(2026, 1, 31)
    print(jan31.add_months(1))                    # 2026-02-28
    print(Date.new(2024, 1, 31).add_months(1))    # 2024-02-29 (leap year)
    print(Date.new(2024, 2, 29).add_years(1))     # 2025-02-28

    print("quarter:   ", jan31.quarter())         # 1
    print("month span:", jan31.start_of_month(), "to", jan31.end_of_month())
    print("next Mon:  ", jan31.next_weekday(Weekday.MONDAY))  # 2026-02-02

    # ISO 8601 week dates
    var iw = Date.new(2021, 1, 1).iso_week()      # (2020, 53, Weekday.FRIDAY)
    var back = Date.from_iso_week(iw[0], iw[1], iw[2])
    print("round-trip:", back)                    # 2021-01-01

    # Combine Date and Time into a naive DateTime
    var meeting = DateTime.new(2026, 4, 6, 9, 30, 0)
    var moved = meeting.add_duration(Duration.from_hours(3))
    print("naive meeting:", moved.format_iso8601())  # 2026-04-06T12:30:00

    # Compile-time civil constants
    comptime CUTOFF = Date.parse_comptime["2026-12-31"]()
    comptime OPEN_TIME = Time.parse_comptime["08:30:00"]()
    print("cutoff:", CUTOFF, "opens:", OPEN_TIME)
```

## 6. IANA timezones, DST disambiguation, and RFC 9557

`TimeZone.load` parses compiled RFC 8536 TZif v1/v2/v3 files directly from the host's IANA zoneinfo directory in pure Mojo, storing the transition table in an `ArcPointer[TzifData]` so attaching a zone to a `ZonedDateTime` costs one atomic refcount increment (26.0 ns total for `ZonedDateTime.from_timestamp`).

```mojo
from tempo import (
    DateTime,
    Disambiguation,
    Duration,
    TimeZone,
    Timestamp,
    ZonedDateTime,
)


def timezone_and_dst_examples() raises:
    var ny = TimeZone.load("America/New_York")
    var tokyo = TimeZone.load("Asia/Tokyo")

    # Convert a UTC instant across zones
    var ts = Timestamp.parse_rfc3339("2026-07-15T12:00:00Z")
    var ny_dt = ZonedDateTime.from_timestamp(ts, ny)
    var tokyo_dt = ny_dt.in_zone(tokyo)
    print("NY:   ", ny_dt.format_rfc9557())     # 2026-07-15T08:00:00-04:00[America/New_York]
    print("Tokyo:", tokyo_dt.format_rfc9557())  # 2026-07-15T21:00:00+09:00[Asia/Tokyo]

    # Spring-forward gap: 2026-03-08 02:30 does not exist in New York
    var gap = DateTime.new(2026, 3, 8, 2, 30, 0)
    var pushed = ZonedDateTime.from_civil(gap, ny, Disambiguation.COMPATIBLE)
    var pulled = ZonedDateTime.from_civil(gap, ny, Disambiguation.EARLIER)
    print("gap COMPATIBLE:", pushed.format_rfc9557())  # 03:30:00-04:00
    print("gap EARLIER:   ", pulled.format_rfc9557())  # 01:30:00-05:00

    # Fall-back fold: 2026-11-01 01:30 occurs twice (EDT then EST)
    var fold = DateTime.new(2026, 11, 1, 1, 30, 0)
    var first = ZonedDateTime.from_civil(fold, ny, Disambiguation.EARLIER)
    var second = ZonedDateTime.from_civil(fold, ny, Disambiguation.LATER)
    print("fold separation:", second.since(first))     # 1h0m0s

    # Physical (+ Duration) vs civil (add_days) across spring-forward
    var noon_sat = ZonedDateTime.from_civil(DateTime.new(2026, 3, 7, 12, 0, 0), ny)
    print("+ 24h physical:", (noon_sat + Duration.from_hours(24)).format_rfc9557())  # 13:00-04:00
    print("+ 1d civil:    ", noon_sat.add_days(1).format_rfc9557())                  # 12:00-04:00

    # RFC 9557 IXDTF round-trip (verifies offset against the IANA zone)
    var wire = pushed.format_rfc9557()
    var restored = ZonedDateTime.parse_rfc9557(wire)
    print("restored instant equal:", restored.timestamp() == pushed.timestamp())
```

See [TimeZones & DST](timezones-and-dst.md) for POSIX TZ post-2038 rules, southern-hemisphere zones, RFC 9557 critical flags, and `Z` / `-00:00` instant projection.

## 7. Using `tempo` values in `Dict` and `Set`

`Timestamp`, `Duration`, `Instant`, `Date`, `Time`, `DateTime`, `Weekday`, `Offset`, and `ZonedDateTime` all implement `Equatable`, `Comparable`, and `Hashable`. `Timestamp` hashes in 2.18 ns:

```mojo
from std.collections import Dict
from tempo import Timestamp


def count_per_minute(events: List[Timestamp]) -> Dict[Timestamp, Int]:
    var counts = Dict[Timestamp, Int]()
    for i in range(len(events)):
        var bucket = events[i].truncate_to_minutes()
        if bucket in counts:
            counts[bucket] = counts[bucket] + 1
        else:
            counts[bucket] = 1
    return counts^
```

## 8. Non-raising validation and zero-allocation hot paths

When parsing untrusted external strings in tight loops, prefer the `try_parse_*` methods that return `Optional[T]` with no exception overhead. When writing timestamps into network buffers or log lines, use `to_iso8601_bytes()`, `to_http_date_bytes()`, or `format_iso8601_into(buf)` to avoid `String` heap allocation completely:

```mojo
from tempo import Timestamp


def parse_and_format_hot(raw: StringSpan) -> Bool:
    var maybe = Timestamp.try_parse_rfc3339(raw)
    if not maybe:
        return False

    var ts = maybe.value()

    # 10.9 ns stack-only ISO 8601 bytes (Tuple[Array[UInt8, 40], Int])
    var iso_buf = ts.to_iso8601_bytes()
    var iso_len = iso_buf[1]

    # 16.9 ns fixed 29-byte RFC 9110 IMF-fixdate (Array[UInt8, 29])
    var http_buf = ts.to_http_date_bytes()

    # Or write straight into a caller-owned Span[UInt8] (len >= 40)
    var scratch = Array[UInt8, 64](fill=0)
    var span = Span(scratch)
    var written = ts.format_iso8601_into(span)

    return iso_len >= 20 and len(http_buf) == 29 and written == iso_len
```

## Where to go next

- [Parsing & Formatting](parsing-and-formatting.md) covers strict RFC 3339 vs. ISO 8601, leap seconds, RFC 9110 HTTP-date, RFC 5322 email dates, and all `strftime`/`strptime` directives.
- [TimeZones & DST](timezones-and-dst.md) covers TZif internals, POSIX TZ rules, and RFC 9557 IXDTF suffix tags.
- [Formal Verification](formal-verification.md) explains the Lean 4 specs, differential oracle, and mutation suite that verify every codec and calendar invariant shown above.
