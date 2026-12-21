"""Fast, zero-dependency date, time, duration, and IANA timezone library for Mojo.

`tempo` delivers nanosecond-precision timekeeping, monotonic clocks, civil
calendar arithmetic, pure-Mojo RFC 8536 TZif & POSIX TZ timezones, and
SIMD-accelerated RFC 3339 / ISO 8601 / HTTP-date codecs across POSIX platforms
with zero external runtime dependencies.

## Core Types

- `Timestamp`: 16-byte UTC wall-clock instant (`clock_gettime(CLOCK_REALTIME)`)
  with nanosecond resolution, 16-byte SIMD RFC 3339 parsing, and zero-alloc
  ISO 8601 & RFC 9110 HTTP-date formatting.
- `Duration`: 16-byte signed nanosecond span with branchless arithmetic,
  compact human parsing (`"1d2h30m45.5s"`), and ISO 8601 duration support.
- `Instant`: 16-byte monotonic clock (`clock_gettime(CLOCK_MONOTONIC)`) for
  latency measurement, stopwatches, deadlines, and `sleep()`.
- `Date`, `Time`, `DateTime`, `Weekday`: compact civil calendar types backed by
  branchless Neri-Schneider Euclidean Affine Function (EAF) Gregorian math.
- `Offset`, `TimeZone`, `ZonedDateTime`, `Disambiguation`: fixed offsets,
  pure-Mojo RFC 8536 TZif + POSIX TZ rule resolution, DST gap/fold handling,
  and RFC 9557 IXDTF round-trips.

## Quick Start

```mojo
from tempo import Duration, Instant, Timestamp, TimeZone, ZonedDateTime

var now = Timestamp.now()
print(now.format_iso8601())

var ny = TimeZone.load("America/New_York")
var zdt = ZonedDateTime.from_timestamp(now, ny)
print(zdt)                      # e.g. "2026-07-04T12:00:00-04:00[America/New_York]"

var sw = Instant.now()
var later = now + Duration.from_hours(2) + Duration.from_millis(500)
print((later - now).millis())   # 7200500
print("elapsed:", sw.elapsed())
```

Full guides and API reference: <https://ehsanmok.github.io/tempo/>.
"""

from tempo.civil import Date, DateTime, Time, Weekday
from tempo.duration import Duration
from tempo.instant import Instant, sleep
from tempo.offset import Offset
from tempo.timestamp import Timestamp
from tempo.timezone import Disambiguation, TimeZone, ZonedDateTime
from tempo.tzif import PosixTzRule, TzifData, TzOffsetInfo
