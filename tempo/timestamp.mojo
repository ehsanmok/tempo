"""UTC wall-clock timestamp with nanosecond resolution and SIMD codecs.

`Timestamp` stores a normalized `(secs: Int64, nsecs: Int32)` UTC instant since
the Unix epoch (`1970-01-01T00:00:00Z`) where `0 <= nsecs < 1_000_000_000`.
Backed by POSIX `clock_gettime(CLOCK_REALTIME)` with zero external runtime
dependencies, 16-byte SIMD RFC 3339 / ISO 8601 parsing, stack-buffer 2-digit
LUT formatting, and RFC 9110 HTTP-date / RFC 2822 support.

Example:

```mojo
from tempo import Timestamp, Duration

var now = Timestamp.now()
print(now.format_iso8601())

var later = now + Duration.from_hours(2)
print((later - now).hours())   # 2

var parsed = Timestamp.parse_rfc3339("2026-04-06T14:30:00+02:00")
print(parsed)                  # "2026-04-06T12:30:00Z"
```
"""

from std.collections import Array, Optional
from std.hash import Hasher
from tempo._codec import (
    format_http_date_buf,
    format_iso8601_buf,
    parse_http_or_rfc2822,
    parse_rfc3339_checked,
    parse_rfc3339_fast,
    strftime_format,
    strptime_parse,
)
from tempo._platform import realtime_now, realtime_now_coarse, string_from_bytes
from tempo.civil import Date, DateTime, Time
from tempo.duration import Duration
from tempo.offset import Offset

comptime _NANOS_PER_SEC: Int32 = 1_000_000_000
comptime _NANOS_PER_SEC_I64: Int64 = 1_000_000_000
comptime _SECS_PER_DAY: Int64 = 86400
# Year 0000-01-01T00:00:00Z and 9999-12-31T23:59:59Z Unix seconds for 4-digit SSO fast path.
comptime _MIN_4DIGIT_YEAR_SECS: Int64 = -62_167_219_200
comptime _MAX_4DIGIT_YEAR_SECS: Int64 = 253_402_300_799


def _comptime_parse_timestamp[s: StringLiteral]() -> Timestamp:
    var res = parse_rfc3339_fast(
        StringSpan(s).as_bytes(), require_tz=False, allow_compact_offset=True
    )
    debug_assert(res[3], "tempo: invalid compile-time Timestamp literal")
    return Timestamp._from_normalized(res[0], res[1])


struct Timestamp(
    Comparable,
    Copyable,
    Defaultable,
    Equatable,
    Hashable,
    ImplicitlyCopyable,
    Movable,
    Writable,
):
    """A UTC instant with nanosecond resolution stored in 16 bytes.

    Internally stored as `(secs: Int64, nsecs: Int32)` with invariant
    `0 <= nsecs < 1_000_000_000` so exact epoch time is
    `secs + nsecs * 10^-9` seconds (including negative pre-epoch timestamps).
    """

    var _secs: Int64
    var _nsecs: Int32

    @always_inline
    def __init__(out self):
        """Construct the Unix epoch (`1970-01-01T00:00:00Z`)."""
        self._secs = 0
        self._nsecs = 0

    @always_inline
    def __init__(out self, secs: Int64, nsecs: Int32 = 0):
        """Construct a Timestamp from Unix seconds and optional nanoseconds.

        Normalizes `nsecs` into `[0, 999_999_999]`.
        """
        if nsecs >= 0 and nsecs < _NANOS_PER_SEC:
            self._secs = secs
            self._nsecs = nsecs
        else:
            var ns64 = Int64(nsecs)
            var q = ns64 // _NANOS_PER_SEC_I64
            var r = ns64 - q * _NANOS_PER_SEC_I64
            if r < 0:
                q -= 1
                r += _NANOS_PER_SEC_I64
            self._secs = secs + q
            self._nsecs = Int32(r)

    @staticmethod
    @always_inline
    def _from_normalized(secs: Int64, nsecs: Int32) -> Timestamp:
        var t = Timestamp()
        t._secs = secs
        t._nsecs = nsecs
        return t

    # -------------------------------------------------------------------------
    # Factory methods
    # -------------------------------------------------------------------------

    @staticmethod
    @always_inline
    def unix_epoch() -> Timestamp:
        """Return `1970-01-01T00:00:00Z`."""
        return Timestamp()

    @staticmethod
    @always_inline
    def now() -> Timestamp:
        """Return current UTC wall-clock time via `clock_gettime(CLOCK_REALTIME)`.
        """
        var tv = realtime_now()
        return Timestamp._from_normalized(tv[0], tv[1])

    @staticmethod
    @always_inline
    def now_coarse() -> Timestamp:
        """Return a fast coarse UTC wall-clock time (~5 ns on Linux).

        Uses `CLOCK_REALTIME_COARSE` on Linux and falls back to `CLOCK_REALTIME`
        on macOS and BSD.
        """
        var tv = realtime_now_coarse()
        return Timestamp._from_normalized(tv[0], tv[1])

    @staticmethod
    @always_inline
    def from_parts(secs: Int64, nsecs: Int32) raises -> Timestamp:
        """Construct a Timestamp from exact `(secs, nsecs)` requiring `0 <= nsecs < 10^9`.
        """
        if nsecs < 0 or nsecs >= _NANOS_PER_SEC:
            raise Error(
                "tempo: timestamp nanoseconds out of range [0, 999999999]: "
                + String(nsecs)
            )
        return Timestamp._from_normalized(secs, nsecs)

    @staticmethod
    @always_inline
    def from_unix_secs(s: Int64) -> Timestamp:
        """Construct a Timestamp from whole Unix seconds."""
        return Timestamp._from_normalized(s, 0)

    @staticmethod
    @always_inline
    def from_unix_ms(ms: Int64) -> Timestamp:
        """Construct a Timestamp from signed Unix milliseconds (floor-normalized).
        """
        var q = ms // 1_000
        var r = ms - q * 1_000
        if r < 0:
            q -= 1
            r += 1_000
        return Timestamp._from_normalized(q, Int32(r * 1_000_000))

    @staticmethod
    @always_inline
    def from_unix_us(us: Int64) -> Timestamp:
        """Construct a Timestamp from signed Unix microseconds (floor-normalized).
        """
        var q = us // 1_000_000
        var r = us - q * 1_000_000
        if r < 0:
            q -= 1
            r += 1_000_000
        return Timestamp._from_normalized(q, Int32(r * 1_000))

    @staticmethod
    @always_inline
    def from_unix_ns(ns: Int64) -> Timestamp:
        """Construct a Timestamp from signed Unix nanoseconds (floor-normalized).
        """
        var q = ns // _NANOS_PER_SEC_I64
        var r = ns - q * _NANOS_PER_SEC_I64
        if r < 0:
            q -= 1
            r += _NANOS_PER_SEC_I64
        return Timestamp._from_normalized(q, Int32(r))

    @staticmethod
    def from_utc(
        year: Int,
        month: Int,
        day: Int,
        hour: Int = 0,
        minute: Int = 0,
        second: Int = 0,
        nanosecond: Int = 0,
    ) raises -> Timestamp:
        """Construct a UTC Timestamp from validated calendar fields."""
        var dt = DateTime.new(
            year, month, day, hour, minute, second, nanosecond
        )
        var sn = dt.to_epoch_secs_nsecs()
        return Timestamp._from_normalized(sn[0], sn[1])

    @staticmethod
    @always_inline
    def from_date_time(
        dt: DateTime, offset: Offset = Offset.utc()
    ) -> Timestamp:
        """Construct a UTC Timestamp from a civil `DateTime` and fixed `Offset`.
        """
        var sn = dt.to_epoch_secs_nsecs()
        return Timestamp._from_normalized(
            sn[0] - Int64(offset.total_secs()), sn[1]
        )

    # -------------------------------------------------------------------------
    # Parsing (SIMD RFC 3339 / ISO 8601, HTTP-date, RFC 2822, strptime)
    # -------------------------------------------------------------------------

    @staticmethod
    @always_inline
    def parse_iso8601(s: StringSpan) raises -> Timestamp:
        """Parse an ISO 8601 / RFC 3339 timestamp string (UTC assumed if no suffix).

        Uses 16-byte SIMD validation with strict Gregorian calendar bounds.
        Accepts `"YYYY-MM-DDTHH:MM:SSZ"`, fractional 1-9 digits, `±HH:MM` /
        `±HHMM` offsets, space or `T`/`t` separator, and optional missing suffix.
        """
        var res = parse_rfc3339_checked(
            s, require_tz=False, allow_compact_offset=True
        )
        return Timestamp._from_normalized(res[0], res[1])

    @staticmethod
    @always_inline
    def try_parse_iso8601(s: StringSpan) -> Optional[Timestamp]:
        """Parse an ISO 8601 timestamp without raising, returning `None` on error.
        """
        var res = parse_rfc3339_fast(
            s.as_bytes(), require_tz=False, allow_compact_offset=True
        )
        if not res[3]:
            return None
        return Timestamp._from_normalized(res[0], res[1])

    @staticmethod
    @always_inline
    def parse_rfc3339(s: StringSpan) raises -> Timestamp:
        """Parse a strict RFC 3339 timestamp (requires `Z`/`z` or `±HH:MM` suffix).
        """
        var res = parse_rfc3339_checked(s, require_tz=True)
        return Timestamp._from_normalized(res[0], res[1])

    @staticmethod
    @always_inline
    def try_parse_rfc3339(s: StringSpan) -> Optional[Timestamp]:
        """Parse a strict RFC 3339 timestamp without raising."""
        var res = parse_rfc3339_fast(s.as_bytes(), require_tz=True)
        if not res[3]:
            return None
        return Timestamp._from_normalized(res[0], res[1])

    @staticmethod
    def parse_comptime[s: StringLiteral]() -> Timestamp:
        """Parse an ISO 8601 / RFC 3339 literal at compile time (0 ns runtime cost).
        """
        comptime result = _comptime_parse_timestamp[s]()
        return result

    @staticmethod
    @always_inline
    def parse_http_date(s: StringSpan) raises -> Timestamp:
        """Parse an RFC 9110 §5.6.7 HTTP-date (IMF-fixdate, RFC 850, or asctime).
        """
        var res = parse_http_or_rfc2822(s, strict_http=True)
        return Timestamp._from_normalized(res[0], 0)

    @staticmethod
    def try_parse_http_date(s: StringSpan) -> Optional[Timestamp]:
        """Parse an RFC 9110 HTTP-date without raising."""
        try:
            return Timestamp.parse_http_date(s)
        except:
            return None

    @staticmethod
    def parse_rfc2822(s: StringSpan) raises -> Timestamp:
        """Parse an RFC 2822 email/header timestamp string into UTC `Timestamp`.
        """
        var res = parse_http_or_rfc2822(s)
        return Timestamp._from_normalized(res[0], 0)

    @staticmethod
    def parse(s: StringSpan, fmt: StringSpan) raises -> Timestamp:
        """Parse a timestamp using a `strptime`-style format string.

        If `fmt` includes `%z` or `%:z`, the parsed offset is applied to obtain
        UTC; otherwise the parsed date-time is interpreted as UTC.
        """
        var res = strptime_parse(s, fmt)
        var off = res[1].value() if res[1] else Offset.utc()
        return Timestamp.from_date_time(res[0], off)

    # -------------------------------------------------------------------------
    # Accessors & Civil Projections
    # -------------------------------------------------------------------------

    @always_inline
    def unix_secs(self) -> Int64:
        return self._secs

    @always_inline
    def unix_ms(self) -> Int64:
        return self._secs * 1_000 + Int64(self._nsecs) // 1_000_000

    @always_inline
    def unix_us(self) -> Int64:
        return self._secs * 1_000_000 + Int64(self._nsecs) // 1_000

    @always_inline
    def unix_ns(self) -> Int64:
        return self._secs * _NANOS_PER_SEC_I64 + Int64(self._nsecs)

    @always_inline
    def nsecs(self) -> Int32:
        return self._nsecs

    @always_inline
    def usecs(self) -> Int32:
        return self._nsecs // 1_000

    @always_inline
    def millis(self) -> Int32:
        return self._nsecs // 1_000_000

    @always_inline
    def to_datetime(self, offset: Offset = Offset.utc()) -> DateTime:
        return DateTime.from_epoch_secs_nsecs(
            self._secs + Int64(offset.total_secs()), self._nsecs
        )

    @always_inline
    def date(self, offset: Offset = Offset.utc()) -> Date:
        var local = self._secs + Int64(offset.total_secs())
        var days = local // _SECS_PER_DAY
        if local - days * _SECS_PER_DAY < 0:
            days -= 1
        return Date.from_days_since_epoch(days)

    @always_inline
    def time(self, offset: Offset = Offset.utc()) -> Time:
        var local = self._secs + Int64(offset.total_secs())
        var rem = local % _SECS_PER_DAY
        if rem < 0:
            rem += _SECS_PER_DAY
        var t = Int(rem)
        var h = t // 3600
        var r = t - h * 3600
        var m = r // 60
        var s = r - m * 60
        return Time._unchecked(h, m, s, Int(self._nsecs))

    @always_inline
    def is_past(self) -> Bool:
        return self < Timestamp.now()

    @always_inline
    def is_future(self) -> Bool:
        return self > Timestamp.now()

    # -------------------------------------------------------------------------
    # Arithmetic & Truncation
    # -------------------------------------------------------------------------

    @always_inline
    def add(self, d: Duration) -> Timestamp:
        return self + d

    @always_inline
    def sub(self, d: Duration) -> Timestamp:
        return self - d

    @always_inline
    def since(self, earlier: Timestamp) -> Duration:
        return self - earlier

    @always_inline
    def until(self, later: Timestamp) -> Duration:
        return later - self

    @always_inline
    def __add__(self, d: Duration) -> Timestamp:
        var ns = self._nsecs + d.raw_nsecs()
        var carry = Int32(ns >= _NANOS_PER_SEC)
        return Timestamp._from_normalized(
            self._secs + d.raw_secs() + Int64(carry),
            ns - carry * _NANOS_PER_SEC,
        )

    @always_inline
    def __sub__(self, d: Duration) -> Timestamp:
        var ns = self._nsecs - d.raw_nsecs()
        var borrow = Int32(ns < 0)
        return Timestamp._from_normalized(
            self._secs - d.raw_secs() - Int64(borrow),
            ns + borrow * _NANOS_PER_SEC,
        )

    @always_inline
    def __sub__(self, earlier: Timestamp) -> Duration:
        var ns = self._nsecs - earlier._nsecs
        var borrow = Int32(ns < 0)
        return Duration._from_normalized(
            self._secs - earlier._secs - Int64(borrow),
            ns + borrow * _NANOS_PER_SEC,
        )

    @always_inline
    def truncate_to_millis(self) -> Timestamp:
        return Timestamp._from_normalized(
            self._secs, (self._nsecs // 1_000_000) * 1_000_000
        )

    @always_inline
    def truncate_to_secs(self) -> Timestamp:
        return Timestamp._from_normalized(self._secs, 0)

    @always_inline
    def truncate_to_minutes(self) -> Timestamp:
        var r = self._secs % 60
        if r < 0:
            r += 60
        return Timestamp._from_normalized(self._secs - r, 0)

    @always_inline
    def truncate_to_hours(self) -> Timestamp:
        var r = self._secs % 3600
        if r < 0:
            r += 3600
        return Timestamp._from_normalized(self._secs - r, 0)

    @always_inline
    def truncate_to_days(self) -> Timestamp:
        var r = self._secs % _SECS_PER_DAY
        if r < 0:
            r += _SECS_PER_DAY
        return Timestamp._from_normalized(self._secs - r, 0)

    # -------------------------------------------------------------------------
    # Zero-Allocation & String Formatting
    # -------------------------------------------------------------------------

    @always_inline
    def to_iso8601_bytes(
        self, offset: Offset = Offset.utc(), precision: Int = -1
    ) -> Tuple[Array[UInt8, 40], Int]:
        """Format as ISO 8601 / RFC 3339 into a stack `Array[UInt8, 40]` with zero heap allocations.

        Returns `(buffer, byte_length)`.
        """
        var buf = Array[UInt8, 40](uninitialized=True)
        var n = format_iso8601_buf(
            self._secs,
            self._nsecs,
            offset.total_secs(),
            z_for_utc=offset.is_utc(),
            precision=precision,
            ptr=buf.unsafe_ptr(),
        )
        return (buf^, n)

    @always_inline
    def format_iso8601_into[
        origin: MutOrigin
    ](
        self,
        mut buf: Span[UInt8, origin],
        offset: Offset = Offset.utc(),
        precision: Int = -1,
    ) -> Int:
        """Write ISO 8601 / RFC 3339 directly into caller buffer `buf` (`len >= 40`).
        """
        return format_iso8601_buf(
            self._secs,
            self._nsecs,
            offset.total_secs(),
            z_for_utc=offset.is_utc(),
            precision=precision,
            ptr=buf.unsafe_ptr(),
        )

    @always_inline
    def format_iso8601(self, precision: Int = -1) -> String:
        """Format as an ISO 8601 / RFC 3339 UTC string.

        Fast path writes 20-byte whole-second UTC timestamps directly into
        Mojo's inline SSO `String` with zero heap allocations.

        Args:
            precision: `-1` (AutoSi: omit if zero, else 3/6/9 digits), or
                explicit `0`, `3`, `6`, or `9` fractional digits.
        """
        if (
            (precision == 0 or (precision < 0 and self._nsecs == 0))
            and self._secs >= _MIN_4DIGIT_YEAR_SECS
            and self._secs <= _MAX_4DIGIT_YEAR_SECS
        ):
            var s = String(unsafe_uninit_length=20)
            _ = format_iso8601_buf(
                self._secs,
                0,
                0,
                z_for_utc=True,
                precision=0,
                ptr=s.unsafe_ptr_mut(),
            )
            return s^
        var buf = Array[UInt8, 40](uninitialized=True)
        var n = format_iso8601_buf(
            self._secs,
            self._nsecs,
            0,
            z_for_utc=True,
            precision=precision,
            ptr=buf.unsafe_ptr(),
        )
        return string_from_bytes(buf.unsafe_ptr(), n)

    def format_rfc3339(
        self, offset: Offset = Offset.utc(), precision: Int = -1
    ) -> String:
        """Format as RFC 3339 at `offset` (`Z` when UTC, `±HH:MM` otherwise)."""
        if offset.is_utc():
            return self.format_iso8601(precision=precision)
        var buf = Array[UInt8, 40](uninitialized=True)
        var n = format_iso8601_buf(
            self._secs,
            self._nsecs,
            offset.total_secs(),
            z_for_utc=False,
            precision=precision,
            ptr=buf.unsafe_ptr(),
        )
        return string_from_bytes(buf.unsafe_ptr(), n)

    @always_inline
    def to_http_date_bytes(self) -> Array[UInt8, 29]:
        """Format as exact 29-byte RFC 9110 IMF-fixdate with zero heap allocations.
        """
        var buf = Array[UInt8, 29](uninitialized=True)
        _ = format_http_date_buf(self._secs, buf.unsafe_ptr())
        return buf^

    @always_inline
    def format_http_date(self) -> String:
        """Format as RFC 9110 HTTP-date (`"Sun, 06 Nov 1994 08:49:37 GMT"`)."""
        var s = String(unsafe_uninit_length=29)
        _ = format_http_date_buf(self._secs, s.unsafe_ptr_mut())
        return s^

    def format(self, fmt: StringSpan, offset: Offset = Offset.utc()) -> String:
        """Format this timestamp using `strftime`-style directives at `offset`.
        """
        var abbrev = StaticString("UTC") if offset.is_utc() else StaticString(
            ""
        )
        return strftime_format(
            self.to_datetime(offset),
            offset.total_secs(),
            StringSpan(abbrev),
            fmt,
        )

    # -------------------------------------------------------------------------
    # Comparison, Hashing, Writable
    # -------------------------------------------------------------------------

    @always_inline
    def __eq__(self, other: Timestamp) -> Bool:
        return self._secs == other._secs and self._nsecs == other._nsecs

    @always_inline
    def __ne__(self, other: Timestamp) -> Bool:
        return self._secs != other._secs or self._nsecs != other._nsecs

    @always_inline
    def __lt__(self, other: Timestamp) -> Bool:
        if self._secs != other._secs:
            return self._secs < other._secs
        return self._nsecs < other._nsecs

    @always_inline
    def __le__(self, other: Timestamp) -> Bool:
        if self._secs != other._secs:
            return self._secs < other._secs
        return self._nsecs <= other._nsecs

    @always_inline
    def __gt__(self, other: Timestamp) -> Bool:
        if self._secs != other._secs:
            return self._secs > other._secs
        return self._nsecs > other._nsecs

    @always_inline
    def __ge__(self, other: Timestamp) -> Bool:
        if self._secs != other._secs:
            return self._secs > other._secs
        return self._nsecs >= other._nsecs

    @always_inline
    def __hash__[H: Hasher](self, mut hasher: H):
        """Feed `(secs, nsecs)` as a SIMD pair into `hasher` for `Dict`/`Set`.
        """
        hasher._update_with_simd(
            SIMD[DType.int64, 2](self._secs, Int64(self._nsecs))
        )

    def write_to[W: Writer](self, mut writer: W):
        """Write ISO 8601 UTC representation directly with zero heap allocations.
        """
        var buf = Array[UInt8, 40](uninitialized=True)
        var n = format_iso8601_buf(
            self._secs,
            self._nsecs,
            0,
            z_for_utc=True,
            precision=-1,
            ptr=buf.unsafe_ptr(),
        )
        writer.write(
            StringSpan(
                unsafe_from_utf8=Span(unsafe_ptr=buf.unsafe_ptr(), length=n)
            )
        )

    def __str__(self) -> String:
        return self.format_iso8601()
