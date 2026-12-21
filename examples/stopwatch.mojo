"""Monotonic stopwatch, deadline tracking, and sleep example.

Run with:

    mojo -I . examples/stopwatch.mojo

or via pixi:

    pixi run example-stopwatch
"""

from tempo import Duration, Instant, sleep


def main():
    print("=" * 60)
    print("tempo v1.0.0 — Monotonic Instant & Deadlines")
    print("=" * 60)

    var start = Instant.now()
    var deadline = start + Duration.from_millis(50)

    var step = 0
    while not deadline.is_past():
        step += 1
        sleep(Duration.from_millis(12))
        print(
            "tick",
            step,
            "| elapsed:",
            start.elapsed(),
            "| remaining:",
            deadline.remaining(),
        )

    print("Finished after:", start.elapsed())
