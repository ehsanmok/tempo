---
title: 2. The monotonic clock
section: Tutorial
order: 2
summary: Time code and enforce timeouts with Instant, which never moves backwards.
---

# 2. The monotonic clock

The wall clock can be stepped by NTP or by a person, so the difference of two readings is not a reliable measure of elapsed time. `Instant` reads `CLOCK_MONOTONIC`, which only moves forward.

## Timing a piece of work

```mojo
from tempo import Duration, Instant, sleep


def main():
    var start = Instant.now()
    sleep(Duration.from_millis(20))
    var took = start.elapsed()

    print("at least 20ms:", took >= Duration.from_millis(20))

    var end = Instant.now()
    print("forward:      ", end > start)
    print("reverse:      ", "Some" if start.checked_duration_since(end) else "None")
```

<!-- output -->
```text
at least 20ms: True
forward:       True
reverse:       None
```

The program prints comparisons because the measured time differs from run to run. `print(took)` would show the reading itself.

`Instant` is deliberately opaque: it has no date, no formatting to a calendar, and no conversion to `Timestamp`. The only useful things to do with two of them are to compare them and to subtract them. `checked_duration_since` returns `None` when the argument is later than the receiver, where plain subtraction would give a negative `Duration`.

`sleep()` takes a `Duration`. It returns at once for zero or negative values.

## Deadlines

A timeout is easier to pass around as a point than as a span. Compute `Instant.now() + budget` once, and every step asks the same value how much time is left.

![Polling until ready or until the deadline passes](../diagrams/deadline-loop.excalidraw.svg)

Follow the loop in the diagram: check the deadline, try the work, and if it is not ready, sleep for the shorter of the retry interval and the time remaining.

```mojo
from tempo import Duration, Instant, sleep


def poll(mut attempts: Int, ready_on: Int, budget: Duration) -> Bool:
    var deadline = Instant.now() + budget
    var interval = Duration.from_millis(5)

    while not deadline.is_past():
        attempts += 1
        if attempts == ready_on:
            return True
        var left = deadline.remaining()
        sleep(interval if interval < left else left)

    return False


def main():
    var attempts = 0
    print("ready:", poll(attempts, 3, Duration.from_secs(10)), "after", attempts, "attempts")

    var never = 0
    print("ready:", poll(never, -1, Duration.from_millis(30)))

    var past = Instant.now() - Duration.from_secs(1)
    print("past:", past.is_past(), "| remaining:", past.remaining())
```

<!-- output -->
```text
ready: True after 3 attempts
ready: False
past: True | remaining: 0s
```

`remaining()` is clamped to zero, so it is always safe to hand to `sleep()`. `is_past()` on an `Instant` is true once the clock has reached the deadline.

## Coarse reads

`Instant.now_coarse()` and `Timestamp.now_coarse()` read the Linux `CLOCK_*_COARSE` clocks, which are cheaper to read and have millisecond tick granularity. On macOS they fall back to the fine clock. Use them for high-frequency metrics where that resolution is enough, and do not mix a coarse reading with a fine one in one subtraction. See [Benchmarks](../benchmarks.md) for the cost of each.

Next: [3. Civil dates and times](03-civil-dates-and-times.md)
