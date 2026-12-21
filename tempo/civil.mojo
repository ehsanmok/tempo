"""Naive civil calendar types: `Weekday`, `Date`, `Time`, and `DateTime`.

These types represent wall-clock calendar values independent of any timezone or
UTC offset. Convert a civil `DateTime` to an instant explicitly via
`Timestamp.from_date_time()` or `ZonedDateTime.from_civil()` so timezone-naive
and timezone-aware values can never be mixed silently.
"""

from std.collections import Array, Optional
from std.hash import Hasher
from tempo._calendar import (
    day_of_year,
    days_in_month,
    days_in_year,
    days_to_ymd,
    from_iso_week_date,
    is_leap_year,
    iso_week_date,
    weekday_from_days,
    weekday_full_name,
    weekday_short_name,
    write_2digits,
    write_4digits,
    ymd_to_days,
)
from tempo._platform import realtime_now, string_from_bytes
from tempo.duration import Duration

comptime _NANOS_PER_SEC: Int64 = 1_000_000_000
comptime _SECS_PER_DAY: Int64 = 86400


@always_inline
def _parse_uint_slice(b: Span[UInt8, _], start: Int, end: Int) -> Int:
    """Parse ASCII decimal digits in `b[start..end]`, returning -1 on error."""
    var acc = 0
    for i in range(start, end):
        var d = Int(b[i]) - 48
        if d < 0 or d > 9:
            return -1
        acc = acc * 10 + d
    return acc


@always_inline
def _write_subsec_iso[
    origin: MutOrigin
](ptr: Pointer[UInt8, origin], pos: Int, nsecs: Int32) -> Int:
    """Write `.fff` / `.ffffff` / `.fffffffff` at `ptr[pos..]` if `nsecs > 0`.
    """
    if nsecs == 0:
        return pos
    ptr[unsafe_offset=pos] = 46  # '.'
    var v = Int(nsecs)
    var ms = v // 1_000_000
    var rem1 = v - ms * 1_000_000
    var us = rem1 // 1_000
    var ns = rem1 - us * 1_000

    # Write 3-digit milliseconds.
    var d0 = ms // 100
    ptr[unsafe_offset=pos + 1] = UInt8(48 + d0)
    write_2digits(ptr, pos + 2, ms - d0 * 100)
    if rem1 == 0:
        return pos + 4

    # Write 3-digit microseconds.
    var u0 = us // 100
    ptr[unsafe_offset=pos + 4] = UInt8(48 + u0)
    write_2digits(ptr, pos + 5, us - u0 * 100)
    if ns == 0:
        return pos + 7

    # Write 3-digit nanoseconds.
    var n0 = ns // 100
    ptr[unsafe_offset=pos + 7] = UInt8(48 + n0)
    write_2digits(ptr, pos + 8, ns - n0 * 100)
    return pos + 10


def _comptime_parse_date[s: StringLiteral]() -> Date:
    var res = Date.try_parse_iso8601(StringSpan(s))
    debug_assert(res.__bool__(), "tempo: invalid compile-time Date literal")
    return res.value()


def _comptime_parse_time[s: StringLiteral]() -> Time:
    var res = Time.try_parse_iso8601(StringSpan(s))
    debug_assert(res.__bool__(), "tempo: invalid compile-time Time literal")
    return res.value()


def _comptime_parse_datetime[s: StringLiteral]() -> DateTime:
    var res = DateTime.try_parse_iso8601(StringSpan(s))
    debug_assert(res.__bool__(), "tempo: invalid compile-time DateTime literal")
    return res.value()


# =============================================================================
# Weekday
# =============================================================================


struct Weekday(
    Comparable,
    Copyable,
    Defaultable,
    Equatable,
    Hashable,
    ImplicitlyCopyable,
    Movable,
    Writable,
):
    """ISO 8601 day of the week (`MONDAY = 1` through `SUNDAY = 7`)."""

    var _value: UInt8

    comptime MONDAY = Weekday._unchecked(1)
    """Monday (ISO 1)."""
    comptime TUESDAY = Weekday._unchecked(2)
    """Tuesday (ISO 2)."""
    comptime WEDNESDAY = Weekday._unchecked(3)
    """Wednesday (ISO 3)."""
    comptime THURSDAY = Weekday._unchecked(4)
    """Thursday (ISO 4)."""
    comptime FRIDAY = Weekday._unchecked(5)
    """Friday (ISO 5)."""
    comptime SATURDAY = Weekday._unchecked(6)
    """Saturday (ISO 6)."""
    comptime SUNDAY = Weekday._unchecked(7)
    """Sunday (ISO 7)."""

    @always_inline
    def __init__(out self):
        """Construct Monday (ISO 1)."""
        self._value = 1

    @staticmethod
    @always_inline
    def _unchecked(iso_num: Int) -> Weekday:
        var w = Weekday()
        w._value = UInt8(iso_num)
        return w

    @staticmethod
    def from_iso(iso_num: Int) raises -> Weekday:
        """Construct a Weekday from ISO 8601 day number (`1 = Mon .. 7 = Sun`).
        """
        if iso_num < 1 or iso_num > 7:
            raise Error(
                "tempo: ISO weekday must be in [1, 7], got " + String(iso_num)
            )
        return Weekday._unchecked(iso_num)

    @always_inline
    def number_from_monday(self) -> Int:
        """Return ISO weekday number (`1 = Monday .. 7 = Sunday`)."""
        return Int(self._value)

    @always_inline
    def number_from_sunday(self) -> Int:
        """Return POSIX/Sunday-first weekday number (`0 = Sunday .. 6 = Saturday`).
        """
        return 0 if self._value == 7 else Int(self._value)

    @always_inline
    def short_name(self) -> StaticString:
        """Return 3-letter English name (`"Mon"` .. `"Sun"`)."""
        return weekday_short_name(Int(self._value))

    @always_inline
    def full_name(self) -> StaticString:
        """Return full English name (`"Monday"` .. `"Sunday"`)."""
        return weekday_full_name(Int(self._value))

    @always_inline
    def is_weekend(self) -> Bool:
        """Return True for Saturday or Sunday."""
        return self._value >= 6

    @always_inline
    def next(self) -> Weekday:
        """Return the following day of the week."""
        return Weekday._unchecked(
            1 if self._value == 7 else Int(self._value) + 1
        )

    @always_inline
    def prev(self) -> Weekday:
        """Return the preceding day of the week."""
        return Weekday._unchecked(
            7 if self._value == 1 else Int(self._value) - 1
        )

    @always_inline
    def days_since(self, other: Weekday) -> Int:
        """Return days elapsed from `other` to `self` in `[0, 6]`."""
        var diff = Int(self._value) - Int(other._value)
        return diff + 7 if diff < 0 else diff

    @always_inline
    def days_until(self, other: Weekday) -> Int:
        """Return days from `self` until `other` in `[0, 6]`."""
        return other.days_since(self)

    @always_inline
    def __eq__(self, other: Weekday) -> Bool:
        return self._value == other._value

    @always_inline
    def __ne__(self, other: Weekday) -> Bool:
        return self._value != other._value

    @always_inline
    def __lt__(self, other: Weekday) -> Bool:
        return self._value < other._value

    @always_inline
    def __le__(self, other: Weekday) -> Bool:
        return self._value <= other._value

    @always_inline
    def __gt__(self, other: Weekday) -> Bool:
        return self._value > other._value

    @always_inline
    def __ge__(self, other: Weekday) -> Bool:
        return self._value >= other._value

    @always_inline
    def __hash__[H: Hasher](self, mut hasher: H):
        hasher._update_with_simd(SIMD[DType.uint8, 1](self._value))

    def write_to[W: Writer](self, mut writer: W):
        writer.write(self.full_name())

    def __str__(self) -> String:
        return String(self.full_name())


# =============================================================================
# Date
# =============================================================================


struct Date(
    Comparable,
    Copyable,
    Defaultable,
    Equatable,
    Hashable,
    ImplicitlyCopyable,
    Movable,
    Writable,
):
    """A proleptic Gregorian calendar date (`year`, `month`, `day`) in 8 bytes.
    """

    var _year: Int32
    var _month: UInt8
    var _day: UInt8

    @always_inline
    def __init__(out self):
        """Construct the Unix epoch date (`1970-01-01`)."""
        self._year = 1970
        self._month = 1
        self._day = 1

    @staticmethod
    @always_inline
    def _unchecked(year: Int, month: Int, day: Int) -> Date:
        var d = Date()
        d._year = Int32(year)
        d._month = UInt8(month)
        d._day = UInt8(day)
        return d

    @staticmethod
    def new(year: Int, month: Int, day: Int) raises -> Date:
        """Construct a validated proleptic Gregorian `Date`."""
        if year < -999_999 or year > 999_999:
            raise Error("tempo: year out of supported range: " + String(year))
        if month < 1 or month > 12:
            raise Error("tempo: month out of range [1, 12]: " + String(month))
        var max_day = days_in_month(Int64(year), month)
        if day < 1 or day > max_day:
            if month == 2 and day == 29:
                raise Error(
                    "tempo: invalid date "
                    + String(year)
                    + "-02-29 ("
                    + String(year)
                    + " is not a leap year)"
                )
            raise Error(
                "tempo: day "
                + String(day)
                + " out of range [1, "
                + String(max_day)
                + "] for "
                + String(year)
                + "-"
                + String(month)
            )
        return Date._unchecked(year, month, day)

    @staticmethod
    def today_utc() -> Date:
        """Return today's calendar date in UTC."""
        var tv = realtime_now()
        var s = tv[0]
        var days = s // _SECS_PER_DAY
        if s - days * _SECS_PER_DAY < 0:
            days -= 1
        return Date.from_days_since_epoch(days)

    @staticmethod
    @always_inline
    def from_days_since_epoch(days: Int64) -> Date:
        """Construct a `Date` from signed days since `1970-01-01`."""
        var ymd = days_to_ymd(days)
        return Date._unchecked(Int(ymd[0]), ymd[1], ymd[2])

    @staticmethod
    def from_ordinal(year: Int, ordinal: Int) raises -> Date:
        """Construct a `Date` from `(year, day_of_year)` where `ordinal` is `1..366`.
        """
        var max_doy = days_in_year(Int64(year))
        if ordinal < 1 or ordinal > max_doy:
            raise Error(
                "tempo: ordinal day "
                + String(ordinal)
                + " out of range [1, "
                + String(max_doy)
                + "] for year "
                + String(year)
            )
        var jan1 = ymd_to_days(Int64(year), 1, 1)
        return Date.from_days_since_epoch(jan1 + Int64(ordinal - 1))

    @staticmethod
    def from_iso_week(
        iso_year: Int, iso_week: Int, weekday: Weekday
    ) raises -> Date:
        """Construct a `Date` from an ISO 8601 week date."""
        var days = from_iso_week_date(
            Int64(iso_year), iso_week, weekday.number_from_monday()
        )
        return Date.from_days_since_epoch(days)

    @staticmethod
    def parse_iso8601(s: StringSpan) raises -> Date:
        """Parse an ISO 8601 date string (`"YYYY-MM-DD"`)."""
        var b = s.as_bytes()
        if len(b) != 10 or b[4] != 45 or b[7] != 45:
            raise Error(
                "tempo: expected ISO 8601 date YYYY-MM-DD, got: " + String(s)
            )
        var y = _parse_uint_slice(b, 0, 4)
        var m = _parse_uint_slice(b, 5, 7)
        var d = _parse_uint_slice(b, 8, 10)
        if y < 0 or m < 0 or d < 0:
            raise Error("tempo: invalid digits in ISO 8601 date: " + String(s))
        return Date.new(y, m, d)

    @staticmethod
    def try_parse_iso8601(s: StringSpan) -> Optional[Date]:
        """Parse an ISO 8601 date string, returning `None` on invalid input."""
        try:
            return Date.parse_iso8601(s)
        except:
            return None

    @staticmethod
    def parse_comptime[s: StringLiteral]() -> Date:
        """Parse an ISO 8601 date literal at compile time (0 ns runtime cost).
        """
        comptime result = _comptime_parse_date[s]()
        return result

    # -------------------------------------------------------------------------
    # Accessors
    # -------------------------------------------------------------------------

    @always_inline
    def year(self) -> Int:
        return Int(self._year)

    @always_inline
    def month(self) -> Int:
        return Int(self._month)

    @always_inline
    def day(self) -> Int:
        return Int(self._day)

    @always_inline
    def days_since_epoch(self) -> Int64:
        return ymd_to_days(Int64(self._year), Int(self._month), Int(self._day))

    @always_inline
    def weekday(self) -> Weekday:
        return Weekday._unchecked(weekday_from_days(self.days_since_epoch()))

    @always_inline
    def day_of_year(self) -> Int:
        return day_of_year(Int64(self._year), Int(self._month), Int(self._day))

    @always_inline
    def quarter(self) -> Int:
        return (Int(self._month) - 1) // 3 + 1

    @always_inline
    def is_leap_year(self) -> Bool:
        return is_leap_year(Int64(self._year))

    @always_inline
    def is_weekend(self) -> Bool:
        return self.weekday().is_weekend()

    @always_inline
    def days_in_month(self) -> Int:
        return days_in_month(Int64(self._year), Int(self._month))

    @always_inline
    def days_in_year(self) -> Int:
        return days_in_year(Int64(self._year))

    @always_inline
    def iso_week(self) -> Tuple[Int, Int, Weekday]:
        var res = iso_week_date(
            Int64(self._year), Int(self._month), Int(self._day)
        )
        return (Int(res[0]), res[1], Weekday._unchecked(res[2]))

    # -------------------------------------------------------------------------
    # Modifiers & Arithmetic
    # -------------------------------------------------------------------------

    def with_year(self, year: Int) raises -> Date:
        return Date.new(year, Int(self._month), Int(self._day))

    def with_month(self, month: Int) raises -> Date:
        return Date.new(Int(self._year), month, Int(self._day))

    def with_day(self, day: Int) raises -> Date:
        return Date.new(Int(self._year), Int(self._month), day)

    @always_inline
    def start_of_month(self) -> Date:
        return Date._unchecked(Int(self._year), Int(self._month), 1)

    @always_inline
    def end_of_month(self) -> Date:
        return Date._unchecked(
            Int(self._year), Int(self._month), self.days_in_month()
        )

    @always_inline
    def start_of_year(self) -> Date:
        return Date._unchecked(Int(self._year), 1, 1)

    @always_inline
    def end_of_year(self) -> Date:
        return Date._unchecked(Int(self._year), 12, 31)

    @always_inline
    def add_days(self, days: Int64) -> Date:
        return Date.from_days_since_epoch(self.days_since_epoch() + days)

    def add_months(self, months: Int) -> Date:
        """Shift this date by `months`, clamping the day to the target month's end.
        """
        var total = Int(self._year) * 12 + (Int(self._month) - 1) + months
        var new_year = total // 12
        var rem = total - new_year * 12
        if rem < 0:
            new_year -= 1
            rem += 12
        var new_month = rem + 1
        var max_d = days_in_month(Int64(new_year), new_month)
        var new_day = Int(self._day) if Int(self._day) <= max_d else max_d
        return Date._unchecked(new_year, new_month, new_day)

    def add_years(self, years: Int) -> Date:
        """Shift this date by `years`, clamping Feb 29 to Feb 28 on non-leap years.
        """
        var new_year = Int(self._year) + years
        var max_d = days_in_month(Int64(new_year), Int(self._month))
        var new_day = Int(self._day) if Int(self._day) <= max_d else max_d
        return Date._unchecked(new_year, Int(self._month), new_day)

    @always_inline
    def next_weekday(self, target: Weekday) -> Date:
        var delta = self.weekday().days_until(target)
        return self.add_days(Int64(7 if delta == 0 else delta))

    @always_inline
    def prev_weekday(self, target: Weekday) -> Date:
        var delta = self.weekday().days_since(target)
        return self.add_days(-Int64(7 if delta == 0 else delta))

    @always_inline
    def days_until(self, other: Date) -> Int64:
        return other.days_since_epoch() - self.days_since_epoch()

    # -------------------------------------------------------------------------
    # Comparison, Hashing, Formatting
    # -------------------------------------------------------------------------

    @always_inline
    def __eq__(self, other: Date) -> Bool:
        return (
            self._year == other._year
            and self._month == other._month
            and self._day == other._day
        )

    @always_inline
    def __ne__(self, other: Date) -> Bool:
        return not (self == other)

    @always_inline
    def __lt__(self, other: Date) -> Bool:
        if self._year != other._year:
            return self._year < other._year
        if self._month != other._month:
            return self._month < other._month
        return self._day < other._day

    @always_inline
    def __le__(self, other: Date) -> Bool:
        return self < other or self == other

    @always_inline
    def __gt__(self, other: Date) -> Bool:
        return other < self

    @always_inline
    def __ge__(self, other: Date) -> Bool:
        return other <= self

    @always_inline
    def __hash__[H: Hasher](self, mut hasher: H):
        var packed = (
            (Int64(self._year) << 16)
            | (Int64(self._month) << 8)
            | Int64(self._day)
        )
        hasher._update_with_simd(SIMD[DType.int64, 1](packed))

    def format_into[
        origin: MutOrigin
    ](self, mut buf: Span[UInt8, origin]) -> Int:
        """Write `YYYY-MM-DD` into caller buffer `buf` (`len(buf) >= 16`)."""
        var ptr = buf.unsafe_ptr()
        var pos = 0
        var y = Int(self._year)
        if y < 0:
            ptr[unsafe_offset=0] = 45  # '-'
            pos = 1
            y = -y
        if y <= 9999:
            write_4digits(ptr, pos, y)
            pos += 4
        else:
            var ys = String(y)
            var yb = ys.as_bytes()
            for i in range(len(yb)):
                ptr[unsafe_offset=pos] = yb[i]
                pos += 1
        ptr[unsafe_offset=pos] = 45  # '-'
        write_2digits(ptr, pos + 1, Int(self._month))
        ptr[unsafe_offset=pos + 3] = 45  # '-'
        write_2digits(ptr, pos + 4, Int(self._day))
        return pos + 6

    def format_iso8601(self) -> String:
        """Format as `"YYYY-MM-DD"`."""
        if self._year >= 0 and self._year <= 9999:
            var s = String(unsafe_uninit_length=10)
            var ptr = s.unsafe_ptr_mut()
            write_4digits(ptr, 0, Int(self._year))
            ptr[unsafe_offset=4] = 45
            write_2digits(ptr, 5, Int(self._month))
            ptr[unsafe_offset=7] = 45
            write_2digits(ptr, 8, Int(self._day))
            return s^
        var buf = Array[UInt8, 16](uninitialized=True)
        var span = Span(buf)
        var n = self.format_into(span)
        return string_from_bytes(buf.unsafe_ptr(), n)

    def write_to[W: Writer](self, mut writer: W):
        var buf = Array[UInt8, 16](uninitialized=True)
        var span = Span(buf)
        var n = self.format_into(span)
        writer.write(
            StringSpan(
                unsafe_from_utf8=Span(unsafe_ptr=buf.unsafe_ptr(), length=n)
            )
        )

    def __str__(self) -> String:
        return self.format_iso8601()


# =============================================================================
# Time
# =============================================================================


struct Time(
    Comparable,
    Copyable,
    Defaultable,
    Equatable,
    Hashable,
    ImplicitlyCopyable,
    Movable,
    Writable,
):
    """A wall-clock time of day (`hour`, `minute`, `second`, `nanosecond`) in 8 bytes.
    """

    var _hour: UInt8
    var _minute: UInt8
    var _second: UInt8
    var _nsecs: Int32

    @always_inline
    def __init__(out self):
        """Construct midnight (`00:00:00`)."""
        self._hour = 0
        self._minute = 0
        self._second = 0
        self._nsecs = 0

    @staticmethod
    @always_inline
    def _unchecked(
        hour: Int, minute: Int, second: Int, nanosecond: Int = 0
    ) -> Time:
        var t = Time()
        t._hour = UInt8(hour)
        t._minute = UInt8(minute)
        t._second = UInt8(second)
        t._nsecs = Int32(nanosecond)
        return t

    @staticmethod
    @always_inline
    def midnight() -> Time:
        """Return midnight (`00:00:00`)."""
        return Time()

    @staticmethod
    def new(
        hour: Int, minute: Int, second: Int = 0, nanosecond: Int = 0
    ) raises -> Time:
        """Construct a validated `Time` of day."""
        if hour < 0 or hour > 23:
            raise Error("tempo: hour out of range [0, 23]: " + String(hour))
        if minute < 0 or minute > 59:
            raise Error("tempo: minute out of range [0, 59]: " + String(minute))
        if second < 0 or second > 59:
            raise Error("tempo: second out of range [0, 59]: " + String(second))
        if nanosecond < 0 or nanosecond > 999_999_999:
            raise Error(
                "tempo: nanosecond out of range [0, 999999999]: "
                + String(nanosecond)
            )
        return Time._unchecked(hour, minute, second, nanosecond)

    @staticmethod
    def from_secs_since_midnight(secs: Int, nanosecond: Int = 0) raises -> Time:
        """Construct a `Time` from seconds since midnight `[0, 86399]`."""
        if secs < 0 or secs >= 86400:
            raise Error(
                "tempo: seconds since midnight out of range [0, 86399]: "
                + String(secs)
            )
        if nanosecond < 0 or nanosecond > 999_999_999:
            raise Error(
                "tempo: nanosecond out of range [0, 999999999]: "
                + String(nanosecond)
            )
        var h = secs // 3600
        var rem = secs - h * 3600
        var m = rem // 60
        var s = rem - m * 60
        return Time._unchecked(h, m, s, nanosecond)

    @staticmethod
    def from_nanos_since_midnight(nanos: Int64) raises -> Time:
        """Construct a `Time` from nanoseconds since midnight."""
        if nanos < 0 or nanos >= _SECS_PER_DAY * _NANOS_PER_SEC:
            raise Error(
                "tempo: nanoseconds since midnight out of range: "
                + String(nanos)
            )
        var secs = Int(nanos // _NANOS_PER_SEC)
        var ns = Int(nanos - Int64(secs) * _NANOS_PER_SEC)
        return Time.from_secs_since_midnight(secs, ns)

    @staticmethod
    def parse_iso8601(s: StringSpan) raises -> Time:
        """Parse an ISO 8601 time string (`"HH:MM:SS"` or `"HH:MM:SS.fffffffff"`).
        """
        var b = s.as_bytes()
        var n = len(b)
        if n < 8 or b[2] != 58 or b[5] != 58:
            raise Error(
                "tempo: expected ISO 8601 time HH:MM:SS[.fff], got: "
                + String(s)
            )
        var h = _parse_uint_slice(b, 0, 2)
        var m = _parse_uint_slice(b, 3, 5)
        var sec = _parse_uint_slice(b, 6, 8)
        if h < 0 or m < 0 or sec < 0:
            raise Error("tempo: invalid digits in ISO 8601 time: " + String(s))

        var ns = 0
        if n > 8:
            if b[8] != 46 or n == 9:  # '.'
                raise Error(
                    "tempo: invalid fractional seconds in time: " + String(s)
                )
            var digits = n - 9
            var scale = 100_000_000
            for i in range(digits):
                var d = Int(b[9 + i]) - 48
                if d < 0 or d > 9:
                    raise Error(
                        "tempo: non-digit in fractional seconds: " + String(s)
                    )
                if i < 9:
                    ns += d * scale
                    scale //= 10
        return Time.new(h, m, sec, ns)

    @staticmethod
    def try_parse_iso8601(s: StringSpan) -> Optional[Time]:
        """Parse an ISO 8601 time string, returning `None` on invalid input."""
        try:
            return Time.parse_iso8601(s)
        except:
            return None

    @staticmethod
    def parse_comptime[s: StringLiteral]() -> Time:
        """Parse an ISO 8601 time literal at compile time (0 ns runtime cost).
        """
        comptime result = _comptime_parse_time[s]()
        return result

    # -------------------------------------------------------------------------
    # Accessors & Modifiers
    # -------------------------------------------------------------------------

    @always_inline
    def hour(self) -> Int:
        return Int(self._hour)

    @always_inline
    def minute(self) -> Int:
        return Int(self._minute)

    @always_inline
    def second(self) -> Int:
        return Int(self._second)

    @always_inline
    def nanosecond(self) -> Int:
        return Int(self._nsecs)

    @always_inline
    def microsecond(self) -> Int:
        return Int(self._nsecs) // 1_000

    @always_inline
    def millisecond(self) -> Int:
        return Int(self._nsecs) // 1_000_000

    @always_inline
    def secs_since_midnight(self) -> Int:
        return (
            Int(self._hour) * 3600 + Int(self._minute) * 60 + Int(self._second)
        )

    @always_inline
    def nanos_since_midnight(self) -> Int64:
        return Int64(self.secs_since_midnight()) * _NANOS_PER_SEC + Int64(
            self._nsecs
        )

    def with_hour(self, hour: Int) raises -> Time:
        return Time.new(
            hour, Int(self._minute), Int(self._second), Int(self._nsecs)
        )

    def with_minute(self, minute: Int) raises -> Time:
        return Time.new(
            Int(self._hour), minute, Int(self._second), Int(self._nsecs)
        )

    def with_second(self, second: Int) raises -> Time:
        return Time.new(
            Int(self._hour), Int(self._minute), second, Int(self._nsecs)
        )

    def with_nanosecond(self, nanosecond: Int) raises -> Time:
        return Time.new(
            Int(self._hour), Int(self._minute), Int(self._second), nanosecond
        )

    # -------------------------------------------------------------------------
    # Comparison, Hashing, Formatting
    # -------------------------------------------------------------------------

    @always_inline
    def __eq__(self, other: Time) -> Bool:
        return (
            self._hour == other._hour
            and self._minute == other._minute
            and self._second == other._second
            and self._nsecs == other._nsecs
        )

    @always_inline
    def __ne__(self, other: Time) -> Bool:
        return not (self == other)

    @always_inline
    def __lt__(self, other: Time) -> Bool:
        return self.nanos_since_midnight() < other.nanos_since_midnight()

    @always_inline
    def __le__(self, other: Time) -> Bool:
        return self.nanos_since_midnight() <= other.nanos_since_midnight()

    @always_inline
    def __gt__(self, other: Time) -> Bool:
        return self.nanos_since_midnight() > other.nanos_since_midnight()

    @always_inline
    def __ge__(self, other: Time) -> Bool:
        return self.nanos_since_midnight() >= other.nanos_since_midnight()

    @always_inline
    def __hash__[H: Hasher](self, mut hasher: H):
        hasher._update_with_simd(
            SIMD[DType.int64, 1](self.nanos_since_midnight())
        )

    def format_into[
        origin: MutOrigin
    ](self, mut buf: Span[UInt8, origin]) -> Int:
        """Write `HH:MM:SS[.fff[fff[fff]]]` into caller buffer (`len(buf) >= 18`).
        """
        var ptr = buf.unsafe_ptr()
        write_2digits(ptr, 0, Int(self._hour))
        ptr[unsafe_offset=2] = 58  # ':'
        write_2digits(ptr, 3, Int(self._minute))
        ptr[unsafe_offset=5] = 58  # ':'
        write_2digits(ptr, 6, Int(self._second))
        return _write_subsec_iso(ptr, 8, self._nsecs)

    def format_iso8601(self) -> String:
        """Format as `"HH:MM:SS"` or `"HH:MM:SS.fff[fff[fff]]"`."""
        if self._nsecs == 0:
            var s = String(unsafe_uninit_length=8)
            var ptr = s.unsafe_ptr_mut()
            write_2digits(ptr, 0, Int(self._hour))
            ptr[unsafe_offset=2] = 58
            write_2digits(ptr, 3, Int(self._minute))
            ptr[unsafe_offset=5] = 58
            write_2digits(ptr, 6, Int(self._second))
            return s^
        var buf = Array[UInt8, 20](uninitialized=True)
        var span = Span(buf)
        var n = self.format_into(span)
        return string_from_bytes(buf.unsafe_ptr(), n)

    def write_to[W: Writer](self, mut writer: W):
        var buf = Array[UInt8, 20](uninitialized=True)
        var span = Span(buf)
        var n = self.format_into(span)
        writer.write(
            StringSpan(
                unsafe_from_utf8=Span(unsafe_ptr=buf.unsafe_ptr(), length=n)
            )
        )

    def __str__(self) -> String:
        return self.format_iso8601()


# =============================================================================
# DateTime (naive civil date + time)
# =============================================================================


struct DateTime(
    Comparable,
    Copyable,
    Defaultable,
    Equatable,
    Hashable,
    ImplicitlyCopyable,
    Movable,
    Writable,
):
    """A timezone-naive civil `Date` paired with a `Time` of day."""

    var date: Date
    """Calendar date component."""

    var time: Time
    """Wall-clock time component."""

    @always_inline
    def __init__(out self):
        """Construct `1970-01-01T00:00:00`."""
        self.date = Date()
        self.time = Time()

    @always_inline
    def __init__(out self, date: Date, time: Time):
        """Construct a civil `DateTime` from a `Date` and `Time`."""
        self.date = date
        self.time = time

    @staticmethod
    def new(
        year: Int,
        month: Int,
        day: Int,
        hour: Int = 0,
        minute: Int = 0,
        second: Int = 0,
        nanosecond: Int = 0,
    ) raises -> DateTime:
        """Construct a validated civil `DateTime` from individual fields."""
        return DateTime(
            Date.new(year, month, day),
            Time.new(hour, minute, second, nanosecond),
        )

    @staticmethod
    @always_inline
    def from_epoch_secs_nsecs(secs: Int64, nsecs: Int32 = 0) -> DateTime:
        """Decompose signed seconds + nanoseconds since `1970-01-01T00:00:00`.
        """
        var days = secs // _SECS_PER_DAY
        var rem = secs - days * _SECS_PER_DAY
        if rem < 0:
            days -= 1
            rem += _SECS_PER_DAY
        var h = Int(rem // 3600)
        var r2 = Int(rem) - h * 3600
        var m = r2 // 60
        var s = r2 - m * 60
        return DateTime(
            Date.from_days_since_epoch(days),
            Time._unchecked(h, m, s, Int(nsecs)),
        )

    @always_inline
    def to_epoch_secs_nsecs(self) -> Tuple[Int64, Int32]:
        """Convert this civil `DateTime` to signed seconds + nanoseconds since `1970-01-01T00:00:00`.
        """
        var secs = self.date.days_since_epoch() * _SECS_PER_DAY + Int64(
            self.time.secs_since_midnight()
        )
        return (secs, self.time._nsecs)

    @staticmethod
    def parse_iso8601(s: StringSpan) raises -> DateTime:
        """Parse a naive ISO 8601 date-time (`"YYYY-MM-DDTHH:MM:SS[.fffffffff]"`).
        """
        var b = s.as_bytes()
        var n = len(b)
        if n < 19:
            raise Error("tempo: ISO 8601 DateTime too short: " + String(s))
        var sep = b[10]
        if sep != 84 and sep != 116 and sep != 32:  # 'T' / 't' / ' '
            raise Error(
                "tempo: expected 'T' or space separator in DateTime: "
                + String(s)
            )
        var date_span = StringSpan(
            unsafe_from_utf8=Span(unsafe_ptr=b.unsafe_ptr(), length=10)
        )
        var time_span = StringSpan(
            unsafe_from_utf8=Span(
                unsafe_ptr=b.unsafe_ptr().unsafe_offset(11), length=n - 11
            )
        )
        return DateTime(
            Date.parse_iso8601(date_span), Time.parse_iso8601(time_span)
        )

    @staticmethod
    def try_parse_iso8601(s: StringSpan) -> Optional[DateTime]:
        """Parse a naive ISO 8601 date-time, returning `None` on invalid input.
        """
        try:
            return DateTime.parse_iso8601(s)
        except:
            return None

    @staticmethod
    def parse_comptime[s: StringLiteral]() -> DateTime:
        """Parse a naive ISO 8601 date-time at compile time with zero runtime cost.
        """
        comptime result = _comptime_parse_datetime[s]()
        return result

    # -------------------------------------------------------------------------
    # Accessors & Civil Arithmetic
    # -------------------------------------------------------------------------

    @always_inline
    def year(self) -> Int:
        return self.date.year()

    @always_inline
    def month(self) -> Int:
        return self.date.month()

    @always_inline
    def day(self) -> Int:
        return self.date.day()

    @always_inline
    def hour(self) -> Int:
        return self.time.hour()

    @always_inline
    def minute(self) -> Int:
        return self.time.minute()

    @always_inline
    def second(self) -> Int:
        return self.time.second()

    @always_inline
    def nanosecond(self) -> Int:
        return self.time.nanosecond()

    @always_inline
    def weekday(self) -> Weekday:
        return self.date.weekday()

    @always_inline
    def add_days(self, days: Int64) -> DateTime:
        return DateTime(self.date.add_days(days), self.time)

    def add_months(self, months: Int) -> DateTime:
        return DateTime(self.date.add_months(months), self.time)

    def add_years(self, years: Int) -> DateTime:
        return DateTime(self.date.add_years(years), self.time)

    @always_inline
    def add_duration(self, d: Duration) -> DateTime:
        """Add a `Duration` in naive proleptic time (ignoring DST)."""
        var sn = self.to_epoch_secs_nsecs()
        var ns = sn[1] + d.raw_nsecs()
        var carry = Int32(ns >= 1_000_000_000)
        return DateTime.from_epoch_secs_nsecs(
            sn[0] + d.raw_secs() + Int64(carry), ns - carry * 1_000_000_000
        )

    @always_inline
    def __add__(self, d: Duration) -> DateTime:
        """Add a `Duration` in naive civil time."""
        return self.add_duration(d)

    @always_inline
    def __sub__(self, d: Duration) -> DateTime:
        """Subtract a `Duration` in naive civil time."""
        return self.add_duration(-d)

    @always_inline
    def __sub__(self, earlier: DateTime) -> Duration:
        """Return signed naive `Duration` from `earlier` to `self`."""
        var a = self.to_epoch_secs_nsecs()
        var b = earlier.to_epoch_secs_nsecs()
        return Duration(a[0] - b[0], a[1] - b[1])

    # -------------------------------------------------------------------------
    # Comparison, Hashing, Formatting
    # -------------------------------------------------------------------------

    @always_inline
    def __eq__(self, other: DateTime) -> Bool:
        return self.date == other.date and self.time == other.time

    @always_inline
    def __ne__(self, other: DateTime) -> Bool:
        return not (self == other)

    @always_inline
    def __lt__(self, other: DateTime) -> Bool:
        if self.date != other.date:
            return self.date < other.date
        return self.time < other.time

    @always_inline
    def __le__(self, other: DateTime) -> Bool:
        return self < other or self == other

    @always_inline
    def __gt__(self, other: DateTime) -> Bool:
        return other < self

    @always_inline
    def __ge__(self, other: DateTime) -> Bool:
        return other <= self

    @always_inline
    def __hash__[H: Hasher](self, mut hasher: H):
        self.date.__hash__(hasher)
        self.time.__hash__(hasher)

    def format_into[
        origin: MutOrigin
    ](self, mut buf: Span[UInt8, origin]) -> Int:
        """Write `YYYY-MM-DDTHH:MM:SS[.fff[fff[fff]]]` into caller buffer (`len >= 32`).
        """
        var n_date = self.date.format_into(buf)
        buf.unsafe_ptr()[unsafe_offset=n_date] = 84  # 'T'
        var time_span = Span(
            unsafe_ptr=buf.unsafe_ptr().unsafe_offset(n_date + 1),
            length=len(buf) - n_date - 1,
        )
        var n_time = self.time.format_into(time_span)
        return n_date + 1 + n_time

    def format_iso8601(self) -> String:
        """Format as `"YYYY-MM-DDTHH:MM:SS"` (with fractional digits if non-zero).
        """
        var buf = Array[UInt8, 36](uninitialized=True)
        var span = Span(buf)
        var n = self.format_into(span)
        return string_from_bytes(buf.unsafe_ptr(), n)

    def write_to[W: Writer](self, mut writer: W):
        var buf = Array[UInt8, 36](uninitialized=True)
        var span = Span(buf)
        var n = self.format_into(span)
        writer.write(
            StringSpan(
                unsafe_from_utf8=Span(unsafe_ptr=buf.unsafe_ptr(), length=n)
            )
        )

    def __str__(self) -> String:
        return self.format_iso8601()
