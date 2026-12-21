"""Exhaustive tests for the nanosecond Duration type.

Run with:

    mojo -I . tests/test_duration.mojo

or via pixi:

    pixi run test-duration
"""

from std.collections import Dict
from std.testing import assert_equal, assert_false, assert_true
from tempo import Duration


def test_construction_and_factories() raises:
    var z = Duration()
    assert_equal(z.secs(), 0)
    assert_equal(z.subsec_nanos(), 0)
    assert_true(z.is_zero())
    assert_false(z.is_positive())
    assert_false(z.is_negative())

    assert_equal(Duration.from_nanos(500).nanos(), 500)
    assert_equal(Duration.from_micros(250).micros(), 250)
    assert_equal(Duration.from_millis(1_500).secs(), 1)
    assert_equal(Duration.from_millis(1_500).subsec_millis(), 500)
    assert_equal(Duration.from_secs(90).secs(), 90)
    assert_equal(Duration.from_minutes(2).secs(), 120)
    assert_equal(Duration.from_hours(3).secs(), 10_800)
    assert_equal(Duration.from_days(2).hours(), 48)
    assert_equal(Duration.from_weeks(1).days(), 7)

    var f = Duration.from_secs_f64(1.5)
    assert_equal(f.secs(), 1)
    assert_equal(f.subsec_millis(), 500)
    assert_equal(f.secs_f64(), 1.5)


def test_negative_normalization_and_truncation() raises:
    # -1.5s is stored internally as (-2s, +500_000_000ns),
    # and signed accessors truncate toward zero!
    var d = Duration.from_millis(-1_500)
    assert_true(d.is_negative())
    assert_equal(d.secs(), -1)
    assert_equal(d.subsec_millis(), -500)
    assert_equal(d.subsec_micros(), -500_000)
    assert_equal(d.subsec_nanos(), -500_000_000)
    assert_equal(d.millis(), -1_500)
    assert_equal(d.nanos(), -1_500_000_000)
    assert_equal(d.secs_f64(), -1.5)

    # -0.25s
    var sub = Duration.from_millis(-250)
    assert_equal(sub.secs(), 0)
    assert_equal(sub.subsec_millis(), -250)
    assert_equal(sub.millis(), -250)
    assert_equal(String(sub), "-250ms")

    # Normalization of raw constructor with out-of-range nanos (fits in Int32)
    var n1 = Duration(1, 1_500_000_000)
    assert_equal(n1.secs(), 2)
    assert_equal(n1.subsec_nanos(), 500_000_000)

    var n2 = Duration(1, -250_000_000)
    assert_equal(n2.secs(), 0)
    assert_equal(n2.subsec_nanos(), 750_000_000)


def test_arithmetic() raises:
    var a = Duration.from_millis(750)
    var b = Duration.from_millis(500)
    assert_equal((a + b).millis(), 1_250)
    assert_equal((b - a).millis(), -250)
    assert_equal((-a).millis(), -750)
    assert_equal((-a).abs().millis(), 750)
    assert_equal(Duration.zero().abs().nanos(), 0)

    # Scaling and integer division
    var scaled = Duration.from_millis(300) * 5
    assert_equal(scaled.millis(), 1_500)
    var neg_scaled = Duration.from_millis(300) * -4
    assert_equal(neg_scaled.millis(), -1_200)
    var halved = Duration.from_millis(1_500) // 2
    assert_equal(halved.millis(), 750)
    var neg_div = Duration.from_millis(-1_500) // 2
    assert_equal(neg_div.millis(), -750)

    # Sub-second carry & borrow across 1e9 boundary
    var c = Duration.from_nanos(999_999_999) + Duration.from_nanos(2)
    assert_equal(c.secs(), 1)
    assert_equal(c.subsec_nanos(), 1)
    var br = c - Duration.from_nanos(2)
    assert_equal(br.secs(), 0)
    assert_equal(br.subsec_nanos(), 999_999_999)


def test_comparisons_and_hashing() raises:
    var a = Duration.from_millis(-500)
    var b = Duration.from_millis(0)
    var c = Duration.from_millis(500)
    var d = Duration.from_nanos(500_000_000)

    assert_true(a < b)
    assert_true(b < c)
    assert_true(c == d)
    assert_false(a == c)
    assert_true(a != c)
    assert_true(c <= d)
    assert_true(c >= d)
    assert_true(c > b)

    assert_equal(hash(c), hash(d))
    var map = Dict[Duration, Int]()
    map[Duration.from_hours(1)] = 42
    map[Duration.from_millis(250)] = 7
    assert_equal(map[Duration.from_minutes(60)], 42)
    assert_equal(map[Duration.from_micros(250_000)], 7)


def test_formatting() raises:
    assert_equal(String(Duration.zero()), "0s")
    assert_equal(String(Duration.from_nanos(42)), "42ns")
    assert_equal(String(Duration.from_micros(15)), "15us")
    assert_equal(String(Duration.from_millis(250)), "250ms")
    assert_equal(String(Duration.from_secs(45)), "45s")
    assert_equal(String(Duration.from_millis(1_500)), "1.5s")
    assert_equal(String(Duration.from_minutes(5)), "5m0s")
    assert_equal(String(Duration.from_hours(2)), "2h0m0s")
    assert_equal(
        String(Duration.from_hours(1) + Duration.from_minutes(30)),
        "1h30m0s",
    )
    assert_equal(
        String(Duration.from_days(2) + Duration.from_hours(3)),
        "2d3h0m0s",
    )
    assert_equal(String(-Duration.from_hours(1)), "-1h0m0s")
    assert_equal(String(-Duration.from_millis(1_250)), "-1.25s")


def test_compact_parse_and_comptime() raises:
    assert_equal(Duration.parse("0s").nanos(), 0)
    assert_equal(Duration.parse("42ns").nanos(), 42)
    assert_equal(Duration.parse("15us").micros(), 15)
    assert_equal(Duration.parse("250ms").millis(), 250)
    assert_equal(Duration.parse("1.5s").millis(), 1_500)
    assert_equal(Duration.parse("1h30m").secs(), 5_400)
    assert_equal(Duration.parse("2d3h4m5s").secs(), 2 * 86400 + 3 * 3600 + 245)
    assert_equal(Duration.parse("1w").days(), 7)
    assert_equal(Duration.parse("-1h30m").secs(), -5_400)
    assert_equal(Duration.parse("+500ms").millis(), 500)
    assert_equal(Duration.parse("100µs").micros(), 100)

    # try_parse
    assert_true(Bool(Duration.try_parse("5m30s")))
    assert_equal(Duration.try_parse("5m30s").value().secs(), 330)
    assert_false(Bool(Duration.try_parse("")))
    assert_false(Bool(Duration.try_parse("10")))
    assert_false(Bool(Duration.try_parse("10x")))
    assert_false(Bool(Duration.try_parse("-")))

    # Zero-cost comptime parse
    comptime TIMEOUT = Duration.parse_comptime["5m30s"]()
    assert_equal(TIMEOUT.secs(), 330)


def test_iso8601_duration() raises:
    assert_equal(Duration.zero().format_iso8601(), "PT0S")
    assert_equal(Duration.from_secs(45).format_iso8601(), "PT45S")
    assert_equal(Duration.from_millis(1_500).format_iso8601(), "PT1.5S")
    assert_equal(
        (
            Duration.from_days(2)
            + Duration.from_hours(3)
            + Duration.from_minutes(4)
            + Duration.from_secs(5)
        ).format_iso8601(),
        "P2DT3H4M5S",
    )
    assert_equal(
        (-Duration.from_minutes(90)).format_iso8601(),
        "-PT1H30M",
    )

    # Round-trip parse_iso8601
    assert_equal(Duration.parse_iso8601("PT0S").nanos(), 0)
    assert_equal(
        Duration.parse_iso8601("P2DT3H4M5.5S").millis(),
        (2 * 86400 + 3 * 3600 + 245) * 1000 + 500,
    )
    assert_equal(Duration.parse_iso8601("-PT1H30M").secs(), -5400)
    assert_equal(Duration.parse_iso8601("P1W").days(), 7)
    assert_equal(Duration.parse_iso8601("PT0.001S").millis(), 1)

    # Invalid ISO durations raise
    var bad = False
    try:
        _ = Duration.parse_iso8601("P")
    except:
        bad = True
    assert_true(bad)

    var bad2 = False
    try:
        _ = Duration.parse_iso8601("PT")
    except:
        bad2 = True
    assert_true(bad2)


def test_adversarial_overflow_and_int64_min() raises:
    # Adversarial: huge digit strings and Int64 overflow MUST raise, not wrap!
    var bad_inputs = List[String]()
    bad_inputs.append("9223372036854775808s")
    bad_inputs.append("-9223372036854775809s")
    bad_inputs.append("9999999999999999999999999999999999999999s")
    bad_inputs.append("99999999999999999w")
    bad_inputs.append("9223372036854775807s1s")
    for i in range(len(bad_inputs)):
        var raised = False
        try:
            _ = Duration.parse(bad_inputs[i])
        except:
            raised = True
        assert_true(raised)

    var bad_iso = List[String]()
    bad_iso.append("PT9223372036854775808S")
    bad_iso.append("P999999999999999999W")
    bad_iso.append("PT99999999999999999999999999999999999999S")
    for i in range(len(bad_iso)):
        var raised = False
        try:
            _ = Duration.parse_iso8601(bad_iso[i])
        except:
            raised = True
        assert_true(raised)

    # Boundary: exact Int64.MAX seconds succeeds
    var max_d = Duration.parse("9223372036854775807s")
    assert_equal(max_d.secs(), Int64(9_223_372_036_854_775_807))

    # Adversarial: Int64.MIN minutes/hours/days must not overflow `-s`
    var min_d = Duration(Int64(-9_223_372_036_854_775_807) - Int64(1), 0)
    assert_equal(min_d.minutes(), Int64(-153_722_867_280_912_930))
    assert_equal(min_d.hours(), Int64(-2_562_047_788_015_215))
    assert_equal(min_d.days(), Int64(-106_751_991_167_300))


def main() raises:
    test_construction_and_factories()
    test_negative_normalization_and_truncation()
    test_arithmetic()
    test_comparisons_and_hashing()
    test_formatting()
    test_compact_parse_and_comptime()
    test_iso8601_duration()
    test_adversarial_overflow_and_int64_min()
    print("All duration tests passed.")
