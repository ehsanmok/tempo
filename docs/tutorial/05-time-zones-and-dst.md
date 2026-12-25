---
title: 5. Time zones and DST
section: Tutorial
order: 5
summary: Show instants as local wall-clock time, resolve times that are skipped or repeated, and keep schedules stable across DST.
---

# 5. Time zones and DST

An offset such as `-04:00` is only correct for part of the year in New York. A `TimeZone` knows the whole rule, and a `ZonedDateTime` is an instant viewed in that zone.

`TimeZone.load` reads the IANA database installed on the host, so these programs need one (normally under `/usr/share/zoneinfo`).

## One instant, two wall clocks

```mojo
from tempo import TimeZone, Timestamp, ZonedDateTime


def main() raises:
    var ts = Timestamp.parse_rfc3339("2026-07-15T12:00:00Z")
    var ny = ZonedDateTime.from_timestamp(ts, TimeZone.load("America/New_York"))
    var tokyo = ny.in_zone(TimeZone.load("Asia/Tokyo"))

    print(ny)
    print(tokyo)
    print("same instant:", ny.timestamp() == tokyo.timestamp())
    print(ny.format("%a %H:%M %Z"), "| DST:", ny.is_dst())
```

<!-- output -->
```text
2026-07-15T08:00:00-04:00[America/New_York]
2026-07-15T21:00:00+09:00[Asia/Tokyo]
same instant: True
Wed 08:00 EDT | DST: True
```

Going from an instant to a wall clock always has exactly one answer. The other direction does not.

## Skipped and repeated times

On 8 March 2026 New York clocks jump from 02:00 to 03:00, so 02:30 never happens. On 1 November they fall from 02:00 back to 01:00, so 01:30 happens twice. `ZonedDateTime.from_civil` takes a `Disambiguation` mode that says what to do.

![How a local time is resolved to an instant](../diagrams/dst-resolution.excalidraw.svg)

The diagram starts from the local time and counts how many instants map to it. With one, the mode is irrelevant. With none (a gap) or two (a fold), the mode picks the result or raises.

```mojo
from tempo import DateTime, Disambiguation, TimeZone, ZonedDateTime


def main() raises:
    var ny = TimeZone.load("America/New_York")
    var gap = DateTime.new(2026, 3, 8, 2, 30, 0)
    var fold = DateTime.new(2026, 11, 1, 1, 30, 0)

    print("gap  compatible:", ZonedDateTime.from_civil(gap, ny))
    print("gap  earlier:   ", ZonedDateTime.from_civil(gap, ny, Disambiguation.EARLIER))
    print("gap  later:     ", ZonedDateTime.from_civil(gap, ny, Disambiguation.LATER))

    var first = ZonedDateTime.from_civil(fold, ny, Disambiguation.EARLIER)
    var second = ZonedDateTime.from_civil(fold, ny, Disambiguation.LATER)
    print("fold earlier:   ", first)
    print("fold later:     ", second)
    print("apart:          ", second - first)

    try:
        _ = ZonedDateTime.from_civil(gap, ny, Disambiguation.REJECT)
    except e:
        print(e)
```

<!-- output -->
```text
gap  compatible: 2026-03-08T03:30:00-04:00[America/New_York]
gap  earlier:    2026-03-08T01:30:00-05:00[America/New_York]
gap  later:      2026-03-08T03:30:00-04:00[America/New_York]
fold earlier:    2026-11-01T01:30:00-04:00[America/New_York]
fold later:      2026-11-01T01:30:00-05:00[America/New_York]
apart:           1h0m0s
tempo: nonexistent local time 2026-03-08T02:30:00 in America/New_York (DST spring-forward gap from -05:00 to -04:00)
```

`COMPATIBLE`, the default, moves a skipped time forward and takes the first of two repeated ones. Use `REJECT` when a person typed the time and should be asked again.

## Elapsed time or calendar time

![Adding 24 hours compared with adding one day](../diagrams/physical-vs-civil.excalidraw.svg)

Both paths start at noon on the day before the spring change. `+ Duration` moves along the timeline, so the wall clock lands an hour later. `add_days` moves along the calendar and keeps noon, which is only 23 hours away.

```mojo
from tempo import DateTime, Duration, TimeZone, ZonedDateTime


def main() raises:
    var ny = TimeZone.load("America/New_York")
    var noon = ZonedDateTime.from_civil(DateTime.new(2026, 3, 7, 12, 0, 0), ny)

    var physical = noon + Duration.from_hours(24)
    var civil = noon.add_days(1)

    print("start:  ", noon)
    print("+ 24h:  ", physical, "| elapsed", physical - noon)
    print("+ 1 day:", civil, "| elapsed", civil - noon)
```

<!-- output -->
```text
start:   2026-03-07T12:00:00-05:00[America/New_York]
+ 24h:   2026-03-08T13:00:00-04:00[America/New_York] | elapsed 1d0h0m0s
+ 1 day: 2026-03-08T12:00:00-04:00[America/New_York] | elapsed 23h0m0s
```

`add_days`, `add_months` and `add_years` also accept a `Disambiguation`, in case the new date lands on a gap or a fold.

## Sending a zoned time

RFC 3339 carries an offset but not the zone, so the receiver cannot tell how to add a day. RFC 9557 appends the zone name in brackets.

```mojo
from tempo import DateTime, TimeZone, ZonedDateTime


def main() raises:
    var ny = TimeZone.load("America/New_York")
    var meeting = ZonedDateTime.from_civil(DateTime.new(2026, 3, 7, 9, 0, 0), ny)

    var wire = meeting.format_rfc9557()
    var restored = ZonedDateTime.parse_rfc9557(wire)
    print("wire:     ", wire)
    print("next week:", restored.add_days(7))

    print(ZonedDateTime.parse_rfc9557("2026-07-04T12:00:00Z[America/New_York]"))

    try:
        _ = ZonedDateTime.parse_rfc9557("2026-07-04T12:00:00-05:00[America/New_York]")
    except e:
        print(e)
```

<!-- output -->
```text
wire:      2026-03-07T09:00:00-05:00[America/New_York]
next week: 2026-03-14T09:00:00-04:00[America/New_York]
2026-07-04T08:00:00-04:00[America/New_York]
tempo: RFC 9557 offset -05:00 conflicts with America/New_York offset -04:00 at 2026-07-04T17:00:00Z
```

With `Z`, the instant is exact and is projected into the zone. A numeric offset must agree with what the zone says for that instant, otherwise parsing raises.

For fixed offsets, POSIX TZ rules, loading TZif bytes on hosts without a database, and RFC 9557 suffix tags, see [TimeZones & DST](../timezones-and-dst.md).

Next: [6. Recipes](06-recipes.md)
