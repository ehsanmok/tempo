---
title: 6. Recipes
section: Tutorial
order: 6
summary: Bucket events by minute, retry under one deadline, and generate a recurring local-time schedule.
---

# 6. Recipes

Each recipe here combines types from the earlier chapters to do one common job.

## Counting events per minute

The time types are hashable, so a truncated `Timestamp` works as a `Dict` key.

![Bucketing events by minute](../diagrams/event-bucketing.excalidraw.svg)

Each log line is parsed, rounded down to its minute and used to increment a count. A line that does not parse leaves the flow early.

```mojo
from std.collections import Dict
from tempo import Timestamp


def main() raises:
    var lines: List[String] = [
        "2026-04-06T14:30:05Z",
        "2026-04-06T14:30:59.9Z",
        "not a time",
        "2026-04-06T20:01:10+05:30",
    ]
    var counts = Dict[Timestamp, Int]()
    var skipped = 0

    for i in range(len(lines)):
        var parsed = Timestamp.try_parse_rfc3339(lines[i])
        if not parsed:
            skipped += 1
            continue
        var bucket = parsed.value().truncate_to_minutes()
        if bucket in counts:
            counts[bucket] += 1
        else:
            counts[bucket] = 1

    for entry in counts.items():
        print(entry.key, entry.value)
    print("skipped:", skipped)
```

<!-- output -->
```text
2026-04-06T14:30:00Z 2
2026-04-06T14:31:00Z 1
skipped: 1
```

The last line has a `+05:30` offset and lands in the 14:31 bucket, because bucketing happens on the UTC instant.

## Retrying under one deadline

Give a whole operation one budget, and let each retry back off within what is left. This extends the polling loop of [chapter 2](02-monotonic-clock.md) with a doubling delay.

```mojo
from tempo import Duration, Instant, sleep


def main():
    var deadline = Instant.now() + Duration.from_secs(10)
    var delay = Duration.from_millis(1)
    var attempt = 0

    while not deadline.is_past():
        attempt += 1
        if attempt == 4:
            print("succeeded on attempt", attempt)
            return
        var left = deadline.remaining()
        var pause = delay if delay < left else left
        print("attempt", attempt, "failed, waiting", pause)
        sleep(pause)
        delay = delay * 2

    print("gave up")
```

<!-- output -->
```text
attempt 1 failed, waiting 1ms
attempt 2 failed, waiting 2ms
attempt 3 failed, waiting 4ms
succeeded on attempt 4
```

The `attempt == 4` test stands in for your own call. Because `pause` never exceeds `remaining()`, the loop does not sleep past the deadline. The call itself needs its own timeout if it can block.

## A weekly meeting at the same local time

Compute each occurrence from the first one, and let `add_days` handle the DST change.

```mojo
from tempo import DateTime, TimeZone, ZonedDateTime


def main() raises:
    var ny = TimeZone.load("America/New_York")
    var first = ZonedDateTime.from_civil(DateTime.new(2026, 3, 2, 9, 0, 0), ny)

    for week in range(3):
        var meeting = first.add_days(Int64(7 * week))
        print(meeting.format("%a %d %b %H:%M %Z"), "=", meeting.timestamp())
```

<!-- output -->
```text
Mon 02 Mar 09:00 EST = 2026-03-02T14:00:00Z
Mon 09 Mar 09:00 EDT = 2026-03-09T13:00:00Z
Mon 16 Mar 09:00 EDT = 2026-03-16T13:00:00Z
```

The local time stays at 09:00 while the UTC time moves by an hour. A schedule built with `+ Duration.from_weeks(1)` would have drifted to 10:00 local time.

## Where to go next

- [Parsing & Formatting](../parsing-and-formatting.md) lists every grammar rule and `strftime` directive.
- [TimeZones & DST](../timezones-and-dst.md) covers TZif loading, POSIX TZ rules and RFC 9557.
- [Formal Verification](../formal-verification.md) explains how the codecs and calendar math are checked in Lean 4.
- [Architecture](../architecture.md) describes the internals.
