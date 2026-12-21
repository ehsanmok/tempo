"""Monotonic clock instant for measuring elapsed time, latency, and deadlines.

`Instant` is backed by POSIX `clock_gettime(CLOCK_MONOTONIC)` and is strictly
separated from wall-clock `Timestamp`: it cannot move backwards during NTP
adjustments or leap-second smearing and cannot accidentally be compared with or
serialized as a calendar date.

Example:

```mojo
from tempo import Instant, Duration, sleep

var start = Instant.now()
sleep(Duration.from_millis(5))
print("elapsed:", start.elapsed())

var deadline = Instant.now() + Duration.from_secs(2)
print("remaining:", deadline.remaining())
```
"""

from std.collections import Optional
from std.hash import Hasher
from tempo._platform import monotonic_now, monotonic_now_coarse, sleep_ns
from tempo.duration import Duration

comptime _NANOS_PER_SEC: Int32 = 1_000_000_000


def sleep(d: Duration):
    """Sleep the current thread for `d` using POSIX `nanosleep(2)`.

    Non-positive durations return immediately. Interrupted sleeps (`EINTR`)
    resume automatically for the remaining time.

    Args:
        d: Duration to sleep.
    """
    if not d.is_positive():
        return
    sleep_ns(d.raw_secs(), d.raw_nsecs())


struct Instant(
    Comparable,
    Copyable,
    Defaultable,
    Equatable,
    Hashable,
    ImplicitlyCopyable,
    Movable,
    Writable,
):
    """A measurement of a monotonically non-decreasing POSIX clock.

    Opaque to calendar time; use `elapsed()`, `duration_since()`, or `-` to
    obtain a nanosecond `Duration`, and `+` / `-` with `Duration` to compute
    deadlines.
    """

    var _secs: Int64
    var _nsecs: Int32

    @always_inline
    def __init__(out self):
        """Construct the zero monotonic instant."""
        self._secs = 0
        self._nsecs = 0

    @staticmethod
    @always_inline
    def _from_raw(secs: Int64, nsecs: Int32) -> Instant:
        var inst = Instant()
        inst._secs = secs
        inst._nsecs = nsecs
        return inst

    # -------------------------------------------------------------------------
    # Clock sampling
    # -------------------------------------------------------------------------

    @staticmethod
    @always_inline
    def now() -> Instant:
        """Capture the current monotonic instant via `CLOCK_MONOTONIC`.

        Returns:
            An `Instant` representing the current monotonic clock reading.
        """
        var tv = monotonic_now()
        return Instant._from_raw(tv[0], tv[1])

    @staticmethod
    @always_inline
    def now_coarse() -> Instant:
        """Capture a fast coarse monotonic instant (~5 ns on Linux).

        Uses `CLOCK_MONOTONIC_COARSE` on Linux (millisecond tick granularity,
        no HPET/TSC serialization) and falls back to `CLOCK_MONOTONIC` on
        macOS and BSD.
        """
        var tv = monotonic_now_coarse()
        return Instant._from_raw(tv[0], tv[1])

    # -------------------------------------------------------------------------
    # Elapsed & Deadline helpers
    # -------------------------------------------------------------------------

    @always_inline
    def elapsed(self) -> Duration:
        """Return the `Duration` elapsed since this instant was captured."""
        return Instant.now().duration_since(self)

    @always_inline
    def duration_since(self, earlier: Instant) -> Duration:
        """Return the signed `Duration` from `earlier` to `self` (`self - earlier`).

        Args:
            earlier: Reference monotonic instant.

        Returns:
            A nanosecond `Duration` (non-negative when `self >= earlier`).
        """
        var ns = self._nsecs - earlier._nsecs
        var borrow = Int32(ns < 0)
        return Duration._from_normalized(
            self._secs - earlier._secs - Int64(borrow),
            ns + borrow * _NANOS_PER_SEC,
        )

    @always_inline
    def checked_duration_since(self, earlier: Instant) -> Optional[Duration]:
        """Return `Some(self - earlier)` if `self >= earlier`, otherwise `None`.
        """
        if self < earlier:
            return None
        return self.duration_since(earlier)

    @always_inline
    def is_past(self) -> Bool:
        """Return True if this deadline instant is at or before `Instant.now()`.
        """
        return Instant.now() >= self

    @always_inline
    def remaining(self) -> Duration:
        """Return time remaining until this deadline, clamped to `Duration.zero()`.
        """
        var now = Instant.now()
        if now >= self:
            return Duration.zero()
        return self.duration_since(now)

    # -------------------------------------------------------------------------
    # Arithmetic
    # -------------------------------------------------------------------------

    @always_inline
    def __add__(self, d: Duration) -> Instant:
        """Shift this instant forward (or backward) by a `Duration`."""
        var ns = self._nsecs + d.raw_nsecs()
        var carry = Int32(ns >= _NANOS_PER_SEC)
        return Instant._from_raw(
            self._secs + d.raw_secs() + Int64(carry),
            ns - carry * _NANOS_PER_SEC,
        )

    @always_inline
    def __sub__(self, d: Duration) -> Instant:
        """Shift this instant backward by a `Duration`."""
        var ns = self._nsecs - d.raw_nsecs()
        var borrow = Int32(ns < 0)
        return Instant._from_raw(
            self._secs - d.raw_secs() - Int64(borrow),
            ns + borrow * _NANOS_PER_SEC,
        )

    @always_inline
    def __sub__(self, earlier: Instant) -> Duration:
        """Return the `Duration` from `earlier` to `self`."""
        return self.duration_since(earlier)

    # -------------------------------------------------------------------------
    # Comparison, Hashing, Formatting
    # -------------------------------------------------------------------------

    @always_inline
    def __eq__(self, other: Instant) -> Bool:
        return self._secs == other._secs and self._nsecs == other._nsecs

    @always_inline
    def __ne__(self, other: Instant) -> Bool:
        return self._secs != other._secs or self._nsecs != other._nsecs

    @always_inline
    def __lt__(self, other: Instant) -> Bool:
        if self._secs != other._secs:
            return self._secs < other._secs
        return self._nsecs < other._nsecs

    @always_inline
    def __le__(self, other: Instant) -> Bool:
        if self._secs != other._secs:
            return self._secs < other._secs
        return self._nsecs <= other._nsecs

    @always_inline
    def __gt__(self, other: Instant) -> Bool:
        if self._secs != other._secs:
            return self._secs > other._secs
        return self._nsecs > other._nsecs

    @always_inline
    def __ge__(self, other: Instant) -> Bool:
        if self._secs != other._secs:
            return self._secs > other._secs
        return self._nsecs >= other._nsecs

    @always_inline
    def __hash__[H: Hasher](self, mut hasher: H):
        hasher._update_with_simd(
            SIMD[DType.int64, 2](self._secs, Int64(self._nsecs))
        )

    def write_to[W: Writer](self, mut writer: W):
        """Write a debug representation of the monotonic instant."""
        writer.write("Instant(", self._secs, "s+", self._nsecs, "ns)")

    def __str__(self) -> String:
        return String(self)
