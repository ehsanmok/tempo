---
title: Benchmarks
section: Reference
order: 1
summary: Measured runtime latencies of tempo v1.0.0 compared against tempo v0.2.3 and CPython datetime/zoneinfo on the same host.
---

# Benchmarks

All benchmarks below were measured on the same x86_64 Linux host (`Mojo 1.3.0`) using runtime inputs guarded by `clobber_memory()` and `keep()` so LLVM cannot constant-fold any operation.

Reproduce locally:

```bash
pixi run bench
python3 benchmark/bench_cpython.py
```

## `tempo v1.0.0` vs. `tempo v0.2.3` vs. CPython

| Operation | `tempo v1.0.0` | `tempo v0.2.3` | CPython | Speedup |
|---|---:|---:|---:|---:|
| `Timestamp.now()` | **22.4 ns** | 23.4 ns | 249.6 ns | **11.1x** vs CPython |
| `Timestamp.now_coarse()` | **3.5 ns** | — | 249.6 ns | **70.9x** vs CPython |
| `Instant.now()` | **22.5 ns** | — | 56.0 ns | **2.5x** vs CPython |
| `parse_rfc3339` (UTC 20B, SIMD) | **10.7 ns** | — *(unchecked)* | 107.2 ns | **10.0x** vs CPython |
| `parse_rfc3339` (frac + offset) | **23.1 ns** | — | 136.4 ns | **5.9x** vs CPython |
| `parse_http_date` (RFC 9110) | **18.6 ns** | — | 2,400.3 ns | **129.4x** vs CPython |
| `format_iso8601` (`String`, SSO) | **13.9 ns** | 254.4 ns | 736.3 ns | **18.3x** vs v0.2.3 · **53.1x** vs CPython |
| `to_iso8601_bytes` (0-alloc) | **10.9 ns** | 254.4 ns | 736.3 ns | **23.4x** vs v0.2.3 · **67.7x** vs CPython |
| `format_http_date` (`String`) | **47.9 ns** | — | 1,480.8 ns | **30.9x** vs CPython |
| `to_http_date_bytes` (0-alloc) | **16.9 ns** | — | 1,480.8 ns | **87.8x** vs CPython |
| `Duration.parse` (`"2h30m45s"`) | **15.8 ns** | — | — | **~63M ops/s** |
| `String(Duration)` | **23.8 ns** | — | — | **~42M ops/s** |
| `days_to_ymd` (Neri-Schneider EAF) | **2.4 ns** | — | — | **~410M ops/s** |
| `ymd_to_days` (Neri-Schneider EAF) | **0.29 ns** | — | — | **~3.4B ops/s** |
| `Duration.__add__` | **0.62 ns** | 0.31 ns *(sec-only)* | 49.6 ns | **79.5x** vs CPython |
| `Timestamp.__add__` | **0.62 ns** | 0.38 ns *(sec-only)* | 60.0 ns | **96.2x** vs CPython |
| `Timestamp.since` | **0.66 ns** | 0.56 ns *(sec-only)* | 56.8 ns | **86.5x** vs CPython |
| `hash(Timestamp)` | **2.18 ns** | — | 48.4 ns | **22.2x** vs CPython |
| `TimeZone.offset_at` (TZif 2026) | **15.9 ns** | — | 51.8 ns | **3.3x** vs CPython |
| `TimeZone.offset_at` (POSIX 2050) | **32.0 ns** | — | 61.8 ns | **1.9x** vs CPython |
| `ZonedDateTime.from_timestamp` | **26.0 ns** | — | 277.4 ns | **10.7x** vs CPython |

## Where the gains come from

1. **SSO + 2-digit LUT formatting (18.3x faster than v0.2.3):** v0.2.3 built ISO 8601 strings via repeated `String` concatenations (`254.4 ns`). v1.0.0 writes directly into a 20-byte `String(unsafe_uninit_length=20)` SSO buffer using a 200-byte `_DIGIT_PAIRS` table (`13.9 ns`) or caller-owned `Array[UInt8, 40]` (`10.9 ns`).
2. **16-byte SIMD RFC 3339 parsing (10.7 ns):** Single unaligned 128-bit load checks all 12 date/time digits in parallel while enforcing strict leap-year, month-length, separator, and trailing-byte validation.
3. **`ArcPointer[TzifData]` sharing (6.3x faster zoned construction):** Moving `TimeZone`'s transition table behind `ArcPointer` cut `ZonedDateTime.from_timestamp` from `164.5 ns` down to `26.0 ns`.
4. **Coarse vDSO clock (`3.5 ns`):** `Timestamp.now_coarse()` reads the kernel's cached vDSO wall clock without an RDTSC calibration sequence.
