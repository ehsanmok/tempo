"""High-speed SIMD and zero-allocation codecs for RFC 3339, ISO 8601, HTTP-date,
RFC 2822, and strftime/strptime.

Hot paths:
- `parse_rfc3339_fast`: 16-byte SIMD load validates all date/time digits and
  separators in parallel with zero heap allocations.
- `format_iso8601_buf`: stack-allocated 2-digit LUT formatter writing straight
  into a caller buffer (zero intermediate Strings).
- `format_http_date_buf`: fixed 29-byte IMF-fixdate (RFC 9110) formatter.
"""

from std.collections import Optional
from std.memory import bitcast
from tempo._calendar import (
    days_in_month,
    days_to_ymd,
    month_full_name,
    month_short_name,
    split_epoch_secs,
    weekday_from_days,
    weekday_full_name,
    weekday_short_name,
    write_2digits,
    write_4digits,
    ymd_to_days,
)
from tempo.civil import Date, DateTime, Time
from tempo.offset import Offset

comptime _SECS_PER_DAY: Int64 = 86400

# Unified 16-byte SIMD bounds for "YYYY-MM-DD?HH:MM":
# (v - _ISO16_LO) <= _ISO16_HI validates all 12 digits AND '-', '-', ':' in one op.
comptime _ISO16_LO = SIMD[DType.uint8, 16](
    48, 48, 48, 48, 45, 48, 48, 45, 48, 48, 0, 48, 48, 58, 48, 48
)
comptime _ISO16_HI = SIMD[DType.uint8, 16](
    9, 9, 9, 9, 0, 9, 9, 0, 9, 9, 255, 9, 9, 0, 9, 9
)

# Unified 16-byte SIMD bounds for IMF-fixdate bytes 12..27: "YYYY HH:MM:SS GM".
comptime _IMF16_LO = SIMD[DType.uint8, 16](
    48, 48, 48, 48, 32, 48, 48, 58, 48, 48, 58, 48, 48, 32, 71, 77
)
comptime _IMF16_HI = SIMD[DType.uint8, 16](
    9, 9, 9, 9, 0, 9, 9, 0, 9, 9, 0, 9, 9, 0, 0, 0
)

comptime _POW10_9 = SIMD[DType.int32, 16](
    1_000_000_000,
    100_000_000,
    10_000_000,
    1_000_000,
    100_000,
    10_000,
    1_000,
    100,
    10,
    1,
    1,
    1,
    1,
    1,
    1,
    1,
)

comptime _WDAY_COMMA_LUT = StaticString("Mon,Tue,Wed,Thu,Fri,Sat,Sun,")
comptime _MON_SPACE_LUT = StaticString(
    "Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec "
)


@always_inline
def _pack_ci3(b: Span[UInt8, _], pos: Int) -> UInt32:
    """Pack 3 ASCII bytes with bit 5 set (exact case-folding for a-z/A-Z)."""
    return (
        (UInt32(b[pos] | 32) << 16)
        | (UInt32(b[pos + 1] | 32) << 8)
        | UInt32(b[pos + 2] | 32)
    )


@always_inline
def _ascii_lower(c: UInt8) -> UInt8:
    if c >= 65 and c <= 90:
        return c + 32
    return c


@always_inline
def _match_ci3(
    b: Span[UInt8, _], pos: Int, c0: UInt8, c1: UInt8, c2: UInt8
) -> Bool:
    return (
        _ascii_lower(b[pos]) == c0
        and _ascii_lower(b[pos + 1]) == c1
        and _ascii_lower(b[pos + 2]) == c2
    )


# Branchless SIMD lookup tables for 3-letter English month & weekday names.
comptime _MONTH_WORDS = SIMD[DType.uint32, 16](
    0,
    0x6A616E,  # 1: jan
    0x666562,  # 2: feb
    0x6D6172,  # 3: mar
    0x617072,  # 4: apr
    0x6D6179,  # 5: may
    0x6A756E,  # 6: jun
    0x6A756C,  # 7: jul
    0x617567,  # 8: aug
    0x736570,  # 9: sep
    0x6F6374,  # 10: oct
    0x6E6F76,  # 11: nov
    0x646563,  # 12: dec
    0,
    0,
    0,
)
comptime _MONTH_NUMS = SIMD[DType.uint32, 16](
    0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 0, 0, 0
)
comptime _WDAY_WORDS = SIMD[DType.uint32, 8](
    0x6D6F6E,  # mon
    0x747565,  # tue
    0x776564,  # wed
    0x746875,  # thu
    0x667269,  # fri
    0x736174,  # sat
    0x73756E,  # sun
    0,
)


@always_inline
def _parse_month_abbrev(b: Span[UInt8, _], pos: Int) -> Int:
    """Parse 3-letter case-insensitive English month name into `1..12` or `-1`.
    """
    if pos + 3 > len(b):
        return -1
    var w = _pack_ci3(b, pos)
    var m = Int(
        _MONTH_WORDS.eq(w)
        .select(_MONTH_NUMS, SIMD[DType.uint32, 16](0))
        .reduce_add()
    )
    return m if m != 0 else -1


# =============================================================================
# SIMD RFC 3339 / ISO 8601 Parser
# =============================================================================


@always_inline
def parse_rfc3339_fast(
    b: Span[UInt8, _],
    require_tz: Bool,
    allow_compact_offset: Bool = False,
) -> Tuple[Int64, Int32, Int32, Bool]:
    """Parse an RFC 3339 / ISO 8601 timestamp using 16-byte SIMD validation.

    Returns `(utc_secs, nsecs, offset_secs, ok)`. Never allocates on the heap.
    """
    var n = len(b)
    if n < 19:
        return (0, 0, 0, False)

    var ptr = b.unsafe_ptr()
    var v = ptr.unsafe_load[width=16, alignment=1](0)

    # Single-op 16-byte SIMD check for all 12 digits + '-', '-', ':'.
    var d = v - _ISO16_LO
    var sep_dt = v[10]
    var s0 = ptr[unsafe_offset=17] - 48
    var s1 = ptr[unsafe_offset=18] - 48
    if (
        d.gt(_ISO16_HI).reduce_or()
        | ((sep_dt | 32) != 116 and sep_dt != 32)
        | (ptr[unsafe_offset=16] != 58)
        | (s0 > 9)
        | (s1 > 9)
    ):
        return (0, 0, 0, False)

    # Extract all 5 date/time fields via two 64-bit GPR bitcasts (zero pextrb).
    var d64 = bitcast[DType.uint64, 2](d)
    var lo64 = d64[0]
    var hi64 = d64[1]
    var yw = lo64 & 0xFFFFFFFF
    var yp = ((yw & 0x00FF00FF) * 10) + ((yw >> 8) & 0x00FF00FF)
    var year = Int64(((yp & 0xFFFF) * 100) + (yp >> 16))
    var month = Int(((lo64 >> 40) & 0xFF) * 10 + ((lo64 >> 48) & 0xFF))
    var day = Int((hi64 & 0xFF) * 10 + ((hi64 >> 8) & 0xFF))
    var hour = Int(((hi64 >> 24) & 0xFF) * 10 + ((hi64 >> 32) & 0xFF))
    var minute = Int(((hi64 >> 48) & 0xFF) * 10 + ((hi64 >> 56) & 0xFF))
    var sec = Int(s0) * 10 + Int(s1)

    if (
        (UInt32(month - 1) > 11)
        | (UInt32(day - 1) > 30)
        | (UInt32(hour) > 23)
        | (UInt32(minute) > 59)
        | (UInt32(sec) > 60)
    ):
        return (0, 0, 0, False)
    if day > 28 and day > days_in_month(year, month):
        return (0, 0, 0, False)

    var is_leap_sec = sec == 60
    # Fast path for the most common 20-byte UTC form "YYYY-MM-DDTHH:MM:SSZ".
    if n == 20 and ((ptr[unsafe_offset=19] | 32) == 122):
        if is_leap_sec:
            if hour != 23 or minute != 59:
                return (0, 0, 0, False)
            sec = 59
        var total = ymd_to_days(year, month, day) * _SECS_PER_DAY + Int64(
            hour * 3600 + minute * 60 + sec
        )
        return (total, 0, 0, True)

    var pos = 19
    var nsecs: Int32 = 0

    # Optional fractional seconds ".f" .. ".fffffffff" (SWAR 8-digit fast path).
    if pos < n and ptr[unsafe_offset=pos] == 46:  # '.'
        pos += 1
        var frac_start = pos
        if pos + 8 <= n:
            var fv = ptr.unsafe_load[width=8, alignment=1](pos) - SIMD[
                DType.uint8, 8
            ](48)
            if not fv.gt(9).reduce_or():
                var w = bitcast[DType.uint64, 1](fv)
                w = ((w & 0x00FF00FF00FF00FF) * 10) + (
                    (w >> 8) & 0x00FF00FF00FF00FF
                )
                w = ((w & 0x0000FFFF0000FFFF) * 100) + (
                    (w >> 16) & 0x0000FFFF0000FFFF
                )
                var f8 = Int32(((w & 0xFFFFFFFF) * 10000) + (w >> 32)) * 10
                pos += 8
                if pos < n:
                    var d9 = ptr[unsafe_offset=pos] - 48
                    if d9 <= 9:
                        f8 += Int32(d9)
                        pos += 1
                        while pos < n and (ptr[unsafe_offset=pos] - 48) <= 9:
                            pos += 1
                nsecs = f8
        if pos == frac_start:
            var fval: Int32 = 0
            var fcnt = 0
            while pos < n:
                var c = ptr[unsafe_offset=pos] - 48
                if c > 9:
                    break
                if fcnt < 9:
                    fval = fval * 10 + Int32(c)
                    fcnt += 1
                pos += 1
            if fcnt == 0:
                return (0, 0, 0, False)
            nsecs = fval * _POW10_9[fcnt]

    # Timezone suffix: Z / z / ±HH:MM / ±HHMM (or omitted if not require_tz).
    var offset_secs: Int32 = 0
    if pos == n:
        if require_tz:
            return (0, 0, 0, False)
    else:
        var tz0 = ptr[unsafe_offset=pos]
        if tz0 == 90 or tz0 == 122:  # 'Z' / 'z'
            if pos + 1 != n:
                return (0, 0, 0, False)
        elif tz0 == 43 or tz0 == 45:  # '+' / '-'
            var sign: Int32 = 1 if tz0 == 43 else -1
            var rem = n - pos
            var oh: Int
            var om: Int
            if rem == 6 and ptr[unsafe_offset=pos + 3] == 58:  # ±HH:MM
                var h0 = ptr[unsafe_offset=pos + 1] - 48
                var h1 = ptr[unsafe_offset=pos + 2] - 48
                var m0 = ptr[unsafe_offset=pos + 4] - 48
                var m1 = ptr[unsafe_offset=pos + 5] - 48
                if h0 > 9 or h1 > 9 or m0 > 9 or m1 > 9:
                    return (0, 0, 0, False)
                oh = Int(h0) * 10 + Int(h1)
                om = Int(m0) * 10 + Int(m1)
            elif allow_compact_offset and rem == 5:  # ISO 8601 ±HHMM
                var h0 = ptr[unsafe_offset=pos + 1] - 48
                var h1 = ptr[unsafe_offset=pos + 2] - 48
                var m0 = ptr[unsafe_offset=pos + 3] - 48
                var m1 = ptr[unsafe_offset=pos + 4] - 48
                if h0 > 9 or h1 > 9 or m0 > 9 or m1 > 9:
                    return (0, 0, 0, False)
                oh = Int(h0) * 10 + Int(h1)
                om = Int(m0) * 10 + Int(m1)
            else:
                return (0, 0, 0, False)
            if oh > 23 or om > 59:
                return (0, 0, 0, False)
            offset_secs = sign * Int32(oh * 3600 + om * 60)
        else:
            return (0, 0, 0, False)

    if is_leap_sec:
        # RFC 3339 §5.6: leap second 60 is only valid at 23:59:60 UTC.
        var utc_tod = Int64(hour * 3600 + minute * 60) - Int64(offset_secs)
        var utc_mod = utc_tod - (utc_tod // _SECS_PER_DAY) * _SECS_PER_DAY
        if utc_mod != 86340:
            return (0, 0, 0, False)
        sec = 59

    var total_secs = (
        ymd_to_days(year, month, day) * _SECS_PER_DAY
        + Int64(hour * 3600 + minute * 60 + sec)
        - Int64(offset_secs)
    )
    return (total_secs, nsecs, offset_secs, True)


@always_inline
def parse_rfc3339_checked(
    s: StringSpan,
    require_tz: Bool,
    allow_compact_offset: Bool = False,
) raises -> Tuple[Int64, Int32, Int32]:
    """Parse RFC 3339 / ISO 8601 with descriptive error messages on failure."""
    var res = parse_rfc3339_fast(s.as_bytes(), require_tz, allow_compact_offset)
    if res[3]:
        return (res[0], res[1], res[2])
    return _rfc3339_error(s, require_tz)


@no_inline
def _rfc3339_error(
    s: StringSpan, require_tz: Bool
) raises -> Tuple[Int64, Int32, Int32]:
    var b = s.as_bytes()
    var n = len(b)
    if n < 19:
        raise Error(
            "tempo: ISO 8601 / RFC 3339 timestamp too short (expected >= 19"
            " bytes): "
            + String(s)
        )
    if b[4] != 45 or b[7] != 45 or b[13] != 58 or b[16] != 58:
        raise Error(
            "tempo: invalid date/time separators (expected"
            " YYYY-MM-DDTHH:MM:SS): "
            + String(s)
        )
    if b[10] != 84 and b[10] != 116 and b[10] != 32:
        raise Error(
            "tempo: expected 'T' or space between date and time: " + String(s)
        )
    if require_tz and n == 19:
        raise Error(
            "tempo: RFC 3339 timestamp requires 'Z' or UTC offset: " + String(s)
        )
    raise Error(
        "tempo: invalid RFC 3339 / ISO 8601 timestamp (check calendar date,"
        " fractional digits, or timezone suffix): "
        + String(s)
    )


# =============================================================================
# Zero-Allocation ISO 8601 / RFC 3339 Formatter
# =============================================================================


@always_inline
def _write_frac_precision[
    origin: MutOrigin
](ptr: Pointer[UInt8, origin], pos: Int, nsecs: Int32, precision: Int) -> Int:
    """Write sub-second digits according to `precision` (-1=AutoSi, 0/3/6/9)."""
    if precision == 0:
        return pos
    var v = Int(nsecs)
    if precision < 0 and v == 0:
        return pos

    ptr[unsafe_offset=pos] = 46  # '.'
    var ms = v // 1_000_000
    var rem1 = v - ms * 1_000_000
    var us = rem1 // 1_000
    var ns = rem1 - us * 1_000

    # Write 3 millisecond digits.
    var m0 = ms // 100
    ptr[unsafe_offset=pos + 1] = UInt8(48 + m0)
    write_2digits(ptr, pos + 2, ms - m0 * 100)
    if precision == 3 or (precision < 0 and rem1 == 0):
        return pos + 4

    # Write 3 microsecond digits.
    var u0 = us // 100
    ptr[unsafe_offset=pos + 4] = UInt8(48 + u0)
    write_2digits(ptr, pos + 5, us - u0 * 100)
    if precision == 6 or (precision < 0 and ns == 0):
        return pos + 7

    # Write 3 nanosecond digits.
    var n0 = ns // 100
    ptr[unsafe_offset=pos + 7] = UInt8(48 + n0)
    write_2digits(ptr, pos + 8, ns - n0 * 100)
    return pos + 10


@no_inline
def _write_extreme_year[
    origin: MutOrigin
](ptr: Pointer[UInt8, origin], year: Int64) -> Int:
    var y = year
    var pos = 0
    if y < 0:
        ptr[unsafe_offset=0] = 45  # '-'
        pos = 1
        y = -y
    var ys = String(y)
    var yb = ys.as_bytes()
    for i in range(len(yb)):
        ptr[unsafe_offset=pos] = yb[i]
        pos += 1
    return pos


@always_inline
def format_iso8601_buf[
    origin: MutOrigin
](
    utc_secs: Int64,
    nsecs: Int32,
    offset_secs: Int32,
    z_for_utc: Bool,
    precision: Int,
    ptr: Pointer[UInt8, origin],
) -> Int:
    """Format a timestamp into `ptr` (`len >= 40`) with zero heap allocations.

    Returns exact number of ASCII bytes written.
    """
    var local_secs = utc_secs + Int64(offset_secs)
    var dt = split_epoch_secs(local_secs)
    var days = dt[0]
    var t = dt[1]

    var ymd = days_to_ymd(days)
    var year = ymd[0]
    var month = ymd[1]
    var day = ymd[2]

    var hour = Int(t // 3600)
    var rem = t - UInt32(hour) * 3600
    var minute = Int(rem // 60)
    var sec = Int(rem - UInt32(minute) * 60)

    # Constant-offset fast path for 4-digit years (0000..9999).
    if UInt64(year) <= 9999:
        write_4digits(ptr, 0, Int(year))
        ptr[unsafe_offset=4] = 45  # '-'
        write_2digits(ptr, 5, month)
        ptr[unsafe_offset=7] = 45  # '-'
        write_2digits(ptr, 8, day)
        ptr[unsafe_offset=10] = 84  # 'T'
        write_2digits(ptr, 11, hour)
        ptr[unsafe_offset=13] = 58  # ':'
        write_2digits(ptr, 14, minute)
        ptr[unsafe_offset=16] = 58  # ':'
        write_2digits(ptr, 17, sec)
        if (
            (precision == 0 or (precision < 0 and nsecs == 0))
            and z_for_utc
            and offset_secs == 0
        ):
            ptr[unsafe_offset=19] = 90  # 'Z'
            return 20
        var pos = _write_frac_precision(ptr, 19, nsecs, precision)
        if z_for_utc and offset_secs == 0:
            ptr[unsafe_offset=pos] = 90  # 'Z'
            return pos + 1
        return _write_iso_offset(ptr, pos, offset_secs)

    var pos = _write_extreme_year(ptr, year)
    ptr[unsafe_offset=pos] = 45  # '-'
    write_2digits(ptr, pos + 1, month)
    ptr[unsafe_offset=pos + 3] = 45  # '-'
    write_2digits(ptr, pos + 4, day)
    ptr[unsafe_offset=pos + 6] = 84  # 'T'
    write_2digits(ptr, pos + 7, hour)
    ptr[unsafe_offset=pos + 9] = 58  # ':'
    write_2digits(ptr, pos + 10, minute)
    ptr[unsafe_offset=pos + 12] = 58  # ':'
    write_2digits(ptr, pos + 13, sec)
    pos = _write_frac_precision(ptr, pos + 15, nsecs, precision)
    if z_for_utc and offset_secs == 0:
        ptr[unsafe_offset=pos] = 90  # 'Z'
        return pos + 1
    return _write_iso_offset(ptr, pos, offset_secs)


@always_inline
def _write_iso_offset[
    origin: MutOrigin
](ptr: Pointer[UInt8, origin], pos: Int, offset_secs: Int32) -> Int:
    var off = Int(offset_secs)
    if off < 0:
        ptr[unsafe_offset=pos] = 45  # '-'
        off = -off
    else:
        ptr[unsafe_offset=pos] = 43  # '+'
    var u = UInt32(off)
    var oh = Int(u // 3600)
    var orem = u - UInt32(oh) * 3600
    var om = Int(orem // 60)
    var os = Int(orem - UInt32(om) * 60)
    write_2digits(ptr, pos + 1, oh)
    ptr[unsafe_offset=pos + 3] = 58  # ':'
    write_2digits(ptr, pos + 4, om)
    if os != 0:
        ptr[unsafe_offset=pos + 6] = 58  # ':'
        write_2digits(ptr, pos + 7, os)
        return pos + 9
    return pos + 6


# =============================================================================
# RFC 9110 HTTP-date & RFC 2822 Codec
# =============================================================================


@always_inline
def format_http_date_buf[
    origin: MutOrigin
](utc_secs: Int64, ptr: Pointer[UInt8, origin]) -> Int:
    """Write fixed 29-byte IMF-fixdate `"Sun, 06 Nov 1994 08:49:37 GMT"` to `ptr`.
    """
    var dt = split_epoch_secs(utc_secs)
    var days = dt[0]
    var t = dt[1]

    var ymd = days_to_ymd(days)
    var wd = weekday_from_days(days)
    var wlut = _WDAY_COMMA_LUT.as_bytes().unsafe_ptr()
    var mlut = _MON_SPACE_LUT.as_bytes().unsafe_ptr()

    var h = Int(t // 3600)
    var rem = t - UInt32(h) * 3600
    var mi = Int(rem // 60)
    var s = Int(rem - UInt32(mi) * 60)

    ptr.unsafe_store[alignment=1](
        0, wlut.unsafe_load[width=4, alignment=1]((wd - 1) * 4)
    )
    ptr[unsafe_offset=4] = 32  # ' '
    write_2digits(ptr, 5, ymd[2])
    ptr[unsafe_offset=7] = 32  # ' '
    ptr.unsafe_store[alignment=1](
        8, mlut.unsafe_load[width=4, alignment=1]((ymd[1] - 1) * 4)
    )
    write_4digits(ptr, 12, Int(ymd[0]))
    ptr[unsafe_offset=16] = 32  # ' '
    write_2digits(ptr, 17, h)
    ptr[unsafe_offset=19] = 58  # ':'
    write_2digits(ptr, 20, mi)
    ptr[unsafe_offset=22] = 58  # ':'
    write_2digits(ptr, 23, s)
    ptr.unsafe_store[alignment=1](
        25, SIMD[DType.uint8, 4](32, 71, 77, 84)  # " GMT"
    )
    return 29


@always_inline
def _read_int(
    b: Span[UInt8, _], mut pos: Int, max_digits: Int
) -> Tuple[Int, Int]:
    """Read up to `max_digits` ASCII decimal digits; return `(value, count)`."""
    var val = 0
    var cnt = 0
    var n = len(b)
    while pos < n and cnt < max_digits:
        var d = Int(b[pos]) - 48
        if d < 0 or d > 9:
            break
        val = val * 10 + d
        pos += 1
        cnt += 1
    return (val, cnt)


@always_inline
def _skip_spaces(b: Span[UInt8, _], mut pos: Int):
    var n = len(b)
    while pos < n and (b[pos] == 32 or b[pos] == 9):
        pos += 1


@always_inline
def _require_spaces(b: Span[UInt8, _], mut pos: Int) -> Bool:
    var start = pos
    _skip_spaces(b, pos)
    return pos > start


@always_inline
def _is_short_weekday(b: Span[UInt8, _], pos: Int) -> Bool:
    """Return True if `b[pos..pos+3]` is an English 3-letter weekday name."""
    if pos + 3 > len(b):
        return False
    return _WDAY_WORDS.eq(_pack_ci3(b, pos)).reduce_or()


def _match_ci_word(
    b: Span[UInt8, _], start: Int, length: Int, target: StringLiteral
) -> Bool:
    var tb = StringSpan(target).as_bytes()
    if length != len(tb) or start + length > len(b):
        return False
    for i in range(length):
        if _ascii_lower(b[start + i]) != tb[i]:
            return False
    return True


def _is_valid_weekday_token(b: Span[UInt8, _], start: Int, end: Int) -> Bool:
    """Validate short (`Mon`..`Sun`) or RFC 850 full (`Monday`..`Sunday`) weekday.
    """
    var length = end - start
    if length == 3:
        return _is_short_weekday(b, start)
    if length == 6:
        return (
            _match_ci_word(b, start, 6, "monday")
            or _match_ci_word(b, start, 6, "friday")
            or _match_ci_word(b, start, 6, "sunday")
        )
    if length == 7:
        return _match_ci_word(b, start, 7, "tuesday")
    if length == 8:
        return _match_ci_word(b, start, 8, "thursday") or _match_ci_word(
            b, start, 8, "saturday"
        )
    if length == 9:
        return _match_ci_word(b, start, 9, "wednesday")
    return False


def _skip_optional_rfc5322_comment(b: Span[UInt8, _], mut pos: Int) raises:
    """Skip trailing whitespace and optional parenthesized RFC 5322 comment."""
    var n = len(b)
    _skip_spaces(b, pos)
    if pos < n and b[pos] == 40:  # '('
        var depth = 1
        pos += 1
        while pos < n and depth > 0:
            var c = b[pos]
            if c == 92 and pos + 1 < n:  # '\\' escape
                pos += 2
                continue
            if c == 40:
                depth += 1
            elif c == 41:
                depth -= 1
            pos += 1
        if depth != 0:
            raise Error("tempo: unclosed comment in RFC 5322 date")
        _skip_spaces(b, pos)


def _parse_rfc2822_tz(
    b: Span[UInt8, _], pos: Int, strict_http: Bool = False
) raises -> Int32:
    """Parse RFC 9110 / RFC 5322 timezone token (`GMT`, `±HHMM`, `obs-zone`)."""
    var n = len(b)
    if pos >= n:
        raise Error("tempo: missing timezone in RFC 5322 / HTTP-date")

    if strict_http:
        # RFC 9110 §5.6.7 mandates literal "GMT".
        if (
            pos + 3 <= n
            and b[pos] == 71
            and b[pos + 1] == 77
            and b[pos + 2] == 84
        ):
            var end = pos + 3
            _skip_spaces(b, end)
            if end == n:
                return 0
        raise Error("tempo: RFC 9110 HTTP-date requires 'GMT' timezone")

    var c0 = b[pos]
    if c0 == 43 or c0 == 45:  # '+' / '-'
        if pos + 5 > n:
            raise Error("tempo: truncated numeric offset in RFC 5322 date")
        var sign: Int32 = 1 if c0 == 43 else -1
        var h0 = Int(b[pos + 1]) - 48
        var h1 = Int(b[pos + 2]) - 48
        var m0 = Int(b[pos + 3]) - 48
        var m1 = Int(b[pos + 4]) - 48
        if (
            h0 < 0
            or h0 > 9
            or h1 < 0
            or h1 > 9
            or m0 < 0
            or m0 > 9
            or m1 < 0
            or m1 > 9
        ):
            raise Error("tempo: invalid numeric offset in RFC 5322 date")
        var hh = h0 * 10 + h1
        var mm = m0 * 10 + m1
        if hh > 23 or mm > 59:
            raise Error("tempo: numeric offset out of range in RFC 5322 date")
        var end = pos + 5
        _skip_optional_rfc5322_comment(b, end)
        if end != n:
            raise Error("tempo: trailing characters after RFC 5322 timezone")
        return sign * Int32(hh * 3600 + mm * 60)

    # Measure alphabetic token length up to space / '(' / end.
    var tok_end = pos
    while (
        tok_end < n
        and b[tok_end] != 32
        and b[tok_end] != 9
        and b[tok_end] != 40
    ):
        tok_end += 1
    var tok_len = tok_end - pos
    var tail = tok_end
    _skip_optional_rfc5322_comment(b, tail)
    if tail != n:
        raise Error("tempo: trailing characters after RFC 5322 timezone")

    if tok_len == 1:
        # RFC 5322 §4.3 military obs-zone: A-I, K-Z -> -0000 (UTC).
        var lo = _ascii_lower(b[pos])
        if lo >= 97 and lo <= 122 and lo != 106:  # 'a'..'z' except 'j'
            return 0
    if (
        tok_len == 2
        and _ascii_lower(b[pos]) == 117
        and _ascii_lower(b[pos + 1]) == 116
    ):
        return 0  # UT
    if tok_len == 3:
        if _match_ci3(b, pos, 103, 109, 116):  # gmt
            return 0
        if _match_ci3(b, pos, 117, 116, 99):  # utc
            return 0
        if _match_ci3(b, pos, 101, 115, 116):  # est
            return -5 * 3600
        if _match_ci3(b, pos, 101, 100, 116):  # edt
            return -4 * 3600
        if _match_ci3(b, pos, 99, 115, 116):  # cst
            return -6 * 3600
        if _match_ci3(b, pos, 99, 100, 116):  # cdt
            return -5 * 3600
        if _match_ci3(b, pos, 109, 115, 116):  # mst
            return -7 * 3600
        if _match_ci3(b, pos, 109, 100, 116):  # mdt
            return -6 * 3600
        if _match_ci3(b, pos, 112, 115, 116):  # pst
            return -8 * 3600
        if _match_ci3(b, pos, 112, 100, 116):  # pdt
            return -7 * 3600
    raise Error("tempo: unsupported timezone token in RFC 5322 / HTTP-date")


@always_inline
def parse_http_or_rfc2822(
    s: StringSpan, strict_http: Bool = False
) raises -> Tuple[Int64, Int32]:
    """Parse RFC 9110 HTTP-date (IMF-fixdate, RFC 850, asctime) or RFC 2822.

    Returns `(utc_secs, offset_secs)`.
    """
    var b = s.as_bytes()
    var n = len(b)

    # Fast path for canonical 29-byte IMF-fixdate: "Sun, 06 Nov 1994 08:49:37 GMT".
    if (
        n == 29
        and _is_short_weekday(b, 0)
        and b.unsafe_ptr()[unsafe_offset=3] == 44
        and b.unsafe_ptr()[unsafe_offset=4] == 32
        and b.unsafe_ptr()[unsafe_offset=7] == 32
        and b.unsafe_ptr()[unsafe_offset=11] == 32
        and b.unsafe_ptr()[unsafe_offset=28] == 84
    ):
        var ptr = b.unsafe_ptr()
        var dv = ptr.unsafe_load[width=16, alignment=1](12) - _IMF16_LO
        var d0 = ptr[unsafe_offset=5] - 48
        var d1 = ptr[unsafe_offset=6] - 48
        var mon = _parse_month_abbrev(b, 8)
        if (
            not dv.gt(_IMF16_HI).reduce_or()
            and d0 <= 9
            and d1 <= 9
            and mon >= 1
        ):
            var dv64 = bitcast[DType.uint64, 2](dv)
            var lo64 = dv64[0]
            var hi64 = dv64[1]
            var yw = lo64 & 0xFFFFFFFF
            var yp = ((yw & 0x00FF00FF) * 10) + ((yw >> 8) & 0x00FF00FF)
            var y = Int64(((yp & 0xFFFF) * 100) + (yp >> 16))
            var d = Int(d0) * 10 + Int(d1)
            var h = Int(((lo64 >> 40) & 0xFF) * 10 + ((lo64 >> 48) & 0xFF))
            var mi = Int((hi64 & 0xFF) * 10 + ((hi64 >> 8) & 0xFF))
            var sec = Int(((hi64 >> 24) & 0xFF) * 10 + ((hi64 >> 32) & 0xFF))
            if (
                (UInt32(d - 1) <= 30)
                & (UInt32(h) <= 23)
                & (UInt32(mi) <= 59)
                & (UInt32(sec) <= 60)
            ):
                if (d <= 28 or d <= days_in_month(y, mon)) and (
                    sec <= 59 or (h == 23 and mi == 59)
                ):
                    var clamped = 59 if sec == 60 else sec
                    var total = ymd_to_days(y, mon, d) * _SECS_PER_DAY + Int64(
                        h * 3600 + mi * 60 + clamped
                    )
                    return (total, 0)

    return _parse_http_or_rfc2822_slow(s, strict_http)


@no_inline
def _parse_http_or_rfc2822_slow(
    s: StringSpan, strict_http: Bool = False
) raises -> Tuple[Int64, Int32]:
    var b = s.as_bytes()
    var n = len(b)
    var pos = 0
    _skip_spaces(b, pos)
    if pos >= n:
        raise Error("tempo: empty HTTP-date / RFC 2822 string")

    # Optional weekday prefix: either comma-terminated ("Sun, " / "Sunday, ")
    # or whitespace-terminated asctime ("Sun Nov  6 08:49:37 1994").
    var first = b[pos]
    if not (first >= 48 and first <= 57):
        var sep_idx = -1
        var is_asc = False
        for i in range(pos, n):
            var ch = b[i]
            if ch == 44:  # ','
                sep_idx = i
                is_asc = False
                break
            if ch == 32 or ch == 9:  # SP / HTAB
                sep_idx = i
                is_asc = True
                break
        if sep_idx < 0:
            raise Error(
                "tempo: invalid weekday in RFC 5322 / HTTP-date: " + String(s)
            )
        if is_asc:
            # ANSI C asctime format: "Sun Nov  6 08:49:37 1994".
            if sep_idx != pos + 3 or not _is_short_weekday(b, pos):
                raise Error(
                    "tempo: invalid weekday in asctime date: " + String(s)
                )
            pos = sep_idx + 1
            _skip_spaces(b, pos)
            var mon = _parse_month_abbrev(b, pos)
            if mon < 1:
                raise Error(
                    "tempo: invalid month in asctime date: " + String(s)
                )
            pos += 3
            if not _require_spaces(b, pos):
                raise Error(
                    "tempo: expected space after month in asctime date: "
                    + String(s)
                )
            var d_res = _read_int(b, pos, 2)
            if d_res[1] == 0:
                raise Error("tempo: invalid day in asctime date: " + String(s))
            if not _require_spaces(b, pos):
                raise Error(
                    "tempo: expected space after day in asctime date: "
                    + String(s)
                )
            var h_res = _read_int(b, pos, 2)
            if h_res[1] != 2 or pos >= n or b[pos] != 58:
                raise Error("tempo: invalid hour in asctime date: " + String(s))
            pos += 1
            var m_res = _read_int(b, pos, 2)
            if m_res[1] != 2 or pos >= n or b[pos] != 58:
                raise Error(
                    "tempo: invalid minute in asctime date: " + String(s)
                )
            pos += 1
            var s_res = _read_int(b, pos, 2)
            if s_res[1] != 2:
                raise Error(
                    "tempo: invalid second in asctime date: " + String(s)
                )
            if not _require_spaces(b, pos):
                raise Error(
                    "tempo: expected space before year in asctime date: "
                    + String(s)
                )
            var y_res = _read_int(b, pos, 4)
            if y_res[1] != 4:
                raise Error("tempo: invalid year in asctime date: " + String(s))
            _skip_spaces(b, pos)
            if pos != n:
                raise Error(
                    "tempo: trailing bytes in asctime date: " + String(s)
                )
            var y = Int64(y_res[0])
            var d = d_res[0]
            var asc_sec = s_res[0]
            if (
                d < 1
                or d > days_in_month(y, mon)
                or h_res[0] > 23
                or m_res[0] > 59
                or asc_sec > 60
                or (asc_sec == 60 and (h_res[0] != 23 or m_res[0] != 59))
            ):
                raise Error("tempo: out-of-range asctime date: " + String(s))
            if asc_sec == 60:
                asc_sec = 59
            return (
                ymd_to_days(y, mon, d) * _SECS_PER_DAY
                + Int64(h_res[0] * 3600 + m_res[0] * 60 + asc_sec),
                0,
            )

        if not _is_valid_weekday_token(b, pos, sep_idx):
            raise Error(
                "tempo: invalid weekday in RFC 5322 / HTTP-date: " + String(s)
            )
        pos = sep_idx + 1
        _skip_spaces(b, pos)

    var d_res = _read_int(b, pos, 2)
    if d_res[1] == 0:
        raise Error("tempo: expected day in RFC 2822 / HTTP-date: " + String(s))
    var day = d_res[0]

    var is_rfc850 = pos < n and b[pos] == 45  # '-'
    if is_rfc850:
        pos += 1
    elif not _require_spaces(b, pos):
        raise Error(
            "tempo: expected separator after day in RFC 5322 / HTTP-date: "
            + String(s)
        )

    var mon = _parse_month_abbrev(b, pos)
    if mon < 1:
        raise Error(
            "tempo: invalid month in RFC 2822 / HTTP-date: " + String(s)
        )
    pos += 3

    if is_rfc850:
        if pos >= n or b[pos] != 45:
            raise Error("tempo: expected '-' in RFC 850 date: " + String(s))
        pos += 1
    elif not _require_spaces(b, pos):
        raise Error(
            "tempo: expected separator after month in RFC 5322 / HTTP-date: "
            + String(s)
        )

    var y_res = _read_int(b, pos, 4)
    if y_res[1] != 2 and y_res[1] != 4:
        raise Error("tempo: invalid year in RFC 2822 / HTTP-date: " + String(s))
    var year = Int64(y_res[0])
    if y_res[1] == 2:
        year = (2000 + year) if year < 50 else (1900 + year)

    if not _require_spaces(b, pos):
        raise Error(
            "tempo: expected separator after year in RFC 5322 / HTTP-date: "
            + String(s)
        )
    var h_res = _read_int(b, pos, 2)
    if h_res[1] != 2 or pos >= n or b[pos] != 58:
        raise Error("tempo: invalid hour in RFC 2822 / HTTP-date: " + String(s))
    pos += 1
    var m_res = _read_int(b, pos, 2)
    if m_res[1] != 2:
        raise Error(
            "tempo: invalid minute in RFC 5322 / HTTP-date: " + String(s)
        )
    var sec_val = 0
    if pos < n and b[pos] == 58:  # ':'
        pos += 1
        var s_res = _read_int(b, pos, 2)
        if s_res[1] != 2:
            raise Error(
                "tempo: invalid second in RFC 5322 / HTTP-date: " + String(s)
            )
        sec_val = s_res[0]
    elif strict_http:
        raise Error("tempo: HTTP-date requires seconds: " + String(s))
    if not _require_spaces(b, pos):
        raise Error(
            "tempo: expected space before timezone in RFC 5322 / HTTP-date: "
            + String(s)
        )

    var off = _parse_rfc2822_tz(b, pos, strict_http=strict_http)

    if (
        day < 1
        or day > days_in_month(year, mon)
        or h_res[0] > 23
        or m_res[0] > 59
        or sec_val > 60
    ):
        raise Error("tempo: out-of-range RFC 5322 / HTTP-date: " + String(s))

    if sec_val == 60:
        var utc_tod = Int64(h_res[0] * 3600 + m_res[0] * 60) - Int64(off)
        var utc_mod = utc_tod - (utc_tod // _SECS_PER_DAY) * _SECS_PER_DAY
        if utc_mod != 86340:
            raise Error("tempo: invalid leap second in RFC 5322 / HTTP-date")
        sec_val = 59

    var total = (
        ymd_to_days(year, mon, day) * _SECS_PER_DAY
        + Int64(h_res[0] * 3600 + m_res[0] * 60 + sec_val)
        - Int64(off)
    )
    return (total, off)


# =============================================================================
# strftime / strptime Engine
# =============================================================================


def _append_2digits(mut out: String, val: Int):
    var buf = Array[UInt8, 2](uninitialized=True)
    write_2digits(buf.unsafe_ptr(), 0, val)
    out.write(StringSpan(unsafe_from_utf8=Span(buf)))


def _append_4digits(mut out: String, val: Int):
    if val >= 0 and val <= 9999:
        var buf = Array[UInt8, 4](uninitialized=True)
        write_4digits(buf.unsafe_ptr(), 0, val)
        out.write(StringSpan(unsafe_from_utf8=Span(buf)))
    else:
        out.write(val)


def _append_ndigits(mut out: String, val: Int, width: Int):
    var buf = Array[UInt8, 12](uninitialized=True)
    var v = val
    var i = width - 1
    while i >= 0:
        var q = v // 10
        buf[i] = UInt8(48 + (v - q * 10))
        v = q
        i -= 1
    out.write(
        StringSpan(
            unsafe_from_utf8=Span(unsafe_ptr=buf.unsafe_ptr(), length=width)
        )
    )


def strftime_format(
    dt: DateTime,
    offset_secs: Int32,
    tz_abbrev: StringSpan,
    fmt: StringSpan,
) -> String:
    """Format a civil `DateTime` (with optional offset and zone abbrev) via `strftime` tokens.

    Supported directives: `%Y`, `%y`, `%m`, `%d`, `%e`, `%H`, `%I`, `%p`, `%M`,
    `%S`, `%f`, `%3f`, `%6f`, `%9f`, `%a`, `%A`, `%b`, `%B`, `%j`, `%u`, `%w`,
    `%V`, `%G`, `%z`, `%:z`, `%Z`, `%F`, `%T`, `%R`, `%s`, `%%`.
    """
    var fb = fmt.as_bytes()
    var n = len(fb)
    var out = String(capacity_bytes=n + 32)
    var i = 0
    while i < n:
        if fb[i] != 37 or i + 1 >= n:  # '%'
            out.write(
                StringSpan(
                    unsafe_from_utf8=Span(
                        unsafe_ptr=fb.unsafe_ptr().unsafe_offset(i), length=1
                    )
                )
            )
            i += 1
            continue

        var spec = fb[i + 1]
        i += 2

        if spec == 58 and i < n and fb[i] == 122:  # '%:z'
            i += 1
            var off = Offset._unchecked(offset_secs)
            out.write(off.format_iso8601(z_for_utc=False))
            continue
        if (
            (spec == 51 or spec == 54 or spec == 57) and i < n and fb[i] == 102
        ):  # '%3f' / '%6f' / '%9f'
            i += 1
            if spec == 51:
                _append_ndigits(out, dt.time.millisecond(), 3)
            elif spec == 54:
                _append_ndigits(out, dt.time.microsecond(), 6)
            else:
                _append_ndigits(out, dt.time.nanosecond(), 9)
            continue

        if spec == 37:  # '%%'
            out.write("%")
        elif spec == 89:  # '%Y'
            _append_4digits(out, dt.year())
        elif spec == 121:  # '%y'
            var yy = dt.year() % 100
            if yy < 0:
                yy += 100
            _append_2digits(out, yy)
        elif spec == 109:  # '%m'
            _append_2digits(out, dt.month())
        elif spec == 100:  # '%d'
            _append_2digits(out, dt.day())
        elif spec == 101:  # '%e'
            var d = dt.day()
            if d < 10:
                out.write(" ", d)
            else:
                _append_2digits(out, d)
        elif spec == 72:  # '%H'
            _append_2digits(out, dt.hour())
        elif spec == 73:  # '%I'
            var h12 = dt.hour() % 12
            if h12 == 0:
                h12 = 12
            _append_2digits(out, h12)
        elif spec == 112:  # '%p'
            out.write("AM" if dt.hour() < 12 else "PM")
        elif spec == 77:  # '%M'
            _append_2digits(out, dt.minute())
        elif spec == 83:  # '%S'
            _append_2digits(out, dt.second())
        elif spec == 102:  # '%f'
            _append_ndigits(out, dt.time.microsecond(), 6)
        elif spec == 97:  # '%a'
            out.write(dt.weekday().short_name())
        elif spec == 65:  # '%A'
            out.write(dt.weekday().full_name())
        elif spec == 98:  # '%b'
            out.write(month_short_name(dt.month()))
        elif spec == 66:  # '%B'
            out.write(month_full_name(dt.month()))
        elif spec == 106:  # '%j'
            _append_ndigits(out, dt.date.day_of_year(), 3)
        elif spec == 117:  # '%u'
            out.write(dt.weekday().number_from_monday())
        elif spec == 119:  # '%w'
            out.write(dt.weekday().number_from_sunday())
        elif spec == 86:  # '%V'
            var iw = dt.date.iso_week()
            _append_2digits(out, iw[1])
        elif spec == 71:  # '%G'
            var iw = dt.date.iso_week()
            _append_4digits(out, iw[0])
        elif spec == 122:  # '%z' (+HHMM)
            var mag = Int(offset_secs)
            if mag < 0:
                out.write("-")
                mag = -mag
            else:
                out.write("+")
            _append_2digits(out, mag // 3600)
            _append_2digits(out, (mag % 3600) // 60)
        elif spec == 90:  # '%Z'
            out.write(tz_abbrev)
        elif spec == 70:  # '%F' (%Y-%m-%d)
            out.write(dt.date.format_iso8601())
        elif spec == 84:  # '%T' (%H:%M:%S)
            _append_2digits(out, dt.hour())
            out.write(":")
            _append_2digits(out, dt.minute())
            out.write(":")
            _append_2digits(out, dt.second())
        elif spec == 82:  # '%R' (%H:%M)
            _append_2digits(out, dt.hour())
            out.write(":")
            _append_2digits(out, dt.minute())
        elif spec == 115:  # '%s'
            var sn = dt.to_epoch_secs_nsecs()
            out.write(sn[0] - Int64(offset_secs))
        else:
            out.write("%")
            out.write(
                StringSpan(
                    unsafe_from_utf8=Span(
                        unsafe_ptr=fb.unsafe_ptr().unsafe_offset(i - 1),
                        length=1,
                    )
                )
            )
    return out


def _match_full_name_ci(
    b: Span[UInt8, _], mut pos: Int, target: StaticString
) -> Bool:
    var tb = target.as_bytes()
    var tn = len(tb)
    if pos + tn > len(b):
        return False
    for k in range(tn):
        if _ascii_lower(b[pos + k]) != _ascii_lower(tb[k]):
            return False
    pos += tn
    return True


def strptime_parse(
    s: StringSpan, fmt: StringSpan
) raises -> Tuple[DateTime, Optional[Offset]]:
    """Parse a date/time string according to a `strptime`-style format string.
    """
    var sb = s.as_bytes()
    var fb = fmt.as_bytes()
    var sn = len(sb)
    var fn_len = len(fb)

    var si = 0
    var fi = 0

    var year = 1970
    var month = 1
    var day = 1
    var hour = 0
    var minute = 0
    var second = 0
    var nsecs = 0
    var hour12 = -1
    var is_pm = -1
    var parsed_offset = Optional[Offset](None)

    while fi < fn_len:
        if fb[fi] != 37:
            if si >= sn or sb[si] != fb[fi]:
                raise Error(
                    "tempo: strptime mismatch at input byte "
                    + String(si)
                    + " for format "
                    + String(fmt)
                )
            si += 1
            fi += 1
            continue

        if fi + 1 >= fn_len:
            raise Error(
                "tempo: trailing '%' in strptime format: " + String(fmt)
            )
        var spec = fb[fi + 1]
        fi += 2

        if spec == 58 and fi < fn_len and fb[fi] == 122:  # '%:z'
            fi += 1
            if si < sn and (sb[si] == 90 or sb[si] == 122):
                parsed_offset = Offset.utc()
                si += 1
            else:
                if si + 6 > sn:
                    raise Error("tempo: truncated '%:z' offset in strptime")
                var off_span = StringSpan(
                    unsafe_from_utf8=Span(
                        unsafe_ptr=sb.unsafe_ptr().unsafe_offset(si), length=6
                    )
                )
                parsed_offset = Offset.parse(off_span)
                si += 6
            continue

        if spec == 37:  # '%%'
            if si >= sn or sb[si] != 37:
                raise Error("tempo: expected '%' in strptime")
            si += 1
        elif spec == 89:  # '%Y'
            var r = _read_int(sb, si, 4)
            if r[1] != 4:
                raise Error("tempo: expected 4-digit year for '%Y'")
            year = r[0]
        elif (
            spec == 121
        ):  # '%y' (POSIX: 00-68 -> 2000-2068, 69-99 -> 1969-1999)
            var r = _read_int(sb, si, 2)
            if r[1] != 2:
                raise Error("tempo: expected 2-digit year for '%y'")
            year = (2000 + r[0]) if r[0] < 69 else (1900 + r[0])
        elif spec == 109:  # '%m'
            var r = _read_int(sb, si, 2)
            if r[1] == 0:
                raise Error("tempo: expected month for '%m'")
            month = r[0]
        elif spec == 100 or spec == 101:  # '%d' / '%e'
            if spec == 101 and si < sn and sb[si] == 32:
                si += 1
            var r = _read_int(sb, si, 2)
            if r[1] == 0:
                raise Error("tempo: expected day for '%d'")
            day = r[0]
        elif spec == 72:  # '%H'
            var r = _read_int(sb, si, 2)
            if r[1] == 0:
                raise Error("tempo: expected hour for '%H'")
            hour = r[0]
        elif spec == 73:  # '%I'
            var r = _read_int(sb, si, 2)
            if r[1] == 0 or r[0] < 1 or r[0] > 12:
                raise Error("tempo: expected 12-hour clock [1..12] for '%I'")
            hour12 = r[0]
        elif spec == 112:  # '%p'
            if si + 2 > sn:
                raise Error("tempo: expected AM/PM for '%p'")
            var p0 = _ascii_lower(sb[si])
            var p1 = _ascii_lower(sb[si + 1])
            if p0 == 97 and p1 == 109:
                is_pm = 0
            elif p0 == 112 and p1 == 109:
                is_pm = 1
            else:
                raise Error("tempo: expected AM or PM for '%p'")
            si += 2
        elif spec == 77:  # '%M'
            var r = _read_int(sb, si, 2)
            if r[1] == 0:
                raise Error("tempo: expected minute for '%M'")
            minute = r[0]
        elif spec == 83:  # '%S'
            var r = _read_int(sb, si, 2)
            if r[1] == 0:
                raise Error("tempo: expected second for '%S'")
            second = r[0]
        elif spec == 102:  # '%f'
            var scale = 100_000_000
            var cnt = 0
            nsecs = 0
            while si < sn and cnt < 9:
                var d = Int(sb[si]) - 48
                if d < 0 or d > 9:
                    break
                nsecs += d * scale
                scale //= 10
                si += 1
                cnt += 1
            if cnt == 0:
                raise Error("tempo: expected fractional digits for '%f'")
        elif spec == 98:  # '%b'
            var m = _parse_month_abbrev(sb, si)
            if m < 1:
                raise Error("tempo: invalid abbreviated month for '%b'")
            month = m
            si += 3
        elif spec == 66:  # '%B'
            var matched = -1
            for idx in range(1, 13):
                if _match_full_name_ci(sb, si, month_full_name(idx)):
                    matched = idx
                    break
            if matched < 1:
                raise Error("tempo: invalid full month name for '%B'")
            month = matched
        elif spec == 97:  # '%a'
            var matched = False
            for idx in range(1, 8):
                if _match_full_name_ci(sb, si, weekday_short_name(idx)):
                    matched = True
                    break
            if not matched:
                raise Error("tempo: invalid abbreviated weekday for '%a'")
        elif spec == 65:  # '%A'
            var matched = False
            for idx in range(1, 8):
                if _match_full_name_ci(sb, si, weekday_full_name(idx)):
                    matched = True
                    break
            if not matched:
                raise Error("tempo: invalid full weekday name for '%A'")
        elif spec == 122:  # '%z'
            if si < sn and (sb[si] == 90 or sb[si] == 122):
                parsed_offset = Offset.utc()
                si += 1
            elif si + 6 <= sn and sb[si + 3] == 58:
                parsed_offset = Offset.parse(
                    StringSpan(
                        unsafe_from_utf8=Span(
                            unsafe_ptr=sb.unsafe_ptr().unsafe_offset(si),
                            length=6,
                        )
                    )
                )
                si += 6
            elif si + 5 <= sn:
                parsed_offset = Offset.parse(
                    StringSpan(
                        unsafe_from_utf8=Span(
                            unsafe_ptr=sb.unsafe_ptr().unsafe_offset(si),
                            length=5,
                        )
                    )
                )
                si += 5
            else:
                raise Error("tempo: invalid timezone offset for '%z'")
        elif spec == 70:  # '%F'
            if si + 10 > sn:
                raise Error("tempo: truncated '%F' date in strptime")
            var d = Date.parse_iso8601(
                StringSpan(
                    unsafe_from_utf8=Span(
                        unsafe_ptr=sb.unsafe_ptr().unsafe_offset(si), length=10
                    )
                )
            )
            year = d.year()
            month = d.month()
            day = d.day()
            si += 10
        elif spec == 84:  # '%T'
            if si + 8 > sn:
                raise Error("tempo: truncated '%T' time in strptime")
            var t = Time.parse_iso8601(
                StringSpan(
                    unsafe_from_utf8=Span(
                        unsafe_ptr=sb.unsafe_ptr().unsafe_offset(si), length=8
                    )
                )
            )
            hour = t.hour()
            minute = t.minute()
            second = t.second()
            si += 8
        elif spec == 82:  # '%R'
            var rh = _read_int(sb, si, 2)
            if rh[1] != 2 or si >= sn or sb[si] != 58:
                raise Error("tempo: invalid '%R' time in strptime")
            si += 1
            var rm = _read_int(sb, si, 2)
            if rm[1] != 2:
                raise Error("tempo: invalid '%R' minute in strptime")
            hour = rh[0]
            minute = rm[0]
        else:
            raise Error(
                "tempo: unsupported strptime directive in format: "
                + String(fmt)
            )

    if si != sn:
        raise Error(
            "tempo: trailing unparsed characters at byte "
            + String(si)
            + " in: "
            + String(s)
        )

    if hour12 >= 0:
        if is_pm == 1:
            hour = 12 if hour12 == 12 else hour12 + 12
        else:
            hour = 0 if hour12 == 12 else hour12

    return (
        DateTime.new(year, month, day, hour, minute, second, nsecs),
        parsed_offset,
    )
