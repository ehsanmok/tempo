<p align="center">
  <img src="docs/logo.svg" alt="tempo logo" width="104" height="104">
</p>

<h1 align="center">tempo</h1>

<p align="center">
  <a href="https://prefix.dev/channels/mojo-forge/packages/tempo"><img src="https://img.shields.io/badge/mojo--forge-v1.0.0-f59e0b?style=flat-square" alt="mojo-forge v1.0.0"></a>
  <a href="https://github.com/ehsanmok/tempo/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/ehsanmok/tempo/ci.yml?branch=main&label=CI&style=flat-square" alt="CI"></a>
  <a href="https://ehsanmok.github.io/tempo/"><img src="https://img.shields.io/github/actions/workflow/status/ehsanmok/tempo/docs.yaml?branch=main&label=docs&style=flat-square" alt="Docs"></a>
  <a href="docs/formal-verification.md"><img src="https://img.shields.io/badge/Lean%204-34%20theorems%20%C2%B7%200%20sorry-6366f1?style=flat-square" alt="Lean 4: 34 theorems, 0 sorry"></a>
  <a href="formal/REPORT.md"><img src="https://img.shields.io/badge/RFC-3339%20%C2%B7%209557%20%C2%B7%208536%20%C2%B7%209110%20%C2%B7%205322-14b8a6?style=flat-square" alt="RFC 3339, 9557, 8536, 9110, 5322"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-eab308?style=flat-square" alt="License: MIT"></a>
</p>

<p align="center">
  Zero-dependency date, time, duration, monotonic clock, and IANA timezone library for Mojo.<br>
  Calendar math, codecs, TZif parsing, and DST rules are proved against the RFCs in Lean 4.<br>
  Guides and API reference at <a href="https://ehsanmok.github.io/tempo/">ehsanmok.github.io/tempo</a>.
</p>

```mojo
from tempo import (
    Disambiguation,
    Duration,
    Instant,
    TimeZone,
    Timestamp,
    ZonedDateTime,
    sleep,
)

def main() raises:
    var now = Timestamp.now()                                         # nanosecond UTC (22.4 ns; now_coarse() 3.5 ns)
    var parsed = Timestamp.parse_rfc3339("2026-04-06T20:00:00+05:30") # 16-byte SIMD parser (10.7 ns UTC)
    var http = parsed.format_http_date()                              # "Mon, 06 Apr 2026 14:30:00 GMT"

    comptime LAUNCH = Timestamp.parse_comptime["2026-12-21T00:00:00Z"]()

    var ny = TimeZone.load("America/New_York")                        # pure-Mojo RFC 8536 TZif + POSIX TZ
    var zdt = ZonedDateTime.from_timestamp(parsed, ny)                # 26.0 ns (ArcPointer-shared TZif)
    print(zdt.format_rfc9557())                                       # 2026-04-06T10:30:00-04:00[America/New_York]

    var t0 = Instant.now()                                            # monotonic clock, unaffected by NTP steps
    sleep(Duration.from_millis(10))
    print("elapsed:", t0.elapsed())
```

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/diagrams/simd-codec-pipeline.dark.excalidraw.svg">
    <source media="(prefers-color-scheme: light)" srcset="docs/diagrams/simd-codec-pipeline.excalidraw.svg">
    <img src="docs/diagrams/simd-codec-pipeline.excalidraw.svg" alt="SIMD RFC 3339 parse and zero-allocation format pipeline" width="100%">
  </picture>
</p>

## What tempo provides

`tempo` is written in pure Mojo with direct POSIX `libc` calls (`clock_gettime`, `nanosleep`, `readlink`, `getenv`) and no external runtime libraries. The C declarations come from the source-only [`libc`](https://github.com/magmalake/libc.mojo) package, so `tempo` can share a program with other libraries that call the same functions. Packages build on `linux-64`, `linux-aarch64`, and `osx-arm64`.

- `Timestamp`, `Duration`, and `Instant` are normalized 16-byte `(Int64, Int32)` structs with branchless arithmetic (0.62 ns), SIMD hashing (2.18 ns, usable directly in `Dict` and `Set`), Linux `CLOCK_*_COARSE` vDSO reads (3.5 ns), and `EINTR`-safe `sleep()`.
- `Date`, `Time`, `DateTime`, and `Weekday` are explicitly naive civil calendar types backed by branchless Neri-Schneider Euclidean Affine Function (EAF) arithmetic (2.4 ns `days_to_ymd`, 0.29 ns `ymd_to_days`). The test suite sweeps all 3,652,425 days from `0000-01-01` through `9999-12-31`, and calendar arithmetic clamps overflowing month ends (`Jan 31 + 1 month -> Feb 28/29`).
- `Offset`, `TimeZone`, `ZonedDateTime`, `TzifData`, and `PosixTzRule` read RFC 8536 TZif v1/v2/v3 files directly from `/usr/share/zoneinfo` with path-traversal checks, evaluate post-2038 POSIX TZ rules (including southern-hemisphere DST and 30-minute `Australia/Lord_Howe` shifts), resolve DST gaps and folds with four `Disambiguation` modes (`COMPATIBLE`, `EARLIER`, `LATER`, `REJECT`), and round-trip RFC 9557 IXDTF strings.
- Codecs include a 16-byte SIMD and SWAR RFC 3339 and ISO 8601 parser (7.9 ns), a 200-byte 2-digit lookup-table formatter that fits 20-byte UTC strings inside Mojo's inline SSO `String` (11.7 ns) or writes stack bytes directly (7.4 ns), strict RFC 9110 HTTP-date (10.9 ns parse / 5.7 ns zero-alloc format) and RFC 5322 email-date parsers, locale-free `strftime`/`strptime`, non-raising `try_parse_*`, and compile-time `parse_comptime["..."]()`.
- Core calendar math, duration normalization, RFC parsers, TZif validation, and DST disambiguation are formally verified in Lean 4, backed by differential and mutation testing.

## Install

Add `tempo` from [mojo-forge](https://prefix.dev/channels/mojo-forge/packages/tempo) to your `pixi.toml`:

```toml
[workspace]
channels = [
  "https://prefix.dev/mojo-forge",
  "https://conda.modular.com/max",
  "conda-forge",
]
platforms = ["linux-64", "linux-aarch64", "osx-arm64"]

[dependencies]
mojo = ">=1.3.0,<2.0.0"
tempo = ">=1.0.0,<2.0.0"
```

```bash
pixi install
```

Requires [pixi](https://pixi.sh). To track `main` directly from git, add `preview = ["pixi-build"]` under `[workspace]` and point to the repository:

```toml
[dependencies]
tempo = { git = "https://github.com/ehsanmok/tempo.git", branch = "main" }
```

## Choosing a type

| Type | Size | Precision or range | Use when you need |
|---|---|---|---|
| `Timestamp` | 16 B | UTC nanoseconds | Event logs, wire protocols, database timestamps, APIs |
| `Duration` | 16 B | Signed nanoseconds | Timeouts, spans, compact (`"2h30m"`) and ISO 8601 (`"PT2H30M"`) |
| `Instant` | 16 B | Monotonic nanoseconds | Latency measurement, stopwatches, deadlines, `sleep()` |
| `Date` / `Time` / `DateTime` | 8 / 8 / 16 B | Naive civil calendar | Birthdays, billing dates, schedules without a zone |
| `Offset` | 4 B | Fixed `±23:59:59` | RFC 3339 and RFC 5322 fixed UTC offsets |
| `TimeZone` / `ZonedDateTime` | 64 / 112 B | IANA TZif + POSIX TZ | Local wall-clock display, DST-aware calendar scheduling, RFC 9557 |

## Formal verification

[`formal/`](formal/README.md) treats Lean 4 specifications as the source of truth for `tempo`. Every RFC parser, calendar bijection, duration invariant, TZif validator, and DST disambiguation rule is specified in Lean 4.34.1 first, proved with zero `sorry` and standard axioms only, and checked against compiled Mojo code on every change.

- 34 audited Lean 4 theorems across 7 modules (`Calendar`, `Duration`, `Disambiguation`, `Tzif`, `Rfc3339`, `Rfc9557`, `HttpDate`), covering RFC 3339 section 5.6 leap seconds, RFC 9557 critical flags and `Z`/`-00:00` offset projection, RFC 8536 TZif v1/v2/v3 validation, RFC 9110 strict HTTP-date, RFC 5322 email dates, Neri-Schneider EAF bijection across ±400 million years, `Duration` normalization, and all 4 DST disambiguation modes.
- 7 source-hash fidelity anchors (`pixi run formal-anchors`) linking each Lean impl model to the normalized Mojo source body it mirrors, plus a human-only `formal/spec.lock` (`formal/scripts/spec_guard.py`) and a `formal-drift` pre-commit hook that reject unreviewed spec changes or stale models.
- 3,363 differential test cases (`pixi run formal-difftest`) executing compiled Mojo drivers side by side with the native Lean `tempo-oracle` across 9 targets (0 mismatches), with automatic binary delta-minimization on any divergence.
- 25/25 mutants killed (`pixi run formal-mutate`, 100% kill rate) across all 7 verified domains.
- The formal-first audit and differential fuzzer caught 10 real bugs in `tempo` before release (including colonless `±HHMM` accepted under strict RFC 3339, unvalidated HTTP/RFC 5322 weekdays, missing field-boundary whitespace, non-NUL-terminated TZif designation buffers, `Int64.MIN` division overflow, and `Duration.parse` silent integer wrapping), all fixed with regression tests.

Read [Formal Verification](docs/formal-verification.md) for the full method and workflow, or [formal/REPORT.md](formal/REPORT.md) for the theorem inventory and audit log.

## Benchmarks

Measured on x86_64 Linux (`Mojo 1.3.0`) with runtime inputs guarded by `clobber_memory()` and `keep()`. Reproduce with `pixi run bench` and `python3 benchmark/bench_cpython.py`.

| Operation | `tempo v1.0.0` | `tempo v0.2.3` | CPython | Speedup |
|---|---:|---:|---:|---:|
| `Timestamp.now()` | 22.5 ns | 23.4 ns | 235.1 ns | 10.4x vs CPython |
| `Timestamp.now_coarse()` | 3.7 ns | n/a | 235.1 ns | 63.0x vs CPython |
| `parse_rfc3339` (UTC, SIMD) | 7.9 ns | n/a | 97.0 ns | 12.2x vs CPython |
| `parse_http_date` (RFC 9110) | 10.9 ns | n/a | 2,294.1 ns | 210.8x vs CPython |
| `format_iso8601` (`String`, SSO) | 11.7 ns | 254.4 ns | 706.1 ns | 21.8x vs v0.2.3 · 60.6x vs CPython |
| `to_iso8601_bytes` (0-alloc) | 7.4 ns | 254.4 ns | 706.1 ns | 34.6x vs v0.2.3 · 96.0x vs CPython |
| `to_http_date_bytes` (0-alloc) | 5.7 ns | n/a | 1,423.5 ns | 249.3x vs CPython |
| `Duration.parse` (`"2h30m45s"`) | 8.9 ns | n/a | n/a | ~112M ops/s |
| `days_to_ymd` / `ymd_to_days` | 2.24 / 0.28 ns | n/a | n/a | 447M / 3.5B ops/s |
| `Timestamp.__add__` | 0.61 ns | 0.38 ns | 57.8 ns | 95.5x vs CPython |
| `TimeZone.offset_at` (TZif / POSIX 2050) | 1.67 / 3.61 ns | n/a | 57.6 / 62.0 ns | 34.5x / 17.2x vs CPython |
| `ZonedDateTime.from_timestamp` | 14.2 ns | n/a | 265.3 ns | 18.7x vs CPython |

Test machine: Intel Xeon Platinum 8488C (x86_64, 16 cores / 32 threads, 32 MiB L2, 105 MiB L3), 123 GiB RAM, Linux 6.12 (`amzn2023`), Mojo `1.3.0 (421b1046)`, CPython `3.10.12`.

## Documentation

| Guide | Topics |
|---|---|
| [Overview](docs/index.md) | Package layout and type summary |
| [Getting Started](docs/getting-started.md) | Installation from `mojo-forge`, five-minute tour, local commands |
| [Tutorial](docs/tutorial/01-timestamps-and-durations.md) | Six chapters: timestamps and durations, the monotonic clock, civil dates, parsing and formatting, time zones and DST, recipes |
| [Parsing & Formatting](docs/parsing-and-formatting.md) | Strict RFC 3339 vs. ISO 8601, leap seconds, RFC 9110 HTTP-date, RFC 5322 email dates, `strftime`/`strptime`, duration codecs |
| [TimeZones & DST](docs/timezones-and-dst.md) | Pure-Mojo TZif loading, post-2038 POSIX TZ rules, gap/fold `Disambiguation`, physical vs. civil arithmetic, RFC 9557 IXDTF |
| [Formal Verification](docs/formal-verification.md) | FV-first Lean 4 methodology, 34 theorems, `spec.lock`, differential oracle, mutation testing, and bugs caught |
| [Architecture](docs/architecture.md) | Module graph, 16-byte normalization, Neri-Schneider EAF math, SIMD parsing, and `ArcPointer` TZif sharing |
| [Benchmarks](docs/benchmarks.md) | Complete latency table and methodology against `v0.2.3` and CPython |

## Development

```bash
pixi run tests            # all 6 test suites (including 3,652,425-day calendar sweep)
pixi run examples         # core tour, timezones/DST, and monotonic stopwatch
pixi run bench            # runtime throughput benchmarks
pixi run precompile-check # verify warning-free compilation with -Werror
pixi run formal-check     # 34 Lean 4 theorems, axiom audit, anchors, and spec.lock guard
pixi run formal-difftest  # Lean tempo-oracle vs compiled Mojo drivers (3,363 cases)
pixi run formal-mutate    # 25-mutant mutation suite (100% kill rate)
pixi run -e dev docs      # serve local mojodoc site
```

## License

[MIT](LICENSE)
