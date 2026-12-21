"""Fixed UTC offset type (`Offset`) in seconds east of UTC.

`Offset` is a 4-byte `Int32` value representing a fixed offset in
`[-86399, +86399]` (`-23:59:59` to `+23:59:59`). Positive values are east of
UTC (e.g. `+05:30` for Asia/Kolkata), negative values are west of UTC (e.g.
`-05:00` for EST).
"""

from std.collections import Array, Optional
from std.hash import Hasher
from tempo._calendar import write_2digits
from tempo._platform import string_from_bytes

comptime _MAX_OFFSET_SECS: Int32 = 86399


@always_inline
def _parse_2digits(b: Span[UInt8, _], pos: Int) -> Int:
    var d0 = Int(b[pos]) - 48
    var d1 = Int(b[pos + 1]) - 48
    if d0 < 0 or d0 > 9 or d1 < 0 or d1 > 9:
        return -1
    return d0 * 10 + d1


def _comptime_parse_offset[s: StringLiteral]() -> Offset:
    var res = Offset.try_parse(StringSpan(s))
    debug_assert(res.__bool__(), "tempo: invalid compile-time Offset literal")
    return res.value()


struct Offset(
    Comparable,
    Copyable,
    Defaultable,
    Equatable,
    Hashable,
    ImplicitlyCopyable,
    Movable,
    Writable,
):
    """A fixed offset from UTC in signed seconds east of Greenwich (`±23:59:59`).
    """

    var _secs: Int32

    @always_inline
    def __init__(out self):
        """Construct UTC offset (`+00:00`)."""
        self._secs = 0

    @staticmethod
    @always_inline
    def _unchecked(secs: Int32) -> Offset:
        var o = Offset()
        o._secs = secs
        return o

    # -------------------------------------------------------------------------
    # Factory methods
    # -------------------------------------------------------------------------

    @staticmethod
    @always_inline
    def utc() -> Offset:
        """Return the zero UTC offset (`+00:00`)."""
        return Offset()

    @staticmethod
    def from_secs(secs: Int32) raises -> Offset:
        """Construct an Offset from signed seconds east of UTC (`[-86399, +86399]`).
        """
        if secs < -_MAX_OFFSET_SECS or secs > _MAX_OFFSET_SECS:
            raise Error(
                "tempo: UTC offset out of range [-86399, +86399]: "
                + String(secs)
            )
        return Offset._unchecked(secs)

    @staticmethod
    def from_hours(hours: Int) raises -> Offset:
        """Construct an Offset from whole signed hours (`[-23, +23]`)."""
        if hours < -23 or hours > 23:
            raise Error(
                "tempo: UTC offset hours out of range [-23, +23]: "
                + String(hours)
            )
        return Offset._unchecked(Int32(hours * 3600))

    @staticmethod
    def from_hours_minutes(hours: Int, minutes: Int) raises -> Offset:
        """Construct an Offset from signed hours and minutes.

        Both non-zero components must have the same sign (e.g. `(-5, -30)` for
        `-05:30`, `(+5, +30)` for `+05:30`, `(-5, 0)` for `-05:00`) to prevent
        ambiguous sign mistakes.
        """
        if hours < -23 or hours > 23:
            raise Error(
                "tempo: UTC offset hours out of range [-23, +23]: "
                + String(hours)
            )
        if minutes < -59 or minutes > 59:
            raise Error(
                "tempo: UTC offset minutes out of range [-59, +59]: "
                + String(minutes)
            )
        if (hours < 0 and minutes > 0) or (hours > 0 and minutes < 0):
            raise Error(
                "tempo: UTC offset hours and minutes have opposing signs ("
                + String(hours)
                + ", "
                + String(minutes)
                + "); use matching signs e.g. (-5, -30)"
            )
        return Offset._unchecked(Int32(hours * 3600 + minutes * 60))

    @staticmethod
    def parse(s: StringSpan) raises -> Offset:
        """Parse an ISO 8601 / RFC 3339 UTC offset string.

        Accepted forms: `"Z"`, `"z"`, `"+HH:MM"`, `"-HH:MM"`, `"+HHMM"`,
        `"-HHMM"`, `"+HH:MM:SS"`, `"-HH:MM:SS"`.
        """
        var b = s.as_bytes()
        var n = len(b)
        if n == 1 and (b[0] == 90 or b[0] == 122):  # 'Z' / 'z'
            return Offset.utc()
        if n != 5 and n != 6 and n != 9:
            raise Error("tempo: invalid UTC offset format: " + String(s))

        var sign: Int32
        if b[0] == 43:  # '+'
            sign = 1
        elif b[0] == 45:  # '-'
            sign = -1
        else:
            raise Error(
                "tempo: UTC offset must start with '+', '-', or 'Z': "
                + String(s)
            )

        var hh = _parse_2digits(b, 1)
        var mm: Int
        var ss: Int = 0
        if n == 5:  # +HHMM
            mm = _parse_2digits(b, 3)
        elif n == 6:  # +HH:MM
            if b[3] != 58:  # ':'
                raise Error("tempo: expected ':' in UTC offset: " + String(s))
            mm = _parse_2digits(b, 4)
        else:  # +HH:MM:SS
            if b[3] != 58 or b[6] != 58:
                raise Error("tempo: expected ':' in UTC offset: " + String(s))
            mm = _parse_2digits(b, 4)
            ss = _parse_2digits(b, 7)

        if hh < 0 or hh > 23 or mm < 0 or mm > 59 or ss < 0 or ss > 59:
            raise Error(
                "tempo: UTC offset component out of range: " + String(s)
            )
        return Offset._unchecked(sign * Int32(hh * 3600 + mm * 60 + ss))

    @staticmethod
    def try_parse(s: StringSpan) -> Optional[Offset]:
        """Parse a UTC offset string, returning `None` on invalid input."""
        try:
            return Offset.parse(s)
        except:
            return None

    @staticmethod
    def parse_comptime[s: StringLiteral]() -> Offset:
        """Parse a UTC offset literal at compile time with zero runtime cost."""
        comptime result = _comptime_parse_offset[s]()
        return result

    # -------------------------------------------------------------------------
    # Accessors & Operators
    # -------------------------------------------------------------------------

    @always_inline
    def total_secs(self) -> Int32:
        """Return signed total offset in seconds east of UTC."""
        return self._secs

    @always_inline
    def hours(self) -> Int:
        """Return signed hours component (truncated toward zero)."""
        if self._secs < 0:
            return -Int((-self._secs) // 3600)
        return Int(self._secs // 3600)

    @always_inline
    def minutes(self) -> Int:
        """Return signed minutes remainder component in `[-59, +59]`."""
        if self._secs < 0:
            return -Int(((-self._secs) % 3600) // 60)
        return Int((self._secs % 3600) // 60)

    @always_inline
    def secs(self) -> Int:
        """Return signed seconds remainder component in `[-59, +59]`."""
        if self._secs < 0:
            return -Int((-self._secs) % 60)
        return Int(self._secs % 60)

    @always_inline
    def is_utc(self) -> Bool:
        """Return True if offset is exactly zero (`+00:00`)."""
        return self._secs == 0

    @always_inline
    def is_negative(self) -> Bool:
        """Return True if offset is strictly west of UTC."""
        return self._secs < 0

    @always_inline
    def __neg__(self) -> Offset:
        """Return the negated UTC offset."""
        return Offset._unchecked(-self._secs)

    @always_inline
    def __eq__(self, other: Offset) -> Bool:
        return self._secs == other._secs

    @always_inline
    def __ne__(self, other: Offset) -> Bool:
        return self._secs != other._secs

    @always_inline
    def __lt__(self, other: Offset) -> Bool:
        return self._secs < other._secs

    @always_inline
    def __le__(self, other: Offset) -> Bool:
        return self._secs <= other._secs

    @always_inline
    def __gt__(self, other: Offset) -> Bool:
        return self._secs > other._secs

    @always_inline
    def __ge__(self, other: Offset) -> Bool:
        return self._secs >= other._secs

    @always_inline
    def __hash__[H: Hasher](self, mut hasher: H):
        hasher._update_with_simd(SIMD[DType.int32, 1](self._secs))

    # -------------------------------------------------------------------------
    # Formatting
    # -------------------------------------------------------------------------

    def format_into[
        origin: MutOrigin
    ](self, mut buf: Span[UInt8, origin], z_for_utc: Bool = False) -> Int:
        """Write ISO 8601 offset into caller buffer `buf` (`len(buf) >= 9`).

        Returns bytes written (`1` for `"Z"`, `6` for `"±HH:MM"`, or `9` for
        `"±HH:MM:SS"` when sub-minute seconds are non-zero).
        """
        var ptr = buf.unsafe_ptr()
        if z_for_utc and self._secs == 0:
            ptr[unsafe_offset=0] = 90  # 'Z'
            return 1
        var mag = Int(self._secs)
        if mag < 0:
            ptr[unsafe_offset=0] = 45  # '-'
            mag = -mag
        else:
            ptr[unsafe_offset=0] = 43  # '+'
        var hh = mag // 3600
        var rem = mag - hh * 3600
        var mm = rem // 60
        var ss = rem - mm * 60
        write_2digits(ptr, 1, hh)
        ptr[unsafe_offset=3] = 58  # ':'
        write_2digits(ptr, 4, mm)
        if ss != 0:
            ptr[unsafe_offset=6] = 58  # ':'
            write_2digits(ptr, 7, ss)
            return 9
        return 6

    def format_iso8601(self, z_for_utc: Bool = False) -> String:
        """Format offset as `"+HH:MM"` / `"-HH:MM"` (or `"Z"` if `z_for_utc`).
        """
        var buf = Array[UInt8, 12](uninitialized=True)
        var span = Span(buf)
        var n = self.format_into(span, z_for_utc=z_for_utc)
        return string_from_bytes(buf.unsafe_ptr(), n)

    def write_to[W: Writer](self, mut writer: W):
        """Write `±HH:MM` (or `±HH:MM:SS` if sub-minute) with zero allocations.
        """
        var buf = Array[UInt8, 12](uninitialized=True)
        var span = Span(buf)
        var n = self.format_into(span, z_for_utc=False)
        writer.write(
            StringSpan(
                unsafe_from_utf8=Span(unsafe_ptr=buf.unsafe_ptr(), length=n)
            )
        )

    def __str__(self) -> String:
        return self.format_iso8601(z_for_utc=False)
