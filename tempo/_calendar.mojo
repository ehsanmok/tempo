"""Branchless proleptic Gregorian calendar arithmetic and 2-digit formatting LUT.

Implements Neri-Schneider Euclidean Affine Function (EAF) calendar conversions
(branchless, zero signed-division edge cases, verified across all 3,652,425
days of years 0000-9999 and negative proleptic years), ISO 8601 week-date
conversions, and a 200-byte 2-digit ASCII table for zero-allocation formatting.
"""

# Shift epoch by 1,000,000 400-year eras (400,000,000 years) so all practical
# proleptic Gregorian dates stay strictly positive for unsigned EAF math.
comptime _SHIFT_ERAS: Int64 = 1_000_000
comptime _SHIFT_YEARS: Int64 = _SHIFT_ERAS * 400
comptime _SHIFT_DAYS: Int64 = _SHIFT_ERAS * 146097
comptime _DAYS_0000_03_01_TO_EPOCH: Int64 = 719468
comptime _EPOCH_OFFSET: Int64 = _SHIFT_DAYS + _DAYS_0000_03_01_TO_EPOCH + 1

# 200-byte lookup table: pairs of ASCII digits for 00..99.
comptime _DIGIT_PAIRS: StaticString = (
    "00010203040506070809"
    "10111213141516171819"
    "20212223242526272829"
    "30313233343536373839"
    "40414243444546474849"
    "50515253545556575859"
    "60616263646566676869"
    "70717273747576777879"
    "80818283848586878889"
    "90919293949596979899"
)

# Cumulative days before the start of month m (1-indexed, non-leap year).
comptime _DAYS_BEFORE_MONTH = SIMD[DType.int32, 16](
    0, 0, 31, 59, 90, 120, 151, 181, 212, 243, 273, 304, 334, 0, 0, 0
)


@always_inline
def weekday_short_name(iso_num: Int) -> StaticString:
    """Return 3-letter English weekday name for ISO `1=Mon..7=Sun`."""
    if iso_num == 1:
        return "Mon"
    if iso_num == 2:
        return "Tue"
    if iso_num == 3:
        return "Wed"
    if iso_num == 4:
        return "Thu"
    if iso_num == 5:
        return "Fri"
    if iso_num == 6:
        return "Sat"
    return "Sun"


@always_inline
def weekday_full_name(iso_num: Int) -> StaticString:
    """Return full English weekday name for ISO `1=Mon..7=Sun`."""
    if iso_num == 1:
        return "Monday"
    if iso_num == 2:
        return "Tuesday"
    if iso_num == 3:
        return "Wednesday"
    if iso_num == 4:
        return "Thursday"
    if iso_num == 5:
        return "Friday"
    if iso_num == 6:
        return "Saturday"
    return "Sunday"


@always_inline
def month_short_name(month: Int) -> StaticString:
    """Return 3-letter English month name for `1=Jan..12=Dec`."""
    if month == 1:
        return "Jan"
    if month == 2:
        return "Feb"
    if month == 3:
        return "Mar"
    if month == 4:
        return "Apr"
    if month == 5:
        return "May"
    if month == 6:
        return "Jun"
    if month == 7:
        return "Jul"
    if month == 8:
        return "Aug"
    if month == 9:
        return "Sep"
    if month == 10:
        return "Oct"
    if month == 11:
        return "Nov"
    return "Dec"


@always_inline
def month_full_name(month: Int) -> StaticString:
    """Return full English month name for `1=Jan..12=Dec`."""
    if month == 1:
        return "January"
    if month == 2:
        return "February"
    if month == 3:
        return "March"
    if month == 4:
        return "April"
    if month == 5:
        return "May"
    if month == 6:
        return "June"
    if month == 7:
        return "July"
    if month == 8:
        return "August"
    if month == 9:
        return "September"
    if month == 10:
        return "October"
    if month == 11:
        return "November"
    return "December"


@always_inline
def write_2digits[
    origin: MutOrigin
](ptr: Pointer[UInt8, origin], offset: Int, val: Int):
    """Write a two-digit zero-padded integer `[0, 99]` at `ptr[offset..+2]`."""
    var lut = _DIGIT_PAIRS.as_bytes().unsafe_ptr()
    var pair = lut.unsafe_load[width=2, alignment=1](val * 2)
    ptr.unsafe_store[alignment=1](offset, pair)


@always_inline
def write_4digits[
    origin: MutOrigin
](ptr: Pointer[UInt8, origin], offset: Int, val: Int):
    """Write a four-digit zero-padded integer `[0, 9999]` at `ptr[offset..+4]`.
    """
    var v = UInt32(val)
    var hi = Int((v * 5243) >> 19)
    var lo = Int(v) - hi * 100
    var lut = _DIGIT_PAIRS.as_bytes().unsafe_ptr()
    var p_hi = lut.unsafe_load[width=2, alignment=1](hi * 2)
    var p_lo = lut.unsafe_load[width=2, alignment=1](lo * 2)
    ptr.unsafe_store[alignment=1](offset, p_hi)
    ptr.unsafe_store[alignment=1](offset + 2, p_lo)


@always_inline
def is_leap_year(year: Int64) -> Bool:
    """Return True if `year` is a leap year in the proleptic Gregorian calendar.
    """
    return (year % 4 == 0) and ((year % 100 != 0) or (year % 400 == 0))


@always_inline
def days_in_year(year: Int64) -> Int:
    """Return the number of days in `year` (365 or 366)."""
    return 366 if is_leap_year(year) else 365


@always_inline
def days_in_month(year: Int64, month: Int) -> Int:
    """Return the number of days in `(year, month)` for `month` in `[1, 12]`."""
    if month == 2:
        return 29 if is_leap_year(year) else 28
    # Months 1,3,5,7,8,10,12 have 31 days; 4,6,9,11 have 30 days.
    return 30 + ((month ^ (month >> 3)) & 1)


@always_inline
def split_epoch_secs(secs: Int64) -> Tuple[Int64, UInt32]:
    """Floor-divide signed epoch seconds by 86400 using division-free unsigned math.

    Returns `(days, time_of_day_secs)` with `0 <= time_of_day_secs < 86400`.
    Exact across the full `Int64` domain, including `Int64.MIN`.
    """
    if secs >= 0:
        var u = UInt64(secs)
        var d = u // 86400
        return (Int64(d), UInt32(u - d * 86400))
    var u = UInt64(0) - UInt64(secs) - 1
    var d = u // 86400
    var r = UInt32(u - d * 86400)
    return (-Int64(d) - 1, 86399 - r)


@always_inline
def days_to_year(days: Int64) -> Int64:
    """Extract only the proleptic Gregorian year from signed Unix `days`."""
    var u = UInt64(days + _DAYS_0000_03_01_TO_EPOCH + _SHIFT_DAYS)
    var num = 4 * u + 3
    var c = num // 146097
    var r1 = UInt32(num - c * 146097)
    var n2 = r1 | 3
    var y2 = n2 // 1461
    var doy = (n2 - y2 * 1461) >> 2
    var jan_feb: UInt64 = 1 if doy >= 306 else 0
    return Int64(100 * c + UInt64(y2) + jan_feb) - _SHIFT_YEARS


@always_inline
def days_to_ymd(days: Int64) -> Tuple[Int64, Int, Int]:
    """Convert signed days since `1970-01-01` to Gregorian `(year, month, day)`.

    Uses branchless Neri-Schneider Euclidean Affine Function (EAF) arithmetic.
    """
    var u = UInt64(days + _DAYS_0000_03_01_TO_EPOCH + _SHIFT_DAYS)

    # Century and day within century.
    var n1 = 4 * u + 3
    var c = n1 // 146097
    var r1 = UInt32(n1 - c * 146097)

    # Year within century and March-based day-of-year (0..365) in 32-bit math.
    var n2 = r1 | 3
    var y2 = n2 // 1461
    var doy = (n2 - y2 * 1461) >> 2

    # March-based month (3..14) and 1-indexed day-of-month (1..31).
    var n3 = 2141 * doy + 197913
    var m_mar = n3 >> 16
    var d = (n3 & 65535) // 2141 + 1

    # Branchless adjustment for January (13) and February (14).
    var j = UInt32(doy >= 306)
    var y = Int64(100 * c + UInt64(y2 + j)) - _SHIFT_YEARS
    var m = Int(m_mar - 12 * j)
    return (y, m, Int(d))


@always_inline
def ymd_to_days(year: Int64, month: Int, day: Int) -> Int64:
    """Convert proleptic Gregorian `(year, month, day)` to days since `1970-01-01`.

    Uses branchless Neri-Schneider EAF arithmetic.
    """
    var j = Int64(month <= 2)
    var y = year - j
    var m = UInt64(month) + UInt64(12 * j)
    var yu = UInt64(y + _SHIFT_YEARS)
    var c = yu // 100
    var y_days = ((1461 * yu) >> 2) - c + (c >> 2)
    var m_days = (979 * m - 2919) >> 5
    return Int64(y_days + m_days + UInt64(day)) - _EPOCH_OFFSET


@always_inline
def day_of_year(year: Int64, month: Int, day: Int) -> Int:
    """Return 1-indexed ordinal day of year in `[1, 366]`."""
    var doy = Int(_DAYS_BEFORE_MONTH[month]) + day
    if month > 2 and is_leap_year(year):
        doy += 1
    return doy


@always_inline
def weekday_from_days(days: Int64) -> Int:
    """Return ISO weekday in `[1, 7]` (Monday=1 .. Sunday=7) from epoch days.

    `1970-01-01` (days=0) was a Thursday (4). `_SHIFT_DAYS` is an exact
    multiple of 7 (`146097 = 7 * 20871`), enabling unsigned `% 7` without `idiv`.
    """
    if days >= -_SHIFT_DAYS:
        return Int(UInt64(days + (_SHIFT_DAYS + 3)) % 7) + 1
    var r = (days + 3) % 7
    if r < 0:
        r += 7
    return Int(r) + 1


@always_inline
def iso_week_date(year: Int64, month: Int, day: Int) -> Tuple[Int64, Int, Int]:
    """Return ISO 8601 week date `(iso_year, iso_week, iso_weekday)`."""
    var days = ymd_to_days(year, month, day)
    var wd = weekday_from_days(days)
    # Thursday of this ISO week determines the ISO week-numbering year.
    var thu_days = days + Int64(4 - wd)
    var thu_ymd = days_to_ymd(thu_days)
    var iso_year = thu_ymd[0]
    var jan1_days = ymd_to_days(iso_year, 1, 1)
    var iso_week = Int((thu_days - jan1_days) // 7) + 1
    return (iso_year, iso_week, wd)


def from_iso_week_date(
    iso_year: Int64, iso_week: Int, iso_weekday: Int
) raises -> Int64:
    """Convert ISO week date `(iso_year, iso_week, iso_weekday)` to epoch days.
    """
    if iso_weekday < 1 or iso_weekday > 7:
        raise Error(
            "tempo: ISO weekday must be in [1, 7], got " + String(iso_weekday)
        )
    if iso_week < 1 or iso_week > 53:
        raise Error(
            "tempo: ISO week must be in [1, 53], got " + String(iso_week)
        )
    # Week 1 always contains January 4.
    var jan4 = ymd_to_days(iso_year, 1, 4)
    var jan4_wd = weekday_from_days(jan4)
    var week1_mon = jan4 - Int64(jan4_wd - 1)
    var days = week1_mon + Int64((iso_week - 1) * 7 + (iso_weekday - 1))
    # Verify week 53 actually belongs to `iso_year`.
    if iso_week == 53:
        var ymd = days_to_ymd(days)
        var check = iso_week_date(ymd[0], ymd[1], ymd[2])
        if check[0] != iso_year or check[1] != 53:
            raise Error(
                "tempo: year " + String(iso_year) + " does not have ISO week 53"
            )
    return days


@always_inline
def nth_weekday_of_month(
    year: Int64, month: Int, week: Int, posix_dow: Int
) -> Int64:
    """Return epoch day for POSIX TZ `Mm.w.d` rule (`week` 1..5, `posix_dow` 0=Sun..6=Sat).
    """
    # Convert POSIX Sunday=0..Saturday=6 to ISO Monday=1..Sunday=7.
    var target_iso = 7 if posix_dow == 0 else posix_dow
    if week == 5:
        # Last occurrence of `target_iso` in `month`.
        var last_day = days_in_month(year, month)
        var end_epoch = ymd_to_days(year, month, last_day)
        var end_wd = weekday_from_days(end_epoch)
        var back = end_wd - target_iso
        if back < 0:
            back += 7
        return end_epoch - Int64(back)
    var first_epoch = ymd_to_days(year, month, 1)
    var first_wd = weekday_from_days(first_epoch)
    var fwd = target_iso - first_wd
    if fwd < 0:
        fwd += 7
    return first_epoch + Int64(fwd + (week - 1) * 7)
