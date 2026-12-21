---
title: Architecture & Internals
section: Reference
order: 0
summary: Module layout, Neri-Schneider EAF calendar math, 16-byte SIMD RFC 3339 parser, zero-alloc formatting, and RFC 8536 TZif engine.
---

# Architecture & Internals

![tempo v1.0.0 layered module architecture](diagrams/architecture-overview.excalidraw.svg)

## Module layout

`tempo` is split into focused modules with a strict acyclic dependency graph:

| Module | Visibility | Responsibility |
|---|---|---|
| `_platform.mojo` | Internal | Direct POSIX `libc` FFI: `clock_gettime` (fine + Linux `*_COARSE` vDSO), `nanosleep` with `EINTR` retry, `getenv`, `open`/`read`/`close`, `readlink` |
| `_calendar.mojo` | Internal | Branchless Neri-Schneider Euclidean Affine Function (EAF) Gregorian math, ISO 8601 week dates, `nth_weekday_of_month`, and 200-byte `_DIGIT_PAIRS` ASCII table |
| `duration.mojo` | Public | Normalized 16-byte signed nanosecond `Duration`, compact & ISO 8601 codecs |
| `instant.mojo` | Public | Monotonic `Instant` (`CLOCK_MONOTONIC`) and `sleep()` |
| `offset.mojo` | Public | 4-byte fixed UTC `Offset` (`±23:59:59`) |
| `civil.mojo` | Public | Explicitly naive `Weekday`, `Date`, `Time`, `DateTime` |
| `_codec.mojo` | Internal | 16-byte SIMD RFC 3339 parser, stack-buffer ISO 8601 & HTTP-date formatters, RFC 9110 / RFC 2822 parser, locale-free `strftime`/`strptime` |
| `timestamp.mojo` | Public | Normalized 16-byte nanosecond UTC `Timestamp` |
| `tzif.mojo` | Public | Pure-Mojo RFC 8536 TZif v1/v2/v3 parser, `TzOffsetInfo`, and `PosixTzRule` engine |
| `timezone.mojo` | Public | `Disambiguation`, `ArcPointer`-backed `TimeZone`, and `ZonedDateTime` |

## Normalized 16-byte value representation

`Timestamp`, `Duration`, and `Instant` each store `(Int64 _secs, Int32 _nsecs)` with the invariant:

\[
0 \le \text{\_nsecs} < 1{,}000{,}000{,}000
\]

For negative values (e.g. `Duration.from_millis(-1_500)` or pre-1970 `Timestamp.from_unix_ms(-500)`), `_secs` is floored (`-2` or `-1`) and `_nsecs` stays positive (`+500_000_000`). That keeps comparison (`<`, `==`), addition, and subtraction completely uniform and branchless (`0.62 ns` per op), while `Duration`'s signed accessors (`secs()`, `subsec_nanos()`) truncate toward zero so `d.secs() * 1_000_000_000 + Int64(d.subsec_nanos()) == d.nanos()` always holds.

## Branchless Neri-Schneider EAF calendar math

`_calendar.mojo` shifts the Unix epoch by `1,000,000` 400-year Gregorian eras (`400,000,000` years) so every practical proleptic date — including negative BCE years — stays strictly positive in `UInt64`. Division by 146,097, 36,524, 1,461, and 153 is replaced by fixed-point multiply-shift Euclidean Affine Functions (Cassio Neri & Lorenz Schneider, *Software: Practice and Experience*, 2023):

- `days_to_ymd`: **2.4 ns** (~410M conversions/sec)
- `ymd_to_days`: **0.29 ns** (~3.4B conversions/sec)
- Verified exhaustively in `tests/test_calendar.mojo` across all **3,652,425 days** from `0000-01-01` through `9999-12-31` against an independent Howard Hinnant implementation.

## 16-byte SIMD RFC 3339 parser & 2-digit LUT formatter

![SIMD RFC 3339 parse and zero-alloc format pipeline](diagrams/simd-codec-pipeline.excalidraw.svg)

- **Parsing (`10.7 ns`):** Loads the first 16 bytes of `"YYYY-MM-DDTHH:MM:SS..."` in one unaligned `SIMD[DType.uint8, 16]` load, checks separators (`-`, `T`/`t`/` `, `:`), validates all 12 digit lanes in parallel via `(v - 48).gt(9) & _ISO16_DIGIT_MASK`, checks leap-year month lengths, and takes a direct fast path for 20-byte UTC (`Z`/`z`) strings.
- **Formatting (`10.9 ns` bytes / `13.9 ns` SSO `String`):** Writes 2-digit pairs directly from a 200-byte compile-time `_DIGIT_PAIRS` lookup table (avoiding per-digit divisions). For whole-second UTC timestamps, `format_iso8601()` constructs a 20-byte `String(unsafe_uninit_length=20)` directly into Mojo's inline Small String Optimization buffer — zero heap allocation.

## Pure-Mojo RFC 8536 TZif + POSIX TZ engine

`tzif.mojo` parses both TZif v1 (32-bit transitions) and v2/v3 (64-bit transitions + trailing newline-delimited POSIX TZ string):

1. Historical and current transitions are resolved via O(log N) binary search over sorted `Int64` Unix seconds (**15.9 ns** for `America/New_York`).
2. Timestamps past the final precomputed transition (e.g. year 2050+) fall straight through to the parsed `PosixTzRule` (`Mm.w.d`, `Jn`, `n`, `<quoted>` abbreviations, northern and southern hemisphere DST) in **32.0 ns**.
3. `TimeZone` wraps `TzifData` in `Optional[ArcPointer[TzifData]]`, giving `TimeZone.utc()` and `TimeZone.fixed()` zero heap allocations and making `TimeZone` copies into `ZonedDateTime` O(1).
