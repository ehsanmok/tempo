---
title: 4. Parsing and formatting
section: Tutorial
order: 4
summary: Read timestamps from untrusted text, write them in standard or custom formats, and embed constants at compile time.
---

# 4. Parsing and formatting

Time arrives as text from HTTP headers, JSON bodies and log files, each with its own grammar. `tempo` has one parser per grammar, so you decide how lenient to be by choosing the function.

![Choosing a parser](../diagrams/parser-choice.excalidraw.svg)

Follow the branch that matches where the string comes from. If a standard names the format, use that parser. Use `parse(s, fmt)` with `strptime` directives only for formats of your own.

## One instant, several grammars

```mojo
from tempo import Timestamp


def main() raises:
    print(Timestamp.parse_rfc3339("2026-04-06T20:00:00+05:30"))
    print(Timestamp.parse_iso8601("2026-04-06T20:00:00+0530"))
    print(Timestamp.parse_http_date("Mon, 06 Apr 2026 14:30:00 GMT"))
    print(Timestamp.parse_rfc2822("Mon, 06 Apr 2026 10:30 -0400 (EDT)"))
    print(Timestamp.parse("06/04/2026 14:30", "%d/%m/%Y %H:%M"))
```

<!-- output -->
```text
2026-04-06T14:30:00Z
2026-04-06T14:30:00Z
2026-04-06T14:30:00Z
2026-04-06T14:30:00Z
2026-04-06T14:30:00Z
```

All five lines are the same instant. A `Timestamp` keeps no memory of the offset it was parsed with; it prints in UTC.

## Rejecting bad input

The `parse_*` functions raise on bad input. For untrusted data, `try_parse_rfc3339`, `try_parse_iso8601` and `try_parse_http_date` return an `Optional` instead.

```mojo
from tempo import Timestamp


def check(raw: String):
    var parsed = Timestamp.try_parse_rfc3339(raw)
    if parsed:
        print("ok      ", raw, "->", parsed.value())
    else:
        print("rejected", raw)


def main():
    check("2026-07-04T12:34:56Z")
    check("2026-07-04T12:34:56.5-04:00")
    check("2026-07-04T12:34:56+0530")
    check("2026-07-04T12:34:56")
    check("2026-02-30T00:00:00Z")
    check("2016-12-31T23:59:60Z")
    check("2016-12-31T12:34:60Z")
```

<!-- output -->
```text
ok       2026-07-04T12:34:56Z -> 2026-07-04T12:34:56Z
ok       2026-07-04T12:34:56.5-04:00 -> 2026-07-04T16:34:56.500Z
rejected 2026-07-04T12:34:56+0530
rejected 2026-07-04T12:34:56
rejected 2026-02-30T00:00:00Z
ok       2016-12-31T23:59:60Z -> 2016-12-31T23:59:59Z
rejected 2016-12-31T12:34:60Z
```

Strict RFC 3339 needs `Z` or `±HH:MM`, so the colonless offset and the missing suffix are rejected. `parse_iso8601` accepts both and treats a missing suffix as UTC. Second `60` is accepted only as a leap second at 23:59:60 UTC, and it is stored as second 59.

## Writing text

```mojo
from tempo import Offset, Timestamp


def main() raises:
    var ts = Timestamp.from_utc(2026, 4, 6, 14, 30, 5, 123_000_000)
    print(ts.format_iso8601())
    print(ts.format_iso8601(precision=0))
    print(ts.format_iso8601(precision=6))
    print(ts.format_rfc3339(offset=Offset.from_hours(-4)))
    print(ts.format_http_date())
    print(ts.format("%A %d %B %Y, %H:%M"))

    var scratch = Array[UInt8, 64](fill=0)
    var span = Span(scratch)
    var written = ts.format_iso8601_into(span)
    print("bytes written:", written)
```

<!-- output -->
```text
2026-04-06T14:30:05.123Z
2026-04-06T14:30:05Z
2026-04-06T14:30:05.123000Z
2026-04-06T10:30:05.123-04:00
Mon, 06 Apr 2026 14:30:05 GMT
Monday 06 April 2026, 14:30
bytes written: 24
```

`format_iso8601()` picks the shortest of 0, 3, 6 or 9 fractional digits that holds the value, unless you pass `precision`. On hot paths, `format_iso8601_into(buf)` writes into a buffer of at least 40 bytes that you own, and `to_iso8601_bytes()` and `to_http_date_bytes()` return stack arrays. None of the three builds a `String`.

## Constants

A literal known when you write the program can be parsed by the compiler:

```mojo
from tempo import Date, Duration, Time, Timestamp


def main():
    comptime LAUNCH = Timestamp.parse_comptime["2026-12-21T00:00:00Z"]()
    comptime CUTOFF = Date.parse_comptime["2026-12-31"]()
    comptime OPENS = Time.parse_comptime["08:30:00"]()
    comptime TIMEOUT = Duration.parse_comptime["5m30s"]()
    print(LAUNCH, CUTOFF, OPENS, TIMEOUT)
```

<!-- output -->
```text
2026-12-21T00:00:00Z 2026-12-31 08:30:00 5m30s
```

The full list of `strftime` directives and the exact rules of each grammar are in [Parsing & Formatting](../parsing-and-formatting.md).

Next: [5. Time zones and DST](05-time-zones-and-dst.md)
