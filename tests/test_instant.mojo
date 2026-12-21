"""Tests for the monotonic Instant clock and POSIX sleep().

Run with:

    mojo -I . tests/test_instant.mojo

or via pixi:

    pixi run test-instant
"""

from std.testing import assert_equal, assert_false, assert_true
from tempo import Duration, Instant, sleep


def test_monotonic_and_sleep() raises:
    var t0 = Instant.now()
    sleep(Duration.from_millis(15))
    var t1 = Instant.now()

    assert_true(t1 >= t0)
    var elapsed = t1.duration_since(t0)
    assert_true(elapsed >= Duration.from_millis(10))
    assert_true(t0.elapsed() >= elapsed)

    # checked_duration_since returns None if receiver is earlier
    assert_true(Bool(t1.checked_duration_since(t0)))
    assert_false(Bool(t0.checked_duration_since(t1)))

    # Non-positive sleep is a clean no-op
    sleep(Duration.zero())
    sleep(Duration.from_millis(-5))


def test_coarse_clock_and_arithmetic() raises:
    var c0 = Instant.now_coarse()
    var c1 = Instant.now_coarse()
    assert_true(c1 >= c0)

    var base = Instant.now()
    var deadline = base + Duration.from_secs(60)
    assert_true(deadline > base)
    assert_false(deadline.is_past())
    assert_true(deadline.remaining() > Duration.zero())
    assert_equal(deadline - base, Duration.from_secs(60))
    assert_equal(deadline - Duration.from_secs(60), base)

    var past = base - Duration.from_secs(5)
    assert_true(past.is_past())
    assert_equal(past.remaining(), Duration.zero())


def main() raises:
    test_monotonic_and_sleep()
    test_coarse_clock_and_arithmetic()
    print("All instant tests passed.")
