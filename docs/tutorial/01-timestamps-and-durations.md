---
title: 1. Timestamps and durations
section: Tutorial
order: 1
summary: Record when something happened, measure the span between two instants, and pick the right tempo type.
---

# 1. Timestamps and durations

A program that logs events or expires tokens needs two things: a point in time and a length of time. In `tempo` they are separate types, `Timestamp` and `Duration`, so you cannot add two points together by accident.

## Picking a type

![Which tempo type to use](../diagrams/choose-a-type.excalidraw.svg)

Start from the question you are asking. "When did this happen?" is a `Timestamp`, a point on the UTC timeline. "How long did it take?" is measured with `Instant`, the subject of [chapter 2](02-monotonic-clock.md). A date on a calendar with no time zone, such as a birthday, is a civil type ([chapter 3](03-civil-dates-and-times.md)). A wall clock in a named place is `ZonedDateTime` ([chapter 5](05-time-zones-and-dst.md)). `Duration` is the span between any two points.

## A token that expires

```mojo
from tempo import Duration, Offset, Timestamp


def main() raises:
    var issued = Timestamp.from_utc(2026, 4, 6, 14, 30, 15, 123_000_000)
    var expires = issued + Duration.from_minutes(15)

    print("issued: ", issued)
    print("expires:", expires)
    print("ttl:    ", expires - issued)
    print("unix ms:", issued.unix_ms())
    print("same:   ", Timestamp.from_unix_ms(1_775_485_815_123) == issued)

    print("minute: ", issued.truncate_to_minutes())
    print("day:    ", issued.truncate_to_days())

    var ist = Offset.from_hours_minutes(5, 30)
    print("IST:    ", issued.format_rfc3339(offset=ist))
```

<!-- output -->
```text
issued:  2026-04-06T14:30:15.123Z
expires: 2026-04-06T14:45:15.123Z
ttl:     15m0s
unix ms: 1775485815123
same:    True
minute:  2026-04-06T14:30:00Z
day:     2026-04-06T00:00:00Z
IST:     2026-04-06T20:00:15.123+05:30
```

The program builds its `Timestamp` from calendar fields so that the output is the same on every run. In a service you would write `var issued = Timestamp.now()`.

A `Timestamp` holds whole seconds since 1970-01-01T00:00:00Z plus a nanosecond remainder. `Timestamp - Timestamp` gives a `Duration`, and `Timestamp + Duration` gives a `Timestamp`. Truncation rounds down to the start of the minute or day, which is what you want for time-series buckets.

An `Offset` changes how the instant is written, not which instant it is. The last line is the same moment as the first, shown five and a half hours ahead of UTC.

## Durations

A `Duration` is signed. You can build one from a unit, add and scale them, or parse them from configuration strings.

```mojo
from tempo import Duration


def main() raises:
    var d = Duration.from_hours(2) + Duration.from_minutes(30) + Duration.from_millis(500)
    print("compact:", d)
    print("ISO:    ", d.format_iso8601())
    print("millis: ", d.millis())
    print("doubled:", d * 2)

    var parsed = Duration.parse("1d2h30m45.25s")
    var iso = Duration.parse_iso8601("P1DT2H30M45.25S")
    print("equal:  ", parsed == iso)

    var neg = Duration.from_millis(-1_500)
    print("neg:    ", neg, "| secs:", neg.secs(), "| subsec ns:", neg.subsec_nanos())

    try:
        _ = Duration.parse("9223372036854775808s")
    except e:
        print(e)
```

<!-- output -->
```text
compact: 2h30m0.5s
ISO:     PT2H30M0.5S
millis:  9000500
doubled: 5h0m1s
equal:   True
neg:     -1.5s | secs: -1 | subsec ns: -500000000
tempo: duration seconds overflow Int64: 9223372036854775808s
```

`secs()` and `subsec_nanos()` truncate toward zero, so both halves of a negative duration are negative and they add back to the total. A value too large for the type raises instead of wrapping around.

## Common mistakes

- `Duration.from_days(1)` is exactly 24 hours. "Same time tomorrow" in a zone with daylight saving is a different operation, `ZonedDateTime.add_days`, shown in [chapter 5](05-time-zones-and-dst.md).
- `Duration.parse_iso8601` rejects years and months (`P1M`), because their length depends on the calendar. Use `Date.add_months` for those.
- Subtracting two `Timestamp.now()` readings to time a function can give a wrong or negative result if the system clock is adjusted in between.

Next: [2. The monotonic clock](02-monotonic-clock.md)
