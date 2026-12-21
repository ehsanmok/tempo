"""Exhaustive calendar, civil Date/Time/DateTime, Weekday, and ISO week tests.

Includes a complete 3,652,425-day sweep across every single calendar date from
`0000-01-01` through `9999-12-31`, cross-checking Neri-Schneider EAF math
against an independent Howard Hinnant reference implementation.

Run with:

    mojo -I . tests/test_calendar.mojo

or via pixi:

    pixi run test-calendar
"""

from std.testing import assert_equal, assert_false, assert_true
from tempo import Date, DateTime, Duration, Time, Weekday
from tempo._calendar import (
    days_in_month,
    days_in_year,
    days_to_ymd,
    is_leap_year,
    iso_week_date,
    nth_weekday_of_month,
    weekday_from_days,
    ymd_to_days,
)


def _hinnant_ymd_to_days(y_in: Int64, m_in: Int, d_in: Int) -> Int64:
    """Independent Howard Hinnant civil-from-days reference (Mojo // floors)."""
    var y = y_in - Int64(1 if m_in <= 2 else 0)
    var era = y // 400
    var yoe = y - era * 400
    var mp = Int64(m_in + (9 if m_in <= 2 else -3))
    var doy = (153 * mp + 2) // 5 + Int64(d_in) - 1
    var doe = yoe * 365 + yoe // 4 - yoe // 100 + doy
    return era * 146_097 + doe - 719_468


def _hinnant_days_to_ymd(z_in: Int64) -> Tuple[Int64, Int, Int]:
    """Independent Howard Hinnant days-to-civil reference (Mojo // floors)."""
    var z = z_in + 719_468
    var era = z // 146_097
    var doe = z - era * 146_097
    var yoe = (doe - doe // 1460 + doe // 36524 - doe // 146_096) // 365
    var y = yoe + era * 400
    var doy = doe - (365 * yoe + yoe // 4 - yoe // 100)
    var mp = (5 * doy + 2) // 153
    var d = Int(doy - (153 * mp + 2) // 5 + 1)
    var m = Int(mp + Int64(3 if mp < 10 else -9))
    if m <= 2:
        y += 1
    return (y, m, d)


def test_exhaustive_3_65m_day_sweep() raises:
    # 0000-01-01 = -719528, 9999-12-31 = 2932896 -> 3,652,425 days total!
    var start = ymd_to_days(0, 1, 1)
    var end = ymd_to_days(9999, 12, 31)
    assert_equal(start, -719_528)
    assert_equal(end, 2_932_896)
    assert_equal(end - start + 1, 3_652_425)

    var d = start
    while d <= end:
        var ymd = days_to_ymd(d)
        var href = _hinnant_days_to_ymd(d)
        if ymd[0] != href[0] or ymd[1] != href[1] or ymd[2] != href[2]:
            raise Error("days_to_ymd mismatch at day " + String(d))
        var back = ymd_to_days(ymd[0], ymd[1], ymd[2])
        if back != d:
            raise Error("ymd_to_days round-trip mismatch at day " + String(d))
        d += 1


def test_leap_years_and_negative_proleptic() raises:
    assert_true(is_leap_year(2000))
    assert_false(is_leap_year(1900))
    assert_true(is_leap_year(2024))
    assert_false(is_leap_year(2025))
    assert_false(is_leap_year(2100))
    assert_true(is_leap_year(2400))
    assert_true(is_leap_year(0))
    assert_true(is_leap_year(-4))
    assert_false(is_leap_year(-100))
    assert_true(is_leap_year(-400))

    assert_equal(days_in_year(2024), 366)
    assert_equal(days_in_year(2025), 365)
    assert_equal(days_in_month(2024, 2), 29)
    assert_equal(days_in_month(2025, 2), 28)

    # Negative proleptic years (before 0000-01-01)
    var prev_day = ymd_to_days(0, 1, 1) - 1
    var ymd = days_to_ymd(prev_day)
    assert_equal(ymd[0], -1)
    assert_equal(ymd[1], 12)
    assert_equal(ymd[2], 31)
    assert_equal(ymd_to_days(-1, 12, 31), prev_day)

    var ancient = ymd_to_days(-1000, 6, 15)
    assert_equal(ancient, _hinnant_ymd_to_days(-1000, 6, 15))
    var a_ymd = days_to_ymd(ancient)
    assert_equal(a_ymd[0], -1000)
    assert_equal(a_ymd[1], 6)
    assert_equal(a_ymd[2], 15)


def test_iso_week_dates() raises:
    var w1 = iso_week_date(2005, 1, 1)
    assert_equal(w1[0], 2004)
    assert_equal(w1[1], 53)
    assert_equal(w1[2], 6)

    var w2 = iso_week_date(2005, 1, 2)
    assert_equal(w2[0], 2004)
    assert_equal(w2[1], 53)
    assert_equal(w2[2], 7)

    var w3 = iso_week_date(2005, 1, 3)
    assert_equal(w3[0], 2005)
    assert_equal(w3[1], 1)
    assert_equal(w3[2], 1)

    var w4 = iso_week_date(2019, 12, 30)
    assert_equal(w4[0], 2020)
    assert_equal(w4[1], 1)
    assert_equal(w4[2], 1)

    var w5 = iso_week_date(2020, 12, 31)
    assert_equal(w5[0], 2020)
    assert_equal(w5[1], 53)
    assert_equal(w5[2], 4)

    var w6 = iso_week_date(2021, 1, 1)
    assert_equal(w6[0], 2020)
    assert_equal(w6[1], 53)
    assert_equal(w6[2], 5)

    # Round-trip Date.from_iso_week
    var dt = Date.from_iso_week(2020, 53, Weekday.FRIDAY)
    assert_equal(String(dt), "2021-01-01")
    var dt2 = Date.from_iso_week(2020, 1, Weekday.MONDAY)
    assert_equal(String(dt2), "2019-12-30")

    # nth_weekday_of_month returns days since 1970-01-01
    # (US DST: 2nd Sun of Mar 2026 = Mar 8; EU DST: last Sun of Mar 2026 = Mar 29)
    assert_equal(nth_weekday_of_month(2026, 3, 2, 0), ymd_to_days(2026, 3, 8))
    assert_equal(nth_weekday_of_month(2026, 3, 5, 0), ymd_to_days(2026, 3, 29))
    assert_equal(nth_weekday_of_month(2026, 11, 1, 0), ymd_to_days(2026, 11, 1))


def test_weekday() raises:
    assert_equal(weekday_from_days(0), 4)
    var thu = Weekday.THURSDAY
    assert_equal(thu.number_from_monday(), 4)
    assert_equal(thu.number_from_sunday(), 4)
    assert_equal(thu.short_name(), "Thu")
    assert_equal(thu.full_name(), "Thursday")
    assert_false(thu.is_weekend())
    assert_true(Weekday.SATURDAY.is_weekend())
    assert_true(Weekday.SUNDAY.is_weekend())
    assert_equal(Weekday.SUNDAY.number_from_sunday(), 0)
    assert_equal(Weekday.SUNDAY.next(), Weekday.MONDAY)
    assert_equal(Weekday.MONDAY.prev(), Weekday.SUNDAY)
    assert_equal(Weekday.FRIDAY.days_until(Weekday.MONDAY), 3)
    assert_equal(Weekday.MONDAY.days_until(Weekday.MONDAY), 0)


def test_date_api() raises:
    var d = Date.new(2026, 1, 31)
    assert_equal(d.year(), 2026)
    assert_equal(d.month(), 1)
    assert_equal(d.day(), 31)
    assert_equal(d.day_of_year(), 31)
    assert_equal(d.quarter(), 1)
    assert_equal(d.weekday(), Weekday.SATURDAY)
    assert_true(d.is_weekend())
    assert_equal(String(d), "2026-01-31")

    # Clamping month & year addition
    assert_equal(String(d.add_months(1)), "2026-02-28")
    assert_equal(String(Date.new(2024, 1, 31).add_months(1)), "2024-02-29")
    assert_equal(String(Date.new(2024, 2, 29).add_years(1)), "2025-02-28")
    assert_equal(String(Date.new(2024, 2, 29).add_years(4)), "2028-02-29")
    assert_equal(String(Date.new(2026, 3, 31).add_months(-1)), "2026-02-28")

    # Start/end of month & next/prev weekday
    assert_equal(String(d.start_of_month()), "2026-01-01")
    assert_equal(String(d.end_of_month()), "2026-01-31")
    assert_equal(String(Date.new(2024, 2, 10).end_of_month()), "2024-02-29")
    assert_equal(String(d.next_weekday(Weekday.MONDAY)), "2026-02-02")
    assert_equal(String(d.prev_weekday(Weekday.MONDAY)), "2026-01-26")

    # Ordinal
    assert_equal(String(Date.from_ordinal(2024, 60)), "2024-02-29")
    assert_equal(String(Date.from_ordinal(2025, 60)), "2025-03-01")

    # Parse & comptime
    assert_equal(Date.parse_iso8601("2026-04-06"), Date.new(2026, 4, 6))
    assert_false(Bool(Date.try_parse_iso8601("2025-02-29")))
    assert_false(Bool(Date.try_parse_iso8601("2026-04-31")))
    comptime EPOCH_DATE = Date.parse_comptime["1970-01-01"]()
    assert_equal(EPOCH_DATE.days_since_epoch(), 0)


def test_time_api() raises:
    assert_equal(String(Time.midnight()), "00:00:00")

    var t = Time.new(14, 30, 5, 123_456_789)
    assert_equal(t.hour(), 14)
    assert_equal(t.minute(), 30)
    assert_equal(t.second(), 5)
    assert_equal(t.nanosecond(), 123_456_789)
    assert_equal(t.microsecond(), 123_456)
    assert_equal(t.millisecond(), 123)
    assert_equal(String(t), "14:30:05.123456789")

    # Auto-grouped 3/6/9-digit fractional precision
    var t2 = Time.new(9, 5, 0, 500_000_000)
    assert_equal(String(t2), "09:05:00.500")

    # from_secs_since_midnight / from_nanos_since_midnight
    var from_s = Time.from_secs_since_midnight(12 * 3600 + 30 * 60)
    assert_equal(String(from_s), "12:30:00")

    # Parse & comptime
    assert_equal(Time.parse_iso8601("14:30:05.123456789"), t)
    assert_false(Bool(Time.try_parse_iso8601("24:00:00")))
    assert_false(Bool(Time.try_parse_iso8601("12:60:00")))
    comptime LUNCH = Time.parse_comptime["12:30:00"]()
    assert_equal(LUNCH.hour(), 12)
    assert_equal(LUNCH.minute(), 30)


def test_datetime_api() raises:
    var dt = DateTime.new(2026, 4, 6, 14, 30, 0, 250_000_000)
    assert_equal(String(dt), "2026-04-06T14:30:00.250")
    assert_equal(dt.weekday(), Weekday.MONDAY)

    var later = dt + Duration.from_hours(12)
    assert_equal(String(later), "2026-04-07T02:30:00.250")
    assert_equal((later - dt).hours(), 12)

    # Parse & comptime
    assert_equal(DateTime.parse_iso8601("2026-04-06T14:30:00.25"), dt)
    assert_equal(DateTime.parse_iso8601("2026-04-06 14:30:00.25"), dt)
    assert_false(Bool(DateTime.try_parse_iso8601("2026-04-06T14:30:00Z")))
    comptime RELEASE = DateTime.parse_comptime["2026-12-21T09:00:00"]()
    assert_equal(RELEASE.year(), 2026)
    assert_equal(RELEASE.month(), 12)
    assert_equal(RELEASE.day(), 21)


def main() raises:
    test_exhaustive_3_65m_day_sweep()
    test_leap_years_and_negative_proleptic()
    test_iso_week_dates()
    test_weekday()
    test_date_api()
    test_time_api()
    test_datetime_api()
    print("All calendar & civil type tests passed (3,652,425 days verified).")
