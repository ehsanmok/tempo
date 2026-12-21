---
title: Parsing & Formatting
section: Guides
order: 1
summary: 16-byte SIMD RFC 3339 parsing, strict vs. ISO 8601 offsets, zero-allocation byte formatting, RFC 9110 HTTP-date, RFC 5322 email dates, and strftime/strptime.
---

# Parsing and formatting

![SIMD RFC 3339 parse and zero-alloc format pipeline](diagrams/simd-codec-pipeline.excalidraw.svg)

## RFC 3339 and ISO 8601

`Timestamp` separates strict RFC 3339 parsing from relaxed ISO 8601 parsing:

- `Timestamp.parse_rfc3339` and `try_parse_rfc3339` follow RFC 3339 section 5.6 strictly. They require a `Z`, `z`, or colon-delimited `±HH:MM` timezone suffix, accept `T`, `t`, or space as the date-time separator, reject colonless `±HHMM` offsets (such as `+0530`), validate Gregorian leap-year month lengths, truncate fractional seconds past 9 digits, and accept leap second `60` only when the UTC time of day is `23:59:60` (clamped to `59`).
- `Timestamp.parse_iso8601`, `try_parse_iso8601`, and `parse_comptime["..."]()` also accept compact ISO 8601 `±HHMM` offsets and naive strings without a timezone suffix (interpreted as UTC).

```mojo
from tempo import Timestamp

# Strict RFC 3339 (10.7 ns for 20-byte UTC, 23.1 ns with nanos and offset)
var a = Timestamp.parse_rfc3339("2026-04-06T14:30:00Z")
var b = Timestamp.parse_rfc3339("2026-04-06T20:00:00.123456789+05:30")
var c = Timestamp.parse_rfc3339("2026-04-06 14:30:00z")

# RFC 3339 section 5.6 leap seconds: valid only at 23:59:60 UTC
var leap_utc = Timestamp.parse_rfc3339("2016-12-31T23:59:60Z")
var leap_est = Timestamp.parse_rfc3339("2016-12-31T18:59:60-05:00")
var bad_leap = Timestamp.try_parse_rfc3339("2016-12-31T12:34:60Z")     # None
var bad_off = Timestamp.try_parse_rfc3339("2026-07-04T12:34:56+0530")  # None (colon required)

# Compact ±HHMM and naive strings work in parse_iso8601
var iso_compact = Timestamp.parse_iso8601("2026-07-04T12:34:56+0530")
var iso_naive = Timestamp.parse_iso8601("2026-07-04T12:34:56")

# Compile-time parsing (validated during compilation)
comptime EPOCH_2026 = Timestamp.parse_comptime["2026-01-01T00:00:00Z"]()
```

### Precision control and zero-allocation formatting

- `ts.format_iso8601()` formats whole seconds as 20 bytes (`2026-04-06T14:30:00Z`), fitting inside Mojo's 23-byte inline SSO `String` with zero heap allocation in 13.9 ns. Sub-second values use 3-, 6-, or 9-digit fractional groups (`.500`, `.123456`, `.123456789`).
- Pass `precision=0`, `3`, `6`, or `9` to force a fixed number of fractional digits.
- Call `ts.to_iso8601_bytes()` (10.9 ns) or `ts.format_iso8601_into(buf)` to write raw bytes directly into a stack array or caller-owned `Span[UInt8]` (`len >= 40`) without constructing a `String`.

```mojo
var ts = Timestamp.from_utc(2026, 4, 6, 14, 30, 0, 123_000_000)
print(ts.format_iso8601())             # 2026-04-06T14:30:00.123Z
print(ts.format_iso8601(precision=6))  # 2026-04-06T14:30:00.123000Z

var res = ts.to_iso8601_bytes()        # Tuple[Array[UInt8, 40], Int], zero heap allocs
var nbytes = res[1]
```

## HTTP-date (RFC 9110) and RFC 5322 email dates

`parse_http_date` and `try_parse_http_date` enforce strict RFC 9110 section 5.6.7 across all three HTTP-date grammars (IMF-fixdate, obsolete RFC 850, and ANSI C `asctime()`). Strict HTTP mode requires valid English weekday names (`Mon` through `Sun` or `Monday` through `Sunday`), mandatory space or `-` field separators, mandatory seconds, and literal `GMT` (rejecting numeric offsets, US abbreviations, and comments). It parses canonical IMF-fixdate strings in 18.6 ns (129x faster than CPython's `email.utils.parsedate_to_datetime`).

`parse_rfc2822` implements RFC 5322 section 3.3 and section 4.3: numeric `±HHMM` offsets, optional seconds (`HH:MM`), nested trailing `(comments)`, obsolete North American zone names (`UT`, `GMT`, `EST`, `EDT`, `CST`, `CDT`, `MST`, `MDT`, `PST`, `PDT`), and single-letter military `obs-zone` (`A` through `I` and `K` through `Z` mapped to UTC `0`, rejecting `'J'`).

```mojo
var h1 = Timestamp.parse_http_date("Sun, 06 Nov 1994 08:49:37 GMT")
var h2 = Timestamp.parse_http_date("Sunday, 06-Nov-94 08:49:37 GMT")
var h3 = Timestamp.parse_http_date("Sun Nov  6 08:49:37 1994")

# Format as fixed 29-byte IMF-fixdate (16.9 ns zero-alloc via to_http_date_bytes())
print(h1.format_http_date())  # Sun, 06 Nov 1994 08:49:37 GMT

# RFC 5322 email dates: numeric offsets, optional seconds, trailing comments, obs-zone
var mail1 = Timestamp.parse_rfc2822("Mon, 06 Apr 2026 10:30:00 EDT")
var mail2 = Timestamp.parse_rfc2822("Mon, 06 Apr 2026 10:30 -0400 (EDT)")
var mail3 = Timestamp.parse_rfc2822("06 Apr 2026 14:30:00 Z (UTC)")
```

## `strftime` and `strptime`

`Timestamp.format(fmt)`, `ZonedDateTime.format(fmt)`, and `Timestamp.parse(s, fmt)` support standard `strftime`/`strptime` tokens without consulting host locale state:

| Directive | Meaning | Example |
|---|---|---|
| `%Y` / `%y` | 4-digit / 2-digit year | `2026` / `26` |
| `%m` / `%b` / `%B` | Month number / short / full name | `04` / `Apr` / `April` |
| `%d` / `%e` | Zero-padded / space-padded day | `06` / ` 6` |
| `%H` / `%I` / `%p` | 24-hour / 12-hour / `AM` or `PM` | `14` / `02` / `PM` |
| `%M` / `%S` | Minute / second | `30` / `05` |
| `%f` / `%3f` / `%6f` / `%9f` | Fractional seconds (6, 3, 6, 9 digits) | `123456` / `123` / `123456789` |
| `%a` / `%A` | Short / full weekday | `Mon` / `Monday` |
| `%j` / `%u` / `%w` | Day of year / ISO weekday / Sun=0 | `096` / `1` / `1` |
| `%G` / `%V` | ISO week-numbering year / week | `2026` / `15` |
| `%z` / `%:z` / `%Z` | Offset `+HHMM` / `+HH:MM` / abbrev | `-0400` / `-04:00` / `EDT` |
| `%F` / `%T` / `%R` | `%Y-%m-%d` / `%H:%M:%S` / `%H:%M` | `2026-04-06` / `14:30:05` / `14:30` |
| `%s` / `%%` | Unix epoch seconds / literal `%` | `1775485805` / `%` |

## Duration codecs

`Duration` parses and formats both compact human strings (`"2h30m45s"`, `"12.5ms"`, `"-500us"`, `"1w2d"`) and ISO 8601 duration strings (`"P2DT3H4M5.5S"`, `"-PT1H30M"`), along with non-raising `Duration.try_parse` and compile-time `Duration.parse_comptime["5m30s"]()`.

All RFC 3339, RFC 9110, and RFC 5322 codec rules described on this page are proved in `formal/Tempo/Rfc3339.lean` and `formal/Tempo/HttpDate.lean` and continuously differential-tested against compiled Mojo; see [Formal Verification](formal-verification.md).
