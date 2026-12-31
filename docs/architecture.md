---
title: Architecture & Internals
section: Reference
order: 0
summary: Module layout, normalized 16-byte representation, Neri-Schneider EAF calendar math, 16-byte SIMD RFC 3339 parser, TZif engine, and Lean 4 model mapping.
---

# Architecture and internals

![tempo v1.0.0 layered module architecture](diagrams/architecture-overview.excalidraw.svg)

## Module layout

`tempo` is split into focused modules with a strict acyclic dependency graph:

| Module | Visibility | Responsibility | Lean 4 model |
|---|---|---|---|
| `_platform.mojo` | Internal | POSIX FFI through the shared `libc` declarations: `clock_gettime` (fine and Linux `*_COARSE` vDSO), `nanosleep` with `EINTR` retry, `getenv`, `readlink`, and bounded stdlib file reads | n/a |
| `_calendar.mojo` | Internal | Branchless Neri-Schneider EAF Gregorian math, ISO 8601 week dates, `nth_weekday_of_month`, and 200-byte `_DIGIT_PAIRS` ASCII table | `Tempo/Calendar.lean` |
| `duration.mojo` | Public | Normalized 16-byte signed nanosecond `Duration`, compact and ISO 8601 codecs | `Tempo/Duration.lean` |
| `instant.mojo` | Public | Monotonic `Instant` (`CLOCK_MONOTONIC`) and `sleep()` | n/a |
| `offset.mojo` | Public | 4-byte fixed UTC `Offset` (`±23:59:59`) | n/a |
| `civil.mojo` | Public | Explicitly naive `Weekday`, `Date`, `Time`, `DateTime` | via `Tempo/Calendar.lean` |
| `_codec.mojo` | Internal | 16-byte SIMD RFC 3339 parser, stack-buffer ISO 8601 and HTTP-date formatters, RFC 9110 and RFC 5322 parser, locale-free `strftime`/`strptime` | `Tempo/Rfc3339.lean`, `Tempo/HttpDate.lean` |
| `timestamp.mojo` | Public | Normalized 16-byte nanosecond UTC `Timestamp` | via `Tempo/Duration.lean` and codecs |
| `tzif.mojo` | Public | Pure-Mojo RFC 8536 TZif v1/v2/v3 parser, `TzOffsetInfo`, and `PosixTzRule` engine | `Tempo/Tzif.lean` |
| `timezone.mojo` | Public | `Disambiguation`, `ArcPointer`-backed `TimeZone`, and `ZonedDateTime` | `Tempo/Disambiguation.lean`, `Tempo/Rfc9557.lean` |

## Normalized 16-byte value representation

`Timestamp`, `Duration`, and `Instant` each store `(Int64 _secs, Int32 _nsecs)` with the invariant:

\[
0 \le \text{\_nsecs} < 1{,}000{,}000{,}000
\]

For negative values (such as `Duration.from_millis(-1_500)` or pre-1970 `Timestamp.from_unix_ms(-500)`), `_secs` is floored (`-2` or `-1`) and `_nsecs` stays non-negative (`+500_000_000`). That keeps ordering (`<`, `==`), addition, and subtraction uniform and branchless (0.62 ns per op). `Duration`'s signed accessors (`secs()`, `subsec_nanos()`) truncate toward zero so `d.secs() * 1_000_000_000 + Int64(d.subsec_nanos()) == d.nanos()` holds universally (proved in `Tempo.Duration.secs_subsec_identity`).

## Branchless Neri-Schneider EAF calendar math

`_calendar.mojo` shifts the Unix epoch by `1,000,000` 400-year Gregorian eras (`400,000,000` years) so practical proleptic dates, including BCE years, stay positive in `UInt64`. Division by 146,097, 36,524, 1,461, and 153 is replaced by fixed-point multiply-shift Euclidean Affine Functions (Cassio Neri and Lorenz Schneider, *Software: Practice and Experience*, 2023):

- `days_to_ymd`: 2.24 ns (~447M conversions/sec)
- `ymd_to_days`: 0.28 ns (~3.5B conversions/sec)
- Proved bijective across ±400 million years in `formal/Tempo/Calendar.lean` (`daysToYmd_valid_and_right_inv`, `daysToYmd_ymdToDays`) and swept exhaustively across all 3,652,425 days from `0000-01-01` through `9999-12-31` in `tests/test_calendar.mojo` against an independent Howard Hinnant implementation.

## 16-byte SIMD RFC 3339 parser and 2-digit LUT formatter

![SIMD RFC 3339 parse and zero-alloc format pipeline](diagrams/simd-codec-pipeline.excalidraw.svg)

Parsing (7.9 ns UTC / 13.8 ns frac + offset) loads the first 16 bytes of `"YYYY-MM-DDTHH:MM:SS..."` in a single unaligned `SIMD[DType.uint8, 16]` load, validates all 12 digit lanes and fixed separators (`-`, `-`, `:`) in one unsigned range check `(v - _ISO16_LO) <= _ISO16_HI`, decodes 8-digit fractional nanoseconds via SWAR 64-bit multiplies, checks leap-year month lengths and RFC 3339 section 5.6 leap seconds, and takes a direct fast path for 20-byte UTC (`Z`/`z`) strings.

Formatting (7.4 ns ISO bytes / 11.7 ns SSO `String` / 5.7 ns HTTP-date bytes) uses unsigned `split_epoch_secs` (zero signed `idiv`) and writes 16-bit 2-digit pairs from a 200-byte compile-time `_DIGIT_PAIRS` lookup table plus 4-byte SIMD weekday and month chunks. For whole-second UTC timestamps, `format_iso8601()` writes a 20-byte `String(unsafe_uninit_length=20)` straight into Mojo's inline Small String Optimization buffer with zero heap allocation.

## Pure-Mojo RFC 8536 TZif and POSIX TZ engine

`tzif.mojo` parses both TZif v1 (32-bit transitions) and v2/v3 (64-bit transitions plus a trailing newline-delimited POSIX TZ footer):

1. Transitions across 1970-2038 are indexed by a 256-entry 97-day direct bucket table (`SIMD[DType.int64, 4]`), resolving `offset_at` in O(1) without `String` copies (1.67 ns for `America/New_York`), with exact O(log N) binary search fallback for historical pre-1970 or multi-transition buckets.
2. Timestamps past the final precomputed transition (for example year 2050) hit a precomputed 64-year POSIX TZ table covering 2038-2101 in 3.61 ns, falling back to full O(1) `PosixTzRule` evaluation (`Mm.w.d`, `Jn`, `n`, `<quoted>` abbreviations, northern and southern hemisphere DST) for distant centuries.
3. `TimeZone` wraps `TzifData` in `Optional[ArcPointer[TzifData]]`, keeping `TimeZone.utc()` and `TimeZone.fixed()` allocation-free and making `TimeZone` copies into `ZonedDateTime` O(1).

See [Formal Verification](formal-verification.md) for how each module above is anchored to its Lean 4 specification and differential oracle.
