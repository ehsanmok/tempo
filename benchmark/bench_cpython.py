#!/usr/bin/env python3
"""CPython datetime + zoneinfo baseline benchmarks on the same host.

Run with:

    python3 benchmark/bench_cpython.py
"""

import email.utils
import time
from datetime import datetime, timedelta, timezone
from zoneinfo import ZoneInfo


def measure(label: str, fn, iters: int = 200_000) -> float:
    # Warmup
    for _ in range(2_000):
        fn()
    t0 = time.perf_counter_ns()
    for _ in range(iters):
        fn()
    elapsed_ns = time.perf_counter_ns() - t0
    ns_per_op = elapsed_ns / iters
    print(f"{label:<36} {ns_per_op:9.1f} ns/op")
    return ns_per_op


def main() -> None:
    iso_utc = "2026-04-06T14:30:00+00:00"
    iso_frac_off = "2026-04-06T20:00:00.123456+05:30"
    http_str = "Mon, 06 Apr 2026 14:30:00 GMT"
    dt_utc = datetime(2026, 4, 6, 14, 30, 0, tzinfo=timezone.utc)
    dt_2050 = datetime(2050, 7, 15, 12, 0, 0, tzinfo=timezone.utc)
    ny = ZoneInfo("America/New_York")
    td_a = timedelta(hours=1)
    td_b = timedelta(minutes=30)
    td_day = timedelta(days=1)
    dt_b = dt_utc + td_day

    print("CPython datetime / zoneinfo baseline:")
    print("-" * 52)
    measure("datetime.now(utc)", lambda: datetime.now(timezone.utc))
    measure("time.monotonic_ns()", time.monotonic_ns)
    measure("fromisoformat (UTC)", lambda: datetime.fromisoformat(iso_utc))
    measure(
        "fromisoformat (frac+offset)",
        lambda: datetime.fromisoformat(iso_frac_off),
    )
    measure(
        "parsedate_to_datetime (HTTP)",
        lambda: email.utils.parsedate_to_datetime(http_str),
    )
    measure("isoformat()", lambda: dt_utc.isoformat())
    measure(
        "format_datetime (HTTP-date)",
        lambda: email.utils.format_datetime(dt_utc, usegmt=True),
    )
    measure("timedelta + timedelta", lambda: td_a + td_b)
    measure("datetime + timedelta", lambda: dt_utc + td_day)
    measure("datetime - datetime", lambda: dt_b - dt_utc)
    measure("hash(datetime)", lambda: hash(dt_utc))
    measure("ZoneInfo.utcoffset (2026)", lambda: ny.utcoffset(dt_utc))
    measure("ZoneInfo.utcoffset (2050)", lambda: ny.utcoffset(dt_2050))
    measure("astimezone(America/New_York)", lambda: dt_utc.astimezone(ny))


if __name__ == "__main__":
    main()
