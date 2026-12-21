---
title: Overview
section: Getting Started
order: 0
summary: Fast, zero-dependency date, time, duration, monotonic clock, and IANA timezone library for Mojo.
---

# tempo documentation

`tempo` is a zero-dependency date, time, duration, monotonic clock, and IANA timezone library for Mojo. Every core value type (`Timestamp`, `Duration`, `Instant`) is a normalized 16-byte nanosecond struct backed directly by POSIX `libc` syscalls, with no external C libraries, no Python fallback, and no global mutable state.

On an x86_64 Linux host running Mojo 1.3, `tempo v1.0.0` formats ISO 8601 UTC strings in **13.9 ns** (10.9 ns zero-alloc stack bytes — up to **23.4x faster** than `v0.2.3` and **67.7x faster** than CPython), parses strict RFC 3339 strings with a 16-byte SIMD pass in **10.7 ns**, reads the coarse Linux vDSO clock in **3.5 ns**, and resolves IANA `America/New_York` transitions into a `ZonedDateTime` in **26.0 ns**.

## Choose your starting point

| If you want to... | Start here |
|---|---|
| Install `tempo` and run your first timestamps, durations, and zones | [Getting Started](getting-started.md) |
| Walk through civil dates, monotonic stopwatches, and DST scheduling | [Tutorial](tutorial.md) |
| Parse RFC 3339, HTTP-date, RFC 2822, `strptime`, or compile-time literals | [Parsing & Formatting](parsing-and-formatting.md) |
| Load IANA zones, handle DST gaps/folds, and serialize RFC 9557 IXDTF | [TimeZones & DST](timezones-and-dst.md) |
| Read how Neri-Schneider EAF math, SIMD parsing, and TZif work under the hood | [Architecture & Internals](architecture.md) |
| Inspect measured latencies against `v0.2.3` and CPython `datetime`/`zoneinfo` | [Benchmarks](benchmarks.md) |
| Browse every module, struct, and method signature | [API Reference](tempo/index.html) |

## Type overview

| Type | Size | Role |
|---|---|---|
| `Timestamp` | 16 B | UTC wall-clock instant with nanosecond precision (`CLOCK_REALTIME`) |
| `Duration` | 16 B | Signed nanosecond span with compact (`"2h30m"`) and ISO 8601 (`"PT2H30M"`) codecs |
| `Instant` | 16 B | Monotonic steady clock (`CLOCK_MONOTONIC`) for elapsed time, deadlines, and `sleep()` |
| `Date` | 8 B | Naive proleptic Gregorian calendar date (`YYYY-MM-DD`, ISO week dates, clamping arithmetic) |
| `Time` | 8 B | Naive wall-clock time-of-day (`HH:MM:SS[.fffffffff]`) |
| `DateTime` | 16 B | Naive civil date + time with no timezone attached |
| `Weekday` | 1 B | ISO 8601 day of week (`MONDAY = 1` .. `SUNDAY = 7`) |
| `Offset` | 4 B | Fixed UTC offset in seconds (`±23:59:59`, `±HH:MM[:SS]`) |
| `TimeZone` | 64 B | Inline UTC/Fixed fast path or `ArcPointer`-shared RFC 8536 TZif + POSIX TZ rule |
| `ZonedDateTime` | 112 B | Instant paired with a `TimeZone`, cached civil `DateTime`, DST gap/fold `Disambiguation`, and RFC 9557 IXDTF |
