---
title: Benchmarks
section: Reference
order: 1
summary: Measured runtime latencies of tempo v1.0.0 compared against tempo v0.2.3 and CPython datetime/zoneinfo on the same host.
---

# Benchmarks

All timings below were measured on the same x86_64 Linux host (`Mojo 1.3.0`) using runtime inputs guarded by `clobber_memory()` and `keep()` so LLVM cannot constant-fold any operation.

Reproduce locally:

```bash
pixi run bench
python3 benchmark/bench_cpython.py
```

## `tempo v1.0.0` vs. `tempo v0.2.3` vs. CPython

| Operation | `tempo v1.0.0` | `tempo v0.2.3` | CPython | Speedup |
|---|---:|---:|---:|---:|
| `Timestamp.now()` | 22.5 ns | 23.4 ns | 235.1 ns | 10.4x vs CPython |
| `Timestamp.now_coarse()` | 3.7 ns | n/a | 235.1 ns | 63.0x vs CPython |
| `Instant.now()` | 22.7 ns | n/a | 52.1 ns | 2.3x vs CPython |
| `parse_rfc3339` (UTC 20B, SIMD) | 7.9 ns | n/a | 97.0 ns | 12.2x vs CPython |
| `parse_rfc3339` (frac + offset) | 13.8 ns | n/a | 128.7 ns | 9.4x vs CPython |
| `parse_http_date` (RFC 9110) | 10.9 ns | n/a | 2,294.1 ns | 210.8x vs CPython |
| `format_iso8601` (`String`, SSO) | 11.7 ns | 254.4 ns | 706.1 ns | 21.8x vs v0.2.3 · 60.6x vs CPython |
| `to_iso8601_bytes` (0-alloc) | 7.4 ns | 254.4 ns | 706.1 ns | 34.6x vs v0.2.3 · 96.0x vs CPython |
| `format_http_date` (`String`) | 41.2 ns | n/a | 1,423.5 ns | 34.6x vs CPython |
| `to_http_date_bytes` (0-alloc) | 5.7 ns | n/a | 1,423.5 ns | 249.3x vs CPython |
| `Duration.parse` (`"2h30m45s"`) | 8.9 ns | n/a | n/a | ~112M ops/s |
| `String(Duration)` | 10.8 ns | n/a | n/a | ~92M ops/s |
| `days_to_ymd` (Neri-Schneider EAF) | 2.24 ns | n/a | n/a | ~447M ops/s |
| `ymd_to_days` (Neri-Schneider EAF) | 0.28 ns | n/a | n/a | ~3.5B ops/s |
| `Duration.__add__` | 0.61 ns | 0.31 ns (sec-only) | 47.2 ns | 78.0x vs CPython |
| `Timestamp.__add__` | 0.61 ns | 0.38 ns (sec-only) | 57.8 ns | 95.5x vs CPython |
| `Timestamp.since` | 0.64 ns | 0.56 ns (sec-only) | 54.8 ns | 86.0x vs CPython |
| `hash(Timestamp)` | 2.12 ns | n/a | 48.0 ns | 22.6x vs CPython |
| `TimeZone.offset_at` (TZif 2026) | 1.67 ns | n/a | 57.6 ns | 34.5x vs CPython |
| `TimeZone.offset_at` (POSIX 2050) | 3.61 ns | n/a | 62.0 ns | 17.2x vs CPython |
| `ZonedDateTime.from_timestamp` | 14.2 ns | n/a | 265.3 ns | 18.7x vs CPython |

### Test machine

- **CPU:** Intel Xeon Platinum 8488C (`x86_64`, 16 cores / 32 threads, 768 KiB L1d, 32 MiB L2, 105 MiB L3)
- **Memory:** 123 GiB RAM
- **OS:** Linux `6.12.113-138.209.amzn2023.x86_64`
- **Toolchains:** Mojo `1.3.0 (421b1046)`, CPython `3.10.12`

## Where the gains come from

1. SSO, 2-digit LUT, and division-free formatting (21.8x to 34.6x faster than `v0.2.3`): `v0.2.3` built ISO 8601 strings through repeated `String` concatenations (254.4 ns). `v1.0.0` uses unsigned `split_epoch_secs` (eliminating signed `idiv`), 16-bit and 32-bit packed writes from a 200-byte `_DIGIT_PAIRS` table, and direct 20-byte SSO `String` (11.7 ns) or stack `Array[UInt8, 40]` (7.4 ns) output. Fixed 29-byte HTTP-date formatting writes 4-byte SIMD weekday/month chunks in 5.7 ns (249x faster than CPython).
2. Unified 16-byte SIMD and SWAR parsing (7.9 ns UTC, 13.8 ns frac + offset, 10.9 ns HTTP-date): a single 128-bit range check `(v - LO) <= HI` validates all digits and fixed separators in parallel, SWAR 64-bit multiplies decode 8-digit fractional nanoseconds without per-digit division, and branchless SIMD tables match 3-letter weekday and month names in 211x less time than CPython.
3. O(1) TZif direct buckets, cached POSIX TZ rules, and `ArcPointer[TzifData]` sharing (1.67 ns TZif, 3.61 ns POSIX 2050, 14.2 ns `ZonedDateTime.from_timestamp`): a 256-entry 97-day bucket table resolves 1970-2038 offsets in a single 32-byte SIMD load with zero `String` copies, a 64-year precomputed table resolves 2038-2101 POSIX DST rules in O(1), and `ArcPointer` sharing keeps `ZonedDateTime` construction allocation-free.
4. Coarse vDSO clock (3.7 ns): `Timestamp.now_coarse()` reads Linux's cached vDSO wall clock without an RDTSC calibration sequence.
