"""Exhaustive tests for the nanosecond UTC Timestamp type.

Run with:

    mojo -I . tests/test_timestamp.mojo

or via pixi:

    pixi run test-timestamp
"""

from std.collections import Dict
from std.testing import assert_equal, assert_false, assert_true
from tempo import Date, DateTime, Duration, Time, Timestamp


def test_factories_and_accessors() raises:
    var ep = Timestamp.unix_epoch()
    assert_equal(ep.unix_secs(), 0)
    assert_equal(ep.unix_ms(), 0)
    assert_equal(ep.unix_us(), 0)
    assert_equal(ep.unix_ns(), 0)
    assert_equal(ep.nsecs(), 0)

    var t_ms = Timestamp.from_unix_ms(1_500)
    assert_equal(t_ms.unix_secs(), 1)
    assert_equal(t_ms.millis(), 500)
    assert_equal(t_ms.unix_ms(), 1_500)

    var t_us = Timestamp.from_unix_us(1_234_567)
    assert_equal(t_us.unix_secs(), 1)
    assert_equal(t_us.usecs(), 234_567)
    assert_equal(t_us.unix_us(), 1_234_567)

    var t_ns = Timestamp.from_unix_ns(1_000_000_789)
    assert_equal(t_ns.unix_secs(), 1)
    assert_equal(t_ns.nsecs(), 789)
    assert_equal(t_ns.unix_ns(), 1_000_000_789)

    var t_utc = Timestamp.from_utc(2026, 4, 6, 14, 30, 5, 123_456_789)
    assert_equal(t_utc.format_iso8601(), "2026-04-06T14:30:05.123456789Z")
    assert_equal(t_utc.date(), Date.new(2026, 4, 6))
    assert_equal(t_utc.time(), Time.new(14, 30, 5, 123_456_789))

    var t_dt = Timestamp.from_date_time(
        DateTime(Date.new(2026, 1, 1), Time.midnight())
    )
    assert_equal(t_dt.unix_secs(), 1_767_225_600)

    var t_parts = Timestamp.from_parts(100, 500)
    assert_equal(t_parts.unix_secs(), 100)
    assert_equal(t_parts.nsecs(), 500)


def test_pre_1970_negative_timestamps() raises:
    # 1969-12-31T23:59:59.5Z -> unix_secs = -1, nsecs = 500_000_000
    var t = Timestamp.from_unix_ms(-500)
    assert_equal(t.unix_secs(), -1)
    assert_equal(t.nsecs(), 500_000_000)
    assert_equal(t.unix_ms(), -500)
    assert_equal(t.format_iso8601(), "1969-12-31T23:59:59.500Z")

    # Round-trip pre-1970 parse
    var parsed = Timestamp.parse_iso8601("1969-12-31T23:59:59.5Z")
    assert_equal(parsed, t)

    # Whole negative second
    var t2 = Timestamp.from_unix_secs(-86_400)
    assert_equal(t2.format_iso8601(), "1969-12-31T00:00:00Z")


def test_clocks() raises:
    var wall = Timestamp.now()
    var coarse = Timestamp.now_coarse()
    assert_true(wall.unix_secs() > 1_577_836_800)
    assert_true(coarse.unix_secs() > 1_577_836_800)
    assert_true((wall - coarse).abs() < Duration.from_secs(1))


def test_arithmetic_and_truncation() raises:
    var t = Timestamp.parse_iso8601("2026-04-06T14:35:42.987654321Z")
    assert_equal(
        t.truncate_to_millis().format_iso8601(), "2026-04-06T14:35:42.987Z"
    )
    assert_equal(t.truncate_to_secs().format_iso8601(), "2026-04-06T14:35:42Z")
    assert_equal(
        t.truncate_to_minutes().format_iso8601(), "2026-04-06T14:35:00Z"
    )
    assert_equal(t.truncate_to_hours().format_iso8601(), "2026-04-06T14:00:00Z")
    assert_equal(t.truncate_to_days().format_iso8601(), "2026-04-06T00:00:00Z")

    # Operators + and -
    var later = t + Duration.from_hours(2)
    assert_equal(later.since(t), Duration.from_hours(2))
    assert_equal(later - t, Duration.from_hours(2))
    assert_equal(later - Duration.from_hours(2), t)

    # Sub-second carry & borrow
    var c = Timestamp(10, 999_999_999) + Duration.from_nanos(5)
    assert_equal(c.unix_secs(), 11)
    assert_equal(c.nsecs(), 4)
    var b = c - Duration.from_nanos(5)
    assert_equal(b.unix_secs(), 10)
    assert_equal(b.nsecs(), 999_999_999)


def test_zero_alloc_byte_formatting() raises:
    var t = Timestamp.parse_iso8601("2026-04-06T14:30:00Z")
    var iso_bytes = t.to_iso8601_bytes()
    assert_equal(iso_bytes[1], 20)
    assert_equal(iso_bytes[0][0], UInt8(ord("2")))
    assert_equal(iso_bytes[0][19], UInt8(ord("Z")))

    var http_bytes = t.to_http_date_bytes()
    assert_equal(http_bytes[0], UInt8(ord("M")))
    assert_equal(http_bytes[28], UInt8(ord("T")))
    assert_equal(t.format_http_date(), "Mon, 06 Apr 2026 14:30:00 GMT")


def test_comparisons_and_dict_hashing() raises:
    var a = Timestamp(1_000, 100)
    var b = Timestamp(1_000, 200)
    var c = Timestamp(1_000, 200)
    assert_true(a < b)
    assert_true(b == c)
    assert_true(a != b)
    assert_true(b <= c)
    assert_true(b >= c)
    assert_true(b > a)
    assert_equal(hash(b), hash(c))

    var d = Dict[Timestamp, Int]()
    d[a] = 1
    d[b] = 2
    assert_equal(d[a], 1)
    assert_equal(d[c], 2)


def main() raises:
    test_factories_and_accessors()
    test_pre_1970_negative_timestamps()
    test_clocks()
    test_arithmetic_and_truncation()
    test_zero_alloc_byte_formatting()
    test_comparisons_and_dict_hashing()
    print("All timestamp tests passed.")
