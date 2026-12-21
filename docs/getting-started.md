---
title: Getting Started
section: Getting Started
order: 1
summary: Install tempo from mojo-forge and start working with UTC timestamps, durations, civil dates, monotonic clocks, and IANA timezones.
---

# Getting Started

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

To track `main` directly from git (requires `preview = ["pixi-build"]` under `[workspace]`):

```toml
[dependencies]
tempo = { git = "https://github.com/ehsanmok/tempo.git", branch = "main" }
```

## Five-minute tour

Everything in the public API is re-exported from the top-level `tempo` package:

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
    # 1. Nanosecond UTC wall clock + zero-alloc ISO 8601 & HTTP-date formatting
    var now = Timestamp.now()
    print("UTC ISO 8601:", now.format_iso8601())
    print("HTTP-date:   ", now.format_http_date())

    # 2. 16-byte SIMD RFC 3339 parsing and compile-time constants
    var parsed = Timestamp.parse_rfc3339("2026-04-06T20:00:00.123456789+05:30")
    comptime LAUNCH = Timestamp.parse_comptime["2026-12-21T00:00:00Z"]()
    print("Normalized:  ", parsed, "| Launch:", LAUNCH)

    # 3. Signed nanosecond durations
    var timeout = Duration.parse("2m30s500ms")
    print("Timeout:     ", timeout, "| ISO:", timeout.format_iso8601())

    # 4. Monotonic stopwatch (immune to NTP jumps)
    var t0 = Instant.now()
    sleep(Duration.from_millis(10))
    print("Elapsed:     ", t0.elapsed())

    # 5. Pure-Mojo IANA timezone conversion (RFC 8536 TZif + POSIX TZ)
    var ny = TimeZone.load("America/New_York")
    var local = ZonedDateTime.from_timestamp(parsed, ny)
    print("New York:    ", local.format_rfc9557())
```

## Running inside a clone of `tempo`

```bash
pixi run tests            # all 6 test suites (including 3,652,425-day calendar sweep)
pixi run examples         # core tour, timezones/DST, and monotonic stopwatch
pixi run bench            # runtime throughput benchmarks
pixi run precompile-check # verify warning-free compilation with -Werror
```
