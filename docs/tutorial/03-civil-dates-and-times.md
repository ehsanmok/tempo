---
title: 3. Civil dates and times
section: Tutorial
order: 3
summary: Calendar arithmetic with Date, Time, DateTime and Weekday, which carry no time zone.
---

# 3. Civil dates and times

"Invoice on the last day of each month" and "the shop opens at 08:30" are statements about a calendar and a clock face, not about one moment on the timeline. `Date`, `Time`, `DateTime` and `Weekday` hold such values and never apply a time zone.

![How civil values become an instant](../diagrams/civil-to-instant.excalidraw.svg)

Read the diagram from the top. A `Date` and a `Time` make a `DateTime`. It still names no instant: 09:30 on 6 April happens at different moments in Tokyo and New York. To get a `Timestamp` you have to say which clock you mean, with a fixed `Offset` or with a `TimeZone`.

## Month arithmetic

```mojo
from tempo import Date, Weekday


def main() raises:
    var jan31 = Date.new(2026, 1, 31)
    print("+1 month:      ", jan31.add_months(1))
    print("leap year:     ", Date.new(2024, 1, 31).add_months(1))
    print("+1 year:       ", Date.new(2024, 2, 29).add_years(1))
    print("+2 months:     ", jan31.add_months(2))
    print("+1 then +1:    ", jan31.add_months(1).add_months(1))

    print("weekday:       ", jan31.weekday())
    print("quarter:       ", jan31.quarter())
    print("month:         ", jan31.start_of_month(), "to", jan31.end_of_month())
    print("next Monday:   ", jan31.next_weekday(Weekday.MONDAY))
    print("days to Dec 31:", jan31.days_until(jan31.end_of_year()))

    var iso = Date.new(2021, 1, 1).iso_week()
    print("ISO week:      ", iso[0], iso[1], iso[2])
    print("and back:      ", Date.from_iso_week(iso[0], iso[1], iso[2]))

    try:
        _ = Date.new(2026, 2, 29)
    except e:
        print(e)
```

<!-- output -->
```text
+1 month:       2026-02-28
leap year:      2024-02-29
+1 year:        2025-02-28
+2 months:      2026-03-31
+1 then +1:     2026-03-28
weekday:        Saturday
quarter:        1
month:          2026-01-01 to 2026-01-31
next Monday:    2026-02-02
days to Dec 31: 334
ISO week:       2020 53 Friday
and back:       2021-01-01
tempo: invalid date 2026-02-29 (2026 is not a leap year)
```

When the target month is too short, `add_months` and `add_years` use its last day. This makes the operation lossy, as the two "+2" lines show: adding two months at once and adding one month twice give different dates. For a monthly schedule, compute every date from the original start (`start.add_months(n)`).

`Date.new` validates its fields and raises on a date that does not exist. `next_weekday` is strictly after the date it starts from. The ISO week-numbering year can differ from the calendar year, as it does on 1 January 2021.

## Combining date and time

```mojo
from tempo import Date, DateTime, Duration, Offset, Time, Timestamp


def main() raises:
    var meeting = DateTime(Date.new(2026, 4, 6), Time.new(23, 30, 0))
    var later = meeting + Duration.from_hours(3)
    print("meeting:", meeting)
    print("later:  ", later)
    print("gap:    ", later - meeting)

    var tokyo = Offset.from_hours(9)
    print("as UTC+9:", Timestamp.from_date_time(meeting, tokyo))
    print("as UTC:  ", Timestamp.from_date_time(meeting))

    var instant = Timestamp.parse_rfc3339("2026-04-06T23:30:00Z")
    print("date in UTC+9:", instant.date(tokyo), instant.time(tokyo))
```

<!-- output -->
```text
meeting: 2026-04-06T23:30:00
later:   2026-04-07T02:30:00
gap:     3h0m0s
as UTC+9: 2026-04-06T14:30:00Z
as UTC:   2026-04-06T23:30:00Z
date in UTC+9: 2026-04-07 08:30:00
```

Adding a `Duration` to a `DateTime` counts 24 hours per day, because there is no zone that could make a day longer or shorter. The last two groups cross the boundary in both directions: `Timestamp.from_date_time` attaches an offset to a civil value, and `date()` and `time()` read an instant as a given offset would show it.

## Common mistakes

- Storing an event time as a `DateTime`. Without an offset or zone the instant cannot be recovered later. Store a `Timestamp`, or a `ZonedDateTime` in its RFC 9557 form.
- Assuming the date is the same everywhere. The last line above is already 7 April in UTC+9.

Next: [4. Parsing and formatting](04-parsing-and-formatting.md)
