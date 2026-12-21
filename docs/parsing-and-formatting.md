---
title: Parsing & Formatting
section: Guides
order: 1
summary: 16-byte SIMD RFC 3339 parsing, zero-allocation byte formatting, HTTP-date and RFC 2822 codecs, strftime/strptime, and compile-time literals.
---

# Parsing & Formatting

![SIMD RFC 3339 parse and zero-alloc format pipeline](diagrams/simd-codec-pipeline.excalidraw.svg)

## RFC 3339 & ISO 8601

`Timestamp` provides strict RFC 3339 parsing (`parse_rfc3339`, requires a timezone designator `Z`/`z`/`±HH:MM`) and relaxed ISO 8601 parsing (`parse_iso8601`, also accepts compact `±HHMM` offsets or naive strings treated as UTC):

```mojo
from tempo import Timestamp

# Strict RFC 3339 (10.7 ns for 20-byte UTC, 23.1 ns with nanos + offset)
var a = Timestamp.parse_rfc3339("2026-04-06T14:30:00Z")
var b = Timestamp.parse_rfc3339("2026-04-06T20:00:00.123456789+05:30")
var c = Timestamp.parse_rfc3339("2026-04-06 14:30:00z")  # lowercase & space allowed

# Non-raising variants return Optional[Timestamp]
var maybe = Timestamp.try_parse_rfc3339("2025-02-29T00:00:00Z")  # None (not a leap year)

# Zero-cost compile-time parsing (validated during compilation)
comptime EPOCH_2026 = Timestamp.parse_comptime["2026-01-01T00:00:00Z"]()
```

### Precision control & zero-allocation formatting

- `ts.format_iso8601()` auto-formats whole seconds as 20 bytes (`2026-04-06T14:30:00Z`), fitting inside Mojo's 23-byte SSO `String` with **zero heap allocation** in **13.9 ns**. Sub-second values use canonical 3-, 6-, or 9-digit fractional groups (`.500`, `.123456`, `.123456789`).
- Pass `precision=0`, `3`, `6`, or `9` to force a fixed number of fractional digits.
- For network buffers and log writers that want raw bytes with zero `String` construction, call `ts.to_iso8601_bytes()` (**10.9 ns**) or `ts.format_iso8601_into(buf)`.

```mojo
var ts = Timestamp.from_utc(2026, 4, 6, 14, 30, 0, 123_000_000)
print(ts.format_iso8601())             # 2026-04-06T14:30:00.123Z
print(ts.format_iso8601(precision=6))  # 2026-04-06T14:30:00.123000Z

var res = ts.to_iso8601_bytes()        # Tuple[Array[UInt8, 40], Int], zero heap allocs
var nbytes = res[1]
```

## HTTP-date (RFC 9110) & RFC 2822

`parse_http_date` parses all three RFC 9110 Section 5.6.7 formats — IMF-fixdate, obsolete RFC 850, and ANSI C `asctime()` — in **18.6 ns** (129x faster than CPython's `email.utils.parsedate_to_datetime`):

```mojo
var h1 = Timestamp.parse_http_date("Sun, 06 Nov 1994 08:49:37 GMT")
var h2 = Timestamp.parse_http_date("Sunday, 06-Nov-94 08:49:37 GMT")
var h3 = Timestamp.parse_http_date("Sun Nov  6 08:49:37 1994")

# Format as 29-byte IMF-fixdate (16.9 ns zero-alloc via to_http_date_bytes())
print(h1.format_http_date())           # Sun, 06 Nov 1994 08:49:37 GMT

# RFC 2822 email headers (numeric offsets + legacy US zone abbreviations)
var mail = Timestamp.parse_rfc2822("Mon, 06 Apr 2026 10:30:00 EDT")
```

## `strftime` & `strptime`

`Timestamp.format(fmt)`, `ZonedDateTime.format(fmt)`, and `Timestamp.parse(s, fmt)` support standard `strftime`/`strptime` tokens without relying on host locale state:

| Directive | Meaning | Example |
|---|---|---|
| `%Y` / `%y` | 4-digit / 2-digit year | `2026` / `26` |
| `%m` / `%b` / `%B` | Month number / short / full name | `04` / `Apr` / `April` |
| `%d` / `%e` | Zero-padded / space-padded day | `06` / ` 6` |
| `%H` / `%I` / `%p` | 24-hour / 12-hour / `AM`–`PM` | `14` / `02` / `PM` |
| `%M` / `%S` | Minute / second | `30` / `05` |
| `%f` / `%3f` / `%6f` / `%9f` | Fractional seconds (6, 3, 6, 9 digits) | `123456` / `123` / `123456789` |
| `%a` / `%A` | Short / full weekday | `Mon` / `Monday` |
| `%j` / `%u` / `%w` | Day of year / ISO weekday / Sun=0 | `096` / `1` / `1` |
| `%G` / `%V` | ISO week-numbering year / week | `2026` / `15` |
| `%z` / `%:z` / `%Z` | Offset `+HHMM` / `+HH:MM` / abbrev | `-0400` / `-04:00` / `EDT` |
| `%F` / `%T` / `%R` | `%Y-%m-%d` / `%H:%M:%S` / `%H:%M` | `2026-04-06` / `14:30:05` / `14:30` |
| `%s` / `%%` | Unix epoch seconds / literal `%` | `1775485805` / `%` |

## Duration codecs

`Duration` parses and formats both Go-style compact strings (`"2h30m45s"`, `"12.5ms"`, `"-500us"`, `"1w2d"`) and ISO 8601 duration strings (`"P2DT3H4M5.5S"`, `"-PT1H30M"`), plus `Duration.parse_comptime["5m30s"]()`.
