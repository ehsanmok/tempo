---
title: Tutorial
section: Guides
order: 0
summary: Practical patterns for timestamps, monotonic deadlines, civil calendar arithmetic, and hashing in Mojo collections.
---

# Tutorial

## Picking the right type

`tempo` separates physical instants, monotonic measurements, and human calendar values into distinct types so bugs like subtracting wall clocks across an NTP jump or adding 24 hours across a DST switch are impossible to miss:

- Need to record *when* an event occurred in logs, databases, or APIs? Use **`Timestamp`** (UTC).
- Need to measure *how long* something took or enforce a timeout? Use **`Instant`** + **`Duration`**.
- Need a calendar date or recurring local time without a timezone (birthdays, invoice due dates, store opening hours)? Use **`Date`**, **`Time`**, or **`DateTime`**.
- Need a local wall-clock time anchored to an IANA region with DST rules? Use **`ZonedDateTime`**.

## Monotonic deadlines and coarse clocks

Use `Instant` for latency measurement and retry loops because `CLOCK_MONOTONIC` never steps backward during NTP adjustments:

```mojo
from tempo import Duration, Instant, sleep


def poll_with_timeout() -> Bool:
    var deadline = Instant.now() + Duration.from_millis(250)
    while not deadline.is_past():
        if check_ready():
            return True
        sleep(Duration.from_millis(5))
    return False
```

For ultra-high-frequency logging or rate limiting where ~1–4 ms tick granularity is enough, `Timestamp.now_coarse()` and `Instant.now_coarse()` call Linux's `CLOCK_*_COARSE` vDSO clock in **3.5 ns** (~6x faster than fine-grained `clock_gettime`) and automatically fall back to the fine clock on macOS.

## Civil calendar math with month-end clamping

`Date.add_months` and `Date.add_years` clamp overflowing days to the target month's last valid day rather than rolling into the following month:

```mojo
from tempo import Date, Weekday


def calendar_examples() raises:
    var jan31 = Date.new(2026, 1, 31)
    print(jan31.add_months(1))          # 2026-02-28
    print(Date.new(2024, 1, 31).add_months(1))  # 2024-02-29 (leap year)
    print(Date.new(2024, 2, 29).add_years(1))   # 2025-02-28

    print(jan31.start_of_month())       # 2026-01-01
    print(jan31.end_of_month())         # 2026-01-31
    print(jan31.next_weekday(Weekday.MONDAY))   # 2026-02-02

    # ISO 8601 week dates
    var iw = Date.new(2021, 1, 1).iso_week()    # (2020, 53, Weekday.FRIDAY)
    var back = Date.from_iso_week(iw[0], iw[1], iw[2])
    print(back)                         # 2021-01-01
```

## Using `tempo` values as `Dict` keys

`Timestamp`, `Duration`, `Instant`, `Date`, `Time`, `DateTime`, `Weekday`, `Offset`, and `ZonedDateTime` all implement `Equatable`, `Comparable`, and `Hashable`:

```mojo
from std.collections import Dict
from tempo import Duration, Timestamp


def bucket_events(ts: Timestamp) -> Timestamp:
    return ts.truncate_to_minutes()


def count_per_minute(events: List[Timestamp]) -> Dict[Timestamp, Int]:
    var counts = Dict[Timestamp, Int]()
    for i in range(len(events)):
        var bucket = bucket_events(events[i])
        if bucket in counts:
            counts[bucket] = counts[bucket] + 1
        else:
            counts[bucket] = 1
    return counts^
```
