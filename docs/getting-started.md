---
title: Getting Started
section: Getting Started
order: 1
summary: Install tempo from mojo-forge and start working with UTC timestamps, durations, civil dates, monotonic clocks, and IANA timezones.
---

# Getting started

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

To track `main` directly from git, enable `preview = ["pixi-build"]` under `[workspace]` and use a git dependency:

```toml
[dependencies]
tempo = { git = "https://github.com/ehsanmok/tempo.git", branch = "main" }
```

## Five-minute tour

Public types and functions are re-exported from the top-level `tempo` package:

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
    # 1. Nanosecond UTC wall clock and zero-alloc ISO 8601 / HTTP-date formatting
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

    # 4. Monotonic stopwatch (unaffected by NTP adjustments)
    var t0 = Instant.now()
    sleep(Duration.from_millis(10))
    print("Elapsed:     ", t0.elapsed())

    # 5. Pure-Mojo IANA timezone conversion (RFC 8536 TZif + POSIX TZ)
    var ny = TimeZone.load("America/New_York")
    var local = ZonedDateTime.from_timestamp(parsed, ny)
    print("New York:    ", local.format_rfc9557())
```

## Running inside a clone of `tempo`

Inside a local checkout, pass `-I .` when invoking `mojo` directly, or use the predefined `pixi` tasks:

```bash
pixi run tests            # all 6 test suites (including 3,652,425-day calendar sweep)
pixi run examples         # core tour, timezones/DST, and monotonic stopwatch
pixi run bench            # runtime throughput benchmarks
pixi run precompile-check # warning-free compilation with -Werror
pixi run formal-check     # Lean 4 proofs, axiom audit, source-hash anchors, spec.lock
pixi run formal-difftest  # Lean tempo-oracle vs compiled Mojo drivers (3,363 cases)
```

Continue to the [Tutorial](tutorial/01-timestamps-and-durations.md) for a walkthrough of every type and common pattern, or read [Formal Verification](formal-verification.md) to see how `tempo` proves its RFC codecs and calendar math in Lean 4.
