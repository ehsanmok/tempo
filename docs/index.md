---
title: Overview
section: Getting Started
order: 0
summary: Zero-dependency date, time, duration, monotonic clock, and IANA timezone library for Mojo, backed by Lean 4 formal proofs.
---

# tempo documentation

`tempo` is a zero-dependency date, time, duration, monotonic clock, and IANA timezone library for Mojo. Its core value types (`Timestamp`, `Duration`, `Instant`) are normalized 16-byte nanosecond structs backed directly by POSIX `libc` syscalls, with no external C libraries, no Python fallback, and no global mutable state.

On an x86_64 Linux host running Mojo 1.3, `tempo v1.0.0` formats ISO 8601 UTC strings in 11.7 ns (7.4 ns for stack bytes, 34.6x faster than `v0.2.3` and 96.0x faster than CPython), formats RFC 9110 HTTP-date bytes in 5.7 ns (249x faster than CPython), parses strict RFC 3339 strings with a 16-byte SIMD pass in 7.9 ns, reads the coarse Linux vDSO clock in 3.7 ns, resolves `America/New_York` TZif offsets in 1.67 ns, and projects instants into a `ZonedDateTime` in 14.2 ns.

Every calendar conversion, duration normalization rule, RFC parser, TZif validator, and DST disambiguation policy is formally verified in Lean 4 (34 zero-`sorry` theorems, 3,363 Lean-vs-Mojo differential oracle cases with 0 mismatches, and 25/25 mutants killed).

## Choose your starting point

| If you want to | Start here |
|---|---|
| Install `tempo` and run your first timestamps, durations, and zones | [Getting Started](getting-started.md) |
| Walk through every core type, monotonic deadlines, civil calendars, and DST scheduling | [Tutorial](tutorial/01-timestamps-and-durations.md) |
| Parse RFC 3339, HTTP-date, RFC 5322, `strptime`, or compile-time literals | [Parsing & Formatting](parsing-and-formatting.md) |
| Load IANA zones, handle DST gaps/folds, and serialize RFC 9557 IXDTF | [TimeZones & DST](timezones-and-dst.md) |
| Read how Lean 4 proofs, `spec.lock`, differential testing, and mutation testing verify `tempo` | [Formal Verification](formal-verification.md) |
| Inspect Neri-Schneider EAF math, SIMD parsing, and TZif internals | [Architecture & Internals](architecture.md) |
| Compare measured latencies against `v0.2.3` and CPython `datetime`/`zoneinfo` | [Benchmarks](benchmarks.md) |
| Browse every module, struct, and method signature | [API Reference](tempo/index.html) |

## Type overview

| Type | Size | Role |
|---|---|---|
| `Timestamp` | 16 B | UTC wall-clock instant with nanosecond precision (`CLOCK_REALTIME`) |
| `Duration` | 16 B | Signed nanosecond span with compact (`"2h30m"`) and ISO 8601 (`"PT2H30M"`) codecs |
| `Instant` | 16 B | Monotonic steady clock (`CLOCK_MONOTONIC`) for elapsed time, deadlines, and `sleep()` |
| `Date` | 8 B | Naive proleptic Gregorian calendar date (`YYYY-MM-DD`, ISO week dates, clamping arithmetic) |
| `Time` | 8 B | Naive wall-clock time-of-day (`HH:MM:SS[.fffffffff]`) |
| `DateTime` | 16 B | Naive civil date and time with no timezone attached |
| `Weekday` | 1 B | ISO 8601 day of week (`MONDAY = 1` through `SUNDAY = 7`) |
| `Offset` | 4 B | Fixed UTC offset in seconds (`±23:59:59`, `±HH:MM[:SS]`) |
| `TimeZone` | 64 B | Inline UTC/Fixed fast path or `ArcPointer`-shared RFC 8536 TZif and POSIX TZ rule |
| `ZonedDateTime` | 112 B | Instant paired with a `TimeZone`, cached civil `DateTime`, DST gap/fold `Disambiguation`, and RFC 9557 IXDTF |
