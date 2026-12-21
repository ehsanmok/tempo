<p align="center">
  <img src="docs/logo.svg" alt="tempo logo" width="96" height="96">
</p>

<h1 align="center">tempo</h1>

<p align="center">
  <a href="https://github.com/ehsanmok/tempo/actions/workflows/ci.yml"><img src="https://github.com/ehsanmok/tempo/actions/workflows/ci.yml/badge.svg?branch=main" alt="CI"></a>
  <a href="https://ehsanmok.github.io/tempo/"><img src="https://github.com/ehsanmok/tempo/actions/workflows/docs.yaml/badge.svg?branch=main" alt="Docs"></a>
  <a href="https://prefix.dev/channels/mojo-forge/packages/tempo"><img src="https://img.shields.io/badge/mojo--forge-tempo-f59e0b" alt="mojo-forge"></a>
  <a href="https://www.rfc-editor.org/rfc/rfc8536.html"><img src="https://img.shields.io/badge/RFC%203339%20%C2%B7%209557%20%C2%B7%208536%20%C2%B7%209110%20%C2%B7%205322-14b8a6" alt="RFC 3339 · 9557 · 8536 · 9110 · 5322"></a>
  <a href="formal/REPORT.md"><img src="https://img.shields.io/badge/Lean%204-34%20Theorems%20%C2%B7%200%20sorry-6366f1" alt="Lean 4: 34 Theorems · 0 sorry"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-yellow.svg" alt="License: MIT"></a>
</p>

<p align="center">
  Fast, zero-dependency date, time, duration, monotonic clock, and IANA timezone library for Mojo.<br>
  Full docs and API reference at <a href="https://ehsanmok.github.io/tempo/">ehsanmok.github.io/tempo</a>.
</p>

```mojo
from tempo import (
    Date,
    DateTime,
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
    var parsed = Timestamp.parse_rfc3339("2026-04-06T20:00:00+05:30") # 16B SIMD parser (10.7 ns UTC)
    var http = parsed.format_http_date()                              # "Mon, 06 Apr 2026 14:30:00 GMT"

    comptime LAUNCH = Timestamp.parse_comptime["2026-12-21T00:00:00Z"]()

    var ny = TimeZone.load("America/New_York")                        # pure-Mojo RFC 8536 TZif + POSIX TZ
    var zdt = ZonedDateTime.from_timestamp(parsed, ny)                # 26.0 ns (ArcPointer-shared TZif)
    print(zdt.format_rfc9557())                                       # 2026-04-06T10:30:00-04:00[America/New_York]

    var t0 = Instant.now()                                            # monotonic clock (immune to NTP jumps)
    sleep(Duration.from_millis(10))
    print("elapsed:", t0.elapsed())                                   # e.g. 10.084211ms
```

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/diagrams/simd-codec-pipeline.dark.excalidraw.svg">
    <source media="(prefers-color-scheme: light)" srcset="docs/diagrams/simd-codec-pipeline.excalidraw.svg">
    <img src="docs/diagrams/simd-codec-pipeline.excalidraw.svg" alt="SIMD RFC 3339 parse and zero-allocation format pipeline" width="100%">
  </picture>
</p>

## What it includes

`tempo` is implemented in pure Mojo with direct POSIX `libc` calls (`clock_gettime`, `nanosleep`, `open`/`read`/`close`, `readlink`, `getenv`) and zero external runtime dependencies. CI runs on `linux-64`, `linux-aarch64`, and `osx-arm64`.

- **Nanosecond value types (`Timestamp`, `Duration`, `Instant`):** Normalized 16-byte `(Int64, Int32)` structs with branchless arithmetic (`0.62 ns`), SIMD hashing (`2.18 ns`, usable directly in `Dict` and `Set`), Linux `CLOCK_*_COARSE` fast paths (`3.5 ns`), and `EINTR`-safe POSIX `sleep()`.
- **Explicitly naive civil types (`Date`, `Time`, `DateTime`, `Weekday`):** Branchless Neri-Schneider Euclidean Affine Function (EAF) calendar math (`2.4 ns` `days_to_ymd`, `0.29 ns` `ymd_to_days`), exhaustively verified across all **3,652,425 days** from `0000-01-01` through `9999-12-31`, with ISO 8601 week dates and month-end clamping arithmetic (`Jan 31 + 1m -> Feb 28/29`).
- **Pure-Mojo IANA timezones (`Offset`, `TimeZone`, `ZonedDateTime`, `TzifData`):** Reads RFC 8536 TZif v1/v2/v3 files directly from `/usr/share/zoneinfo` with path-traversal protection, resolves post-2038 DST via full POSIX TZ rule evaluation (including southern-hemisphere and 30-minute `Australia/Lord_Howe` shifts), handles DST gaps and folds with 4 `Disambiguation` modes (`COMPATIBLE`, `EARLIER`, `LATER`, `REJECT`), and round-trips RFC 9557 IXDTF strings.
- **SIMD & zero-alloc codecs:** 16-byte SIMD RFC 3339 / ISO 8601 parser (`10.7 ns`), 200-byte 2-digit LUT zero-allocation SSO `format_iso8601()` (`13.9 ns`) and stack-buffer `to_iso8601_bytes()` (`10.9 ns`), RFC 9110 HTTP-date / RFC 2822 / RFC 850 / `asctime()` codecs, locale-free `strftime`/`strptime`, non-raising `try_parse_*`, and compile-time `parse_comptime["..."]()`.

## Install

Add `tempo` from [mojo-forge](https://prefix.dev/channels/mojo-forge/packages/tempo) to your project's `pixi.toml`:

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

Requires [pixi](https://pixi.sh). To track `main` from git (requires `preview = ["pixi-build"]` under `[workspace]`):

```toml
[dependencies]
tempo = { git = "https://github.com/ehsanmok/tempo.git", branch = "main" }
```

## Choosing a type

| Type | Size | Precision / Range | Best for |
|---|---|---|---|
| `Timestamp` | 16 B | UTC nanoseconds | Event logs, wire protocols, database timestamps, APIs |
| `Duration` | 16 B | Signed nanoseconds | Timeouts, spans, compact (`"2h30m"`) & ISO 8601 (`"PT2H30M"`) |
| `Instant` | 16 B | Monotonic nanoseconds | Latency measurement, stopwatches, deadlines, `sleep()` |
| `Date` / `Time` / `DateTime` | 8 / 8 / 16 B | Naive civil calendar | Birthdays, billing dates, schedules without a zone |
| `Offset` | 4 B | Fixed `±23:59:59` | RFC 3339 / RFC 2822 fixed UTC offsets |
| `TimeZone` / `ZonedDateTime` | 64 / 112 B | IANA TZif + POSIX TZ | Local wall-clock display, DST-aware calendar scheduling, RFC 9557 |

## Benchmarks

Measured on x86_64 Linux (`Mojo 1.3.0`) with runtime inputs guarded by `clobber_memory()` and `keep()`. Reproduce with `pixi run bench` and `python3 benchmark/bench_cpython.py`.

| Operation | `tempo v1.0.0` | `tempo v0.2.3` | CPython | Speedup |
|---|---:|---:|---:|---:|
| `Timestamp.now()` | **22.4 ns** | 23.4 ns | 249.6 ns | **11.1x** vs CPython |
| `Timestamp.now_coarse()` | **3.5 ns** | — | 249.6 ns | **70.9x** vs CPython |
| `parse_rfc3339` (UTC, SIMD) | **10.7 ns** | — | 107.2 ns | **10.0x** vs CPython |
| `parse_http_date` (RFC 9110) | **18.6 ns** | — | 2,400.3 ns | **129.4x** vs CPython |
| `format_iso8601` (`String`, SSO) | **13.9 ns** | 254.4 ns | 736.3 ns | **18.3x** vs v0.2.3 · **53.1x** vs CPython |
| `to_iso8601_bytes` (0-alloc) | **10.9 ns** | 254.4 ns | 736.3 ns | **23.4x** vs v0.2.3 · **67.7x** vs CPython |
| `to_http_date_bytes` (0-alloc) | **16.9 ns** | — | 1,480.8 ns | **87.8x** vs CPython |
| `days_to_ymd` / `ymd_to_days` | **2.4 / 0.29 ns** | — | — | **410M / 3.4B ops/s** |
| `Timestamp.__add__` | **0.62 ns** | 0.38 ns | 60.0 ns | **96.2x** vs CPython |
| `hash(Timestamp)` | **2.18 ns** | — | 48.4 ns | **22.2x** vs CPython |
| `ZonedDateTime.from_timestamp` | **26.0 ns** | — | 277.4 ns | **10.7x** vs CPython |

## Formal verification & RFC compliance

`tempo` ships a [`formal/`](formal/README.md) verification suite in **Lean 4.34.1** modeled on [`flare/formal`](https://github.com/ehsanmok/flare/tree/main/formal) — covering RFC 3339 (§5.6 leap seconds), RFC 9557 (IXDTF critical flags & `Z`/`-00:00` projection), RFC 8536 (TZif v1/v2/v3 & POSIX TZ), RFC 9110 (strict HTTP-date), RFC 5322 (email dates), Neri-Schneider EAF calendar math, `Duration` normalization, and DST disambiguation:

- **34 zero-`sorry` Lean 4 theorems** across 7 modules (`#print axioms` audited: standard axioms only).
- **7 source-hash fidelity anchors** (`pixi run formal-anchors`) linking every Lean impl model to its Mojo source body.
- **3,350 differential test cases** (`pixi run formal-difftest`) executing compiled Mojo drivers against the native Lean `tempo-oracle` across 9 targets (**0 mismatches**).
- **100% mutation kill rate** (`pixi run formal-mutate`: **21/21 mutants killed** across all 7 verified domains).

See [formal/REPORT.md](formal/REPORT.md) for the theorem inventory, RFC compliance matrix, and adversarial audit findings.

## Development & documentation

```bash
pixi run tests            # run all 6 test suites (including 3.65M-day sweep)
pixi run examples         # run core, timezone/DST, and stopwatch examples
pixi run bench            # run throughput benchmarks
pixi run precompile-check # verify warning-free compilation with -Werror
pixi run formal-check     # verify 34 Lean 4 theorems, axioms, and source-hash anchors
pixi run formal-difftest  # run Lean oracle vs compiled Mojo (3,350 cases)
pixi run formal-mutate    # run 21-mutant mutation testing suite (100% kill rate)
pixi run -e dev docs      # serve local mojodoc site
```

Documentation guides: [Overview](docs/index.md) · [Getting Started](docs/getting-started.md) · [Tutorial](docs/tutorial.md) · [Parsing & Formatting](docs/parsing-and-formatting.md) · [TimeZones & DST](docs/timezones-and-dst.md) · [Architecture](docs/architecture.md) · [Benchmarks](docs/benchmarks.md).

## License

MIT — see [LICENSE](LICENSE).
