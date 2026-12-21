"""Pure-Mojo RFC 8536 TZif (v1/v2/v3) binary parser and POSIX TZ rule engine.

Decodes standard POSIX `/usr/share/zoneinfo` binary files directly in pure Mojo
with zero external dependencies, including the v2/v3 footer POSIX TZ rule string
for accurate post-2038 DST transition evaluation across both hemispheres.
"""

from std.collections import List
from tempo._calendar import (
    days_to_year,
    is_leap_year,
    split_epoch_secs,
    weekday_from_days,
    ymd_to_days,
)
from tempo._platform import string_from_bytes
from tempo.offset import Offset

comptime _SECS_PER_DAY: Int64 = 86400
comptime _MONTH_CUM_DAYS = SIMD[DType.int16, 16](
    0, 0, 31, 59, 90, 120, 151, 181, 212, 243, 273, 304, 334, 0, 0, 0
)
comptime _MONTH_DAYS_NONLEAP = SIMD[DType.int8, 16](
    0, 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31, 0, 0, 0
)


# =============================================================================
# Offset metadata
# =============================================================================


struct TzOffsetInfo(Copyable, Equatable, Movable, Writable):
    """Resolved UTC offset, DST flag, and zone abbreviation for an instant."""

    var offset: Offset
    """Signed offset east of UTC."""
    var is_dst: Bool
    """True when Daylight Saving Time is active."""
    var abbrev: String
    """Short timezone designation (e.g. `"EST"`, `"EDT"`, `"UTC"`, `"IST"`)."""

    def __init__(out self, offset: Offset, is_dst: Bool, abbrev: String):
        self.offset = offset
        self.is_dst = is_dst
        self.abbrev = abbrev

    def __eq__(self, other: TzOffsetInfo) -> Bool:
        return (
            self.offset == other.offset
            and self.is_dst == other.is_dst
            and self.abbrev == other.abbrev
        )

    def __ne__(self, other: TzOffsetInfo) -> Bool:
        return not (self == other)

    def write_to[W: Writer](self, mut writer: W):
        writer.write(self.abbrev, "(", self.offset, ")")


# =============================================================================
# POSIX TZ Rule Engine (RFC 8536 §3.3.1)
# =============================================================================


struct _DstDateRule(Copyable, ImplicitlyCopyable, Movable):
    """Single POSIX DST transition rule (`Mm.w.d`, `Jn`, or `n` + `/time`)."""

    var kind: UInt8  # 0=none, 1=Mm.w.d, 2=Jn (1..365 no leap), 3=n (0..365 w/ leap)
    var month: UInt8
    var week: UInt8
    var dow: UInt8
    var julian_day: Int16
    var time_secs: Int32

    @always_inline
    def __init__(out self):
        self.kind = 0
        self.month = 0
        self.week = 0
        self.dow = 0
        self.julian_day = 0
        self.time_secs = 7200

    @always_inline
    def _transition_local_secs_fast(
        self, jan1: Int64, jan1_sun0: Int, leap: Int
    ) -> Int64:
        """Compute local transition epoch seconds using precomputed `(jan1, jan1_sun0, leap)`.
        """
        var day_epoch: Int64
        if self.kind == 1:  # Mm.w.d
            var m = Int(self.month)
            var m_off = Int(_MONTH_CUM_DAYS[m]) + (leap if m > 2 else 0)
            var first_sun0 = Int(UInt32(jan1_sun0 + m_off) % 7)
            var delta = Int(self.dow) - first_sun0
            if delta < 0:
                delta += 7
            var cand = 1 + delta + (Int(self.week) - 1) * 7
            var dim = Int(_MONTH_DAYS_NONLEAP[m]) + (leap if m == 2 else 0)
            if cand > dim:
                cand -= 7
            day_epoch = jan1 + Int64(m_off + cand - 1)
        elif self.kind == 2:  # Jn (1..365, Feb 29 never counted)
            var d = Int64(self.julian_day) - 1
            if leap != 0 and d >= 59:
                d += 1
            day_epoch = jan1 + d
        else:  # zero-based n (0..365, Feb 29 counted)
            day_epoch = jan1 + Int64(self.julian_day)
        return day_epoch * _SECS_PER_DAY + Int64(self.time_secs)

    def transition_local_secs(self, year: Int64) -> Int64:
        """Compute local wall-clock epoch seconds when this rule fires in `year`.
        """
        var jan1 = ymd_to_days(year, 1, 1)
        var jan1_wd = weekday_from_days(jan1)
        var jan1_sun0 = 0 if jan1_wd == 7 else jan1_wd
        var leap = 1 if is_leap_year(year) else 0
        return self._transition_local_secs_fast(jan1, jan1_sun0, leap)


struct PosixTzRule(Copyable, Movable):
    """Parsed POSIX TZ rule (`STDoffset[DST[offset],start[/time],end[/time]]`).
    """

    var valid: Bool
    var std_abbrev: String
    var std_offset: Int32  # seconds EAST of UTC
    var has_dst: Bool
    var dst_abbrev: String
    var dst_offset: Int32  # seconds EAST of UTC
    var dst_start: _DstDateRule
    var dst_end: _DstDateRule

    def __init__(out self):
        self.valid = False
        self.std_abbrev = ""
        self.std_offset = 0
        self.has_dst = False
        self.dst_abbrev = ""
        self.dst_offset = 0
        self.dst_start = _DstDateRule()
        self.dst_end = _DstDateRule()

    @staticmethod
    def parse(spec: StringSpan) raises -> PosixTzRule:
        """Parse a POSIX TZ string (e.g. `"EST5EDT,M3.2.0,M11.1.0"` or `"CET-1CEST,M3.5.0,M10.5.0/3"`).
        """
        var b = spec.as_bytes()
        var n = len(b)
        if n == 0:
            raise Error("tempo: empty POSIX TZ string")

        var rule = PosixTzRule()
        var pos = 0
        rule.std_abbrev = _parse_tz_abbrev(b, pos)
        var posix_std = _parse_tz_offset(b, pos, allow_wide=False)
        # POSIX sign is inverted relative to ISO 8601 (positive = west of UTC).
        rule.std_offset = -posix_std
        if rule.std_offset < -86399 or rule.std_offset > 86399:
            raise Error(
                "tempo: POSIX TZ std offset out of [-86399, 86399]: "
                + String(spec)
            )
        rule.valid = True

        if pos == n:
            return rule^

        rule.dst_abbrev = _parse_tz_abbrev(b, pos)
        if pos < n and b[pos] != 44:  # ','
            var posix_dst = _parse_tz_offset(b, pos, allow_wide=False)
            rule.dst_offset = -posix_dst
        else:
            rule.dst_offset = rule.std_offset + 3600
        if rule.dst_offset < -86399 or rule.dst_offset > 86399:
            raise Error(
                "tempo: POSIX TZ dst offset out of [-86399, 86399]: "
                + String(spec)
            )

        if pos >= n or b[pos] != 44:
            raise Error(
                "tempo: POSIX TZ DST rule missing ',start,end' transitions: "
                + String(spec)
            )
        pos += 1
        rule.dst_start = _parse_dst_date_rule(b, pos)
        if pos >= n or b[pos] != 44:
            raise Error(
                "tempo: POSIX TZ DST rule missing ',end' transition: "
                + String(spec)
            )
        pos += 1
        rule.dst_end = _parse_dst_date_rule(b, pos)
        if pos != n:
            raise Error(
                "tempo: trailing characters in POSIX TZ string: " + String(spec)
            )
        rule.has_dst = True
        return rule^

    @always_inline
    def _in_dst(self, utc_secs: Int64) -> Bool:
        var approx_local = utc_secs + Int64(self.std_offset)
        var days = split_epoch_secs(approx_local)[0]
        var year = days_to_year(days)
        var jan1 = ymd_to_days(year, 1, 1)
        var jan1_wd = weekday_from_days(jan1)
        var jan1_sun0 = 0 if jan1_wd == 7 else jan1_wd
        var leap = 1 if is_leap_year(year) else 0

        var start_utc = self.dst_start._transition_local_secs_fast(
            jan1, jan1_sun0, leap
        ) - Int64(self.std_offset)
        var end_utc = self.dst_end._transition_local_secs_fast(
            jan1, jan1_sun0, leap
        ) - Int64(self.dst_offset)

        if start_utc < end_utc:
            return utc_secs >= start_utc and utc_secs < end_utc
        return utc_secs >= start_utc or utc_secs < end_utc

    @always_inline
    def resolve_offset(self, utc_secs: Int64) -> Int32:
        """Return only the active UTC offset in seconds with zero `String` copies.
        """
        if not self.has_dst:
            return self.std_offset
        return self.dst_offset if self._in_dst(utc_secs) else self.std_offset

    @always_inline
    def resolve(self, utc_secs: Int64) -> TzOffsetInfo:
        """Evaluate this POSIX TZ rule at `utc_secs` in O(1)."""
        if not self.has_dst:
            return TzOffsetInfo(
                Offset._unchecked(self.std_offset), False, self.std_abbrev
            )
        if self._in_dst(utc_secs):
            return TzOffsetInfo(
                Offset._unchecked(self.dst_offset), True, self.dst_abbrev
            )
        return TzOffsetInfo(
            Offset._unchecked(self.std_offset), False, self.std_abbrev
        )


def _is_alpha(c: UInt8) -> Bool:
    return (c >= 65 and c <= 90) or (c >= 97 and c <= 122)


def _parse_tz_abbrev(b: Span[UInt8, _], mut pos: Int) raises -> String:
    """Parse unquoted alphabetic or RFC 8536 `<...>` quoted abbreviation."""
    var n = len(b)
    if pos >= n:
        raise Error("tempo: expected timezone abbreviation in POSIX TZ")
    if b[pos] == 60:  # '<'
        pos += 1
        var start = pos
        while pos < n and b[pos] != 62:  # '>'
            pos += 1
        if pos >= n or pos == start:
            raise Error("tempo: unterminated '<...>' abbreviation in POSIX TZ")
        var out = string_from_bytes(
            b.unsafe_ptr().unsafe_offset(start), pos - start
        )
        pos += 1
        return out^

    var start = pos
    while pos < n and _is_alpha(b[pos]):
        pos += 1
    if pos - start < 3:
        raise Error("tempo: POSIX TZ abbreviation must be >= 3 characters")
    return string_from_bytes(b.unsafe_ptr().unsafe_offset(start), pos - start)


def _read_digits(
    b: Span[UInt8, _], mut pos: Int, max_len: Int
) -> Tuple[Int, Int]:
    var n = len(b)
    var val = 0
    var cnt = 0
    while pos < n and cnt < max_len:
        var d = Int(b[pos]) - 48
        if d < 0 or d > 9:
            break
        val = val * 10 + d
        pos += 1
        cnt += 1
    return (val, cnt)


def _parse_tz_offset(
    b: Span[UInt8, _], mut pos: Int, allow_wide: Bool
) raises -> Int32:
    """Parse `[+|-]hh[:mm[:ss]]` POSIX offset/time in seconds."""
    var n = len(b)
    if pos >= n:
        raise Error("tempo: expected offset in POSIX TZ")
    var sign: Int32 = 1
    if b[pos] == 45:  # '-'
        sign = -1
        pos += 1
    elif b[pos] == 43:  # '+'
        pos += 1

    var h_res = _read_digits(b, pos, 3 if allow_wide else 2)
    if h_res[1] == 0:
        raise Error("tempo: expected hours in POSIX TZ offset")
    var hh = h_res[0]
    var max_h = 167 if allow_wide else 24
    if hh > max_h:
        raise Error("tempo: POSIX TZ hours out of range: " + String(hh))

    var mm = 0
    var ss = 0
    if pos < n and b[pos] == 58:  # ':'
        pos += 1
        var m_res = _read_digits(b, pos, 2)
        if m_res[1] == 0 or m_res[0] > 59:
            raise Error("tempo: invalid minutes in POSIX TZ offset")
        mm = m_res[0]
        if pos < n and b[pos] == 58:
            pos += 1
            var s_res = _read_digits(b, pos, 2)
            if s_res[1] == 0 or s_res[0] > 59:
                raise Error("tempo: invalid seconds in POSIX TZ offset")
            ss = s_res[0]

    return sign * Int32(hh * 3600 + mm * 60 + ss)


def _parse_dst_date_rule(
    b: Span[UInt8, _], mut pos: Int
) raises -> _DstDateRule:
    var n = len(b)
    if pos >= n:
        raise Error("tempo: expected DST transition rule in POSIX TZ")
    var r = _DstDateRule()
    if b[pos] == 77 or b[pos] == 109:  # 'M'
        pos += 1
        var m_res = _read_digits(b, pos, 2)
        if m_res[1] == 0 or m_res[0] < 1 or m_res[0] > 12:
            raise Error("tempo: invalid month in POSIX TZ M-rule")
        if pos >= n or b[pos] != 46:  # '.'
            raise Error("tempo: expected '.' in POSIX TZ M-rule")
        pos += 1
        var w_res = _read_digits(b, pos, 1)
        if w_res[1] != 1 or w_res[0] < 1 or w_res[0] > 5:
            raise Error("tempo: invalid week in POSIX TZ M-rule")
        if pos >= n or b[pos] != 46:
            raise Error("tempo: expected '.' in POSIX TZ M-rule")
        pos += 1
        var d_res = _read_digits(b, pos, 1)
        if d_res[1] != 1 or d_res[0] > 6:
            raise Error("tempo: invalid weekday in POSIX TZ M-rule")
        r.kind = 1
        r.month = UInt8(m_res[0])
        r.week = UInt8(w_res[0])
        r.dow = UInt8(d_res[0])
    elif b[pos] == 74 or b[pos] == 106:  # 'J'
        pos += 1
        var j_res = _read_digits(b, pos, 3)
        if j_res[1] == 0 or j_res[0] < 1 or j_res[0] > 365:
            raise Error("tempo: invalid day in POSIX TZ J-rule")
        r.kind = 2
        r.julian_day = Int16(j_res[0])
    else:
        var n_res = _read_digits(b, pos, 3)
        if n_res[1] == 0 or n_res[0] > 365:
            raise Error("tempo: invalid day in POSIX TZ Julian rule")
        r.kind = 3
        r.julian_day = Int16(n_res[0])

    if pos < n and b[pos] == 47:  # '/'
        pos += 1
        r.time_secs = _parse_tz_offset(b, pos, allow_wide=True)
    return r


# =============================================================================
# RFC 8536 TZif Binary Parser (v1 / v2 / v3)
# =============================================================================


@always_inline
def _be_u32(data: Span[UInt8, _], off: Int) -> UInt32:
    return (
        (UInt32(data[off]) << 24)
        | (UInt32(data[off + 1]) << 16)
        | (UInt32(data[off + 2]) << 8)
        | UInt32(data[off + 3])
    )


@always_inline
def _be_i32(data: Span[UInt8, _], off: Int) -> Int32:
    return Int32(_be_u32(data, off))


@always_inline
def _be_i64(data: Span[UInt8, _], off: Int) -> Int64:
    var hi = UInt64(_be_u32(data, off))
    var lo = UInt64(_be_u32(data, off + 4))
    return Int64((hi << 32) | lo)


struct _LocalTimeType(Copyable, Movable):
    var utoff: Int32
    var is_dst: Bool
    var abbrev: String

    def __init__(out self, utoff: Int32, is_dst: Bool, abbrev: String):
        self.utoff = utoff
        self.is_dst = is_dst
        self.abbrev = abbrev


struct TzifData(Copyable, Movable):
    """Parsed RFC 8536 TZif transition table and optional footer POSIX TZ rule.
    """

    var transitions: List[Int64]
    var type_indices: List[UInt8]
    var types: List[_LocalTimeType]
    var _type_utoffs: List[Int32]
    var _trans_utoffs: List[Int32]
    var _fast_buckets: List[SIMD[DType.int64, 4]]
    var _has_fast_buckets: Bool
    var _posix_cache: List[SIMD[DType.int64, 4]]
    var _posix_base_secs: Int64
    var _posix_span_secs: UInt64
    var _posix_min_utc: Int64
    var _has_posix_cache: Bool
    var default_type_idx: Int
    var posix_rule: PosixTzRule

    def __init__(out self):
        self.transitions = List[Int64]()
        self.type_indices = List[UInt8]()
        self.types = List[_LocalTimeType]()
        self._type_utoffs = List[Int32]()
        self._trans_utoffs = List[Int32]()
        self._fast_buckets = List[SIMD[DType.int64, 4]]()
        self._has_fast_buckets = False
        self._posix_cache = List[SIMD[DType.int64, 4]]()
        self._posix_base_secs = 0
        self._posix_span_secs = 0
        self._posix_min_utc = 0
        self._has_posix_cache = False
        self.default_type_idx = 0
        self.posix_rule = PosixTzRule()

    def _build_posix_cache(mut self):
        """Precompute exact POSIX DST transitions for years 2038..2101 (64 yrs).
        """
        if not self.posix_rule.valid or not self.posix_rule.has_dst:
            return
        self._posix_cache = List[SIMD[DType.int64, 4]](capacity=64)
        var jan1_cur = ymd_to_days(2038, 1, 1)
        self._posix_base_secs = jan1_cur * _SECS_PER_DAY
        for i in range(64):
            var year = Int64(2038 + i)
            var jan1_next = ymd_to_days(year + 1, 1, 1)
            var jan1_wd = weekday_from_days(jan1_cur)
            var jan1_sun0 = 0 if jan1_wd == 7 else jan1_wd
            var leap = 1 if is_leap_year(year) else 0
            var s_utc = self.posix_rule.dst_start._transition_local_secs_fast(
                jan1_cur, jan1_sun0, leap
            ) - Int64(self.posix_rule.std_offset)
            var e_utc = self.posix_rule.dst_end._transition_local_secs_fast(
                jan1_cur, jan1_sun0, leap
            ) - Int64(self.posix_rule.dst_offset)
            self._posix_cache.append(
                SIMD[DType.int64, 4](
                    jan1_cur * _SECS_PER_DAY,
                    jan1_next * _SECS_PER_DAY,
                    s_utc,
                    e_utc,
                )
            )
            jan1_cur = jan1_next
        self._posix_span_secs = UInt64(
            jan1_cur * _SECS_PER_DAY - self._posix_base_secs
        )
        var cnt = len(self.transitions)
        self._posix_min_utc = self.transitions[cnt - 1] if cnt > 0 else Int64(
            -9223372036854775807
        )
        self._has_posix_cache = True

    @staticmethod
    def from_posix_rule(rule: PosixTzRule) -> TzifData:
        """Create a `TzifData` backed solely by a POSIX TZ rule."""
        var tz = TzifData()
        tz.types.append(_LocalTimeType(rule.std_offset, False, rule.std_abbrev))
        tz._type_utoffs.append(rule.std_offset)
        tz.default_type_idx = 0
        tz.posix_rule = rule.copy()
        tz._build_posix_cache()
        return tz^

    @staticmethod
    def parse(data: Span[UInt8, _]) raises -> TzifData:
        """Parse a TZif v1, v2, or v3 binary payload per RFC 8536."""
        var n = len(data)
        if n < 44:
            raise Error("tempo: TZif data too short (< 44 bytes)")
        if data[0] != 84 or data[1] != 90 or data[2] != 105 or data[3] != 102:
            raise Error("tempo: invalid TZif magic header")

        var version = data[4]
        if version != 0 and version != 50 and version != 51:  # 0x00, '2', '3'
            raise Error("tempo: unsupported TZif version byte")

        var isutcnt = Int(_be_u32(data, 20))
        var isstdcnt = Int(_be_u32(data, 24))
        var leapcnt = Int(_be_u32(data, 28))
        var timecnt = Int(_be_u32(data, 32))
        var typecnt = Int(_be_u32(data, 36))
        var charcnt = Int(_be_u32(data, 40))

        # Overflow guard before v1_size multiplication / addition.
        if (
            isutcnt > n
            or isstdcnt > n
            or leapcnt > n
            or timecnt > n
            or typecnt > n
            or charcnt > n
        ):
            raise Error("tempo: TZif v1 header counts exceed payload length")

        var use_64 = version >= 50  # '2', '3'
        var block_start = 44
        if use_64:
            var v1_size = (
                44
                + timecnt * 5
                + typecnt * 6
                + charcnt
                + leapcnt * 8
                + isstdcnt
                + isutcnt
            )
            if v1_size < 44 or v1_size + 44 > n:
                raise Error("tempo: truncated TZif v2/v3 second header")
            if (
                data[v1_size] != 84
                or data[v1_size + 1] != 90
                or data[v1_size + 2] != 105
                or data[v1_size + 3] != 102
            ):
                raise Error("tempo: invalid TZif v2/v3 second magic header")
            if data[v1_size + 4] != version:
                raise Error("tempo: mismatched TZif v2/v3 second version byte")
            isutcnt = Int(_be_u32(data, v1_size + 20))
            isstdcnt = Int(_be_u32(data, v1_size + 24))
            leapcnt = Int(_be_u32(data, v1_size + 28))
            timecnt = Int(_be_u32(data, v1_size + 32))
            typecnt = Int(_be_u32(data, v1_size + 36))
            charcnt = Int(_be_u32(data, v1_size + 40))
            block_start = v1_size + 44

            if (
                isutcnt > n
                or isstdcnt > n
                or leapcnt > n
                or timecnt > n
                or typecnt > n
                or charcnt > n
            ):
                raise Error(
                    "tempo: TZif v2/v3 header counts exceed payload length"
                )

        if typecnt == 0 or charcnt == 0:
            raise Error("tempo: TZif file declares zero local time types/chars")
        if isstdcnt != 0 and isstdcnt != typecnt:
            raise Error("tempo: TZif isstdcnt must be 0 or typecnt (RFC 8536)")
        if isutcnt != 0 and isutcnt != typecnt:
            raise Error("tempo: TZif isutcnt must be 0 or typecnt (RFC 8536)")

        var time_elem_size = 8 if use_64 else 4
        var leap_elem_size = 12 if use_64 else 8
        var trans_off = block_start
        var idx_off = trans_off + timecnt * time_elem_size
        var types_off = idx_off + timecnt
        var chars_off = types_off + typecnt * 6
        var leap_off = chars_off + charcnt
        var footer_off = (
            leap_off + leapcnt * leap_elem_size + isstdcnt + isutcnt
        )

        if footer_off < block_start or footer_off > n:
            raise Error("tempo: truncated TZif data block")

        var tz = TzifData()
        tz.transitions = List[Int64](capacity=timecnt)
        tz.type_indices = List[UInt8](capacity=timecnt)
        tz.types = List[_LocalTimeType](capacity=typecnt)

        var prev_t: Int64 = 0
        for i in range(timecnt):
            var t: Int64
            if use_64:
                t = _be_i64(data, trans_off + i * 8)
            else:
                t = Int64(_be_i32(data, trans_off + i * 4))
            if i > 0 and t <= prev_t:
                raise Error(
                    "tempo: TZif transitions must be strictly ascending (RFC"
                    " 8536)"
                )
            prev_t = t
            tz.transitions.append(t)
            var tidx = data[idx_off + i]
            if Int(tidx) >= typecnt:
                raise Error("tempo: TZif transition index out of bounds")
            tz.type_indices.append(tidx)

        # RFC 8536 §3.2: designation array MUST end with a NUL byte.
        if data[chars_off + charcnt - 1] != 0:
            raise Error(
                "tempo: TZif designation array must be NUL-terminated (RFC"
                " 8536 §3.2)"
            )

        for i in range(typecnt):
            var base = types_off + i * 6
            var utoff = _be_i32(data, base)
            if utoff < -86399 or utoff > 86399:
                raise Error(
                    "tempo: TZif utoff out of valid Offset range ±23:59:59"
                )
            var dst_byte = data[base + 4]
            if dst_byte > 1:
                raise Error("tempo: TZif isdst byte must be 0 or 1 (RFC 8536)")
            var is_dst = dst_byte == 1
            var desig = Int(data[base + 5])
            if desig >= charcnt:
                raise Error("tempo: TZif designation index out of bounds")
            var start = chars_off + desig
            var end = start
            while end < chars_off + charcnt and data[end] != 0:
                end += 1
            var abbrev = string_from_bytes(
                data.unsafe_ptr().unsafe_offset(start), end - start
            )
            tz.types.append(_LocalTimeType(utoff, is_dst, abbrev))
            tz._type_utoffs.append(utoff)

        tz.default_type_idx = 0
        for i in range(typecnt):
            if not tz.types[i].is_dst:
                tz.default_type_idx = i
                break

        # Populate direct transition -> utoff table (avoids 2-level chase).
        tz._trans_utoffs = List[Int32](capacity=timecnt)
        for i in range(timecnt):
            tz._trans_utoffs.append(tz._type_utoffs[Int(tz.type_indices[i])])

        # Build O(1) 256-entry direct table for 1970..2038 (2^23 s ≈ 97 days/bucket).
        # Each entry holds (split_t, utoff_before, utoff_after, packed_tidx) where
        # packed_tidx >= 0 encodes (tidx_before << 16) | tidx_after and -1 = fallback.
        if timecnt > 0:
            tz._fast_buckets = List[SIMD[DType.int64, 4]](capacity=256)
            var t_first = tz.transitions[0]
            var t_last = tz.transitions[timecnt - 1]
            var cur = 0
            for b in range(256):
                var lo_s = Int64(b) << 23
                var hi_s = Int64(b + 1) << 23
                if lo_s < t_first or hi_s > t_last:
                    tz._fast_buckets.append(SIMD[DType.int64, 4](0, 0, 0, -1))
                    continue
                while cur + 1 < timecnt and tz.transitions[cur + 1] <= lo_s:
                    cur += 1
                var hi_idx = cur
                while (
                    hi_idx + 1 < timecnt and tz.transitions[hi_idx + 1] < hi_s
                ):
                    hi_idx += 1
                if hi_idx == cur:
                    var u = Int64(tz._trans_utoffs[cur])
                    var ti = Int64(tz.type_indices[cur])
                    tz._fast_buckets.append(
                        SIMD[DType.int64, 4](hi_s, u, u, (ti << 16) | ti)
                    )
                elif hi_idx == cur + 1:
                    var ti0 = Int64(tz.type_indices[cur])
                    var ti1 = Int64(tz.type_indices[hi_idx])
                    tz._fast_buckets.append(
                        SIMD[DType.int64, 4](
                            tz.transitions[hi_idx],
                            Int64(tz._trans_utoffs[cur]),
                            Int64(tz._trans_utoffs[hi_idx]),
                            (ti0 << 16) | ti1,
                        )
                    )
                else:
                    tz._fast_buckets.append(SIMD[DType.int64, 4](0, 0, 0, -1))
            tz._has_fast_buckets = True

        if use_64 and footer_off + 2 <= n and data[footer_off] == 10:
            var fstart = footer_off + 1
            var fend = fstart
            while fend < n and data[fend] != 10:
                fend += 1
            if fend >= n or data[fend] != 10:
                raise Error(
                    "tempo: unterminated POSIX TZ footer in TZif (RFC 8536"
                    " §3.3)"
                )
            if fend > fstart:
                var footer_span = StringSpan(
                    unsafe_from_utf8=Span(
                        unsafe_ptr=data.unsafe_ptr().unsafe_offset(fstart),
                        length=fend - fstart,
                    )
                )
                tz.posix_rule = PosixTzRule.parse(footer_span)
                tz._build_posix_cache()

        return tz^

    @always_inline
    def _posix_in_dst(self, utc_secs: Int64) -> Bool:
        if self._has_posix_cache:
            var approx_local = utc_secs + Int64(self.posix_rule.std_offset)
            var off = UInt64(approx_local - self._posix_base_secs)
            if off < self._posix_span_secs:
                var idx = Int((off * 136) >> 32)
                if idx >= 64:
                    idx = 63
                var entry = self._posix_cache[idx]
                if approx_local >= entry[1]:
                    entry = self._posix_cache[idx + 1]
                elif approx_local < entry[0]:
                    entry = self._posix_cache[idx - 1]
                var s = entry[2]
                var e = entry[3]
                if s < e:
                    return utc_secs >= s and utc_secs < e
                return utc_secs >= s or utc_secs < e
        return self.posix_rule._in_dst(utc_secs)

    @always_inline
    def _posix_resolve_offset(self, utc_secs: Int64) -> Int32:
        if not self.posix_rule.has_dst:
            return self.posix_rule.std_offset
        return self.posix_rule.dst_offset if self._posix_in_dst(
            utc_secs
        ) else self.posix_rule.std_offset

    @always_inline
    def _posix_resolve(self, utc_secs: Int64) -> TzOffsetInfo:
        if not self.posix_rule.has_dst:
            return TzOffsetInfo(
                Offset._unchecked(self.posix_rule.std_offset),
                False,
                self.posix_rule.std_abbrev,
            )
        if self._posix_in_dst(utc_secs):
            return TzOffsetInfo(
                Offset._unchecked(self.posix_rule.dst_offset),
                True,
                self.posix_rule.dst_abbrev,
            )
        return TzOffsetInfo(
            Offset._unchecked(self.posix_rule.std_offset),
            False,
            self.posix_rule.std_abbrev,
        )

    @always_inline
    def _find_trans_idx(self, utc_secs: Int64) -> Int:
        var cnt = len(self.transitions)
        var lo = 0
        var hi = cnt - 1
        while lo + 1 < hi:
            var mid = lo + ((hi - lo) >> 1)
            if self.transitions[mid] <= utc_secs:
                lo = mid
            else:
                hi = mid
        return lo

    @always_inline
    def resolve_offset(self, utc_secs: Int64) -> Int32:
        """Return only the active UTC offset in seconds with zero `String` copies.
        """
        if self._has_fast_buckets and UInt64(utc_secs) < UInt64(256 << 23):
            var e = self._fast_buckets[Int(UInt64(utc_secs) >> 23)]
            if e[3] >= 0:
                return Int32(e[2] if utc_secs >= e[0] else e[1])

        if self._has_posix_cache and utc_secs >= self._posix_min_utc:
            var approx_local = utc_secs + Int64(self.posix_rule.std_offset)
            var off = UInt64(approx_local - self._posix_base_secs)
            if off < self._posix_span_secs:
                var idx = Int((off * 136) >> 32)
                if idx >= 64:
                    idx = 63
                var entry = self._posix_cache[idx]
                if approx_local >= entry[1]:
                    entry = self._posix_cache[idx + 1]
                elif approx_local < entry[0]:
                    entry = self._posix_cache[idx - 1]
                var s = entry[2]
                var e = entry[3]
                var in_dst = (utc_secs >= s and utc_secs < e) if s < e else (
                    utc_secs >= s or utc_secs < e
                )
                return (
                    self.posix_rule.dst_offset if in_dst else self.posix_rule.std_offset
                )

        var cnt = len(self.transitions)
        if cnt == 0:
            if self.posix_rule.valid:
                return self._posix_resolve_offset(utc_secs)
            return self._type_utoffs[self.default_type_idx]

        if utc_secs >= self.transitions[cnt - 1]:
            if self.posix_rule.valid:
                return self._posix_resolve_offset(utc_secs)
            return self._trans_utoffs[cnt - 1]

        if utc_secs < self.transitions[0]:
            return self._type_utoffs[self.default_type_idx]

        return self._trans_utoffs[self._find_trans_idx(utc_secs)]

    @always_inline
    def resolve(self, utc_secs: Int64) -> TzOffsetInfo:
        """Resolve UTC offset, DST status, and abbreviation at `utc_secs`.

        Uses O(1) direct bucket lookup for 1970..2038, O(1) cached POSIX TZ
        rule evaluation for 2038..2101, and O(log N) binary search otherwise.
        """
        if self._has_fast_buckets and UInt64(utc_secs) < UInt64(256 << 23):
            var e = self._fast_buckets[Int(UInt64(utc_secs) >> 23)]
            if e[3] >= 0:
                var tidx = Int(e[3] & 0xFFFF) if utc_secs >= e[0] else Int(
                    e[3] >> 16
                )
                return TzOffsetInfo(
                    Offset._unchecked(self.types[tidx].utoff),
                    self.types[tidx].is_dst,
                    self.types[tidx].abbrev,
                )

        var cnt = len(self.transitions)
        if cnt == 0:
            if self.posix_rule.valid:
                return self._posix_resolve(utc_secs)
            var t0_idx = self.default_type_idx
            return TzOffsetInfo(
                Offset._unchecked(self.types[t0_idx].utoff),
                self.types[t0_idx].is_dst,
                self.types[t0_idx].abbrev,
            )

        if utc_secs >= self.transitions[cnt - 1]:
            if self.posix_rule.valid:
                return self._posix_resolve(utc_secs)
            var idx = Int(self.type_indices[cnt - 1])
            return TzOffsetInfo(
                Offset._unchecked(self.types[idx].utoff),
                self.types[idx].is_dst,
                self.types[idx].abbrev,
            )

        if utc_secs < self.transitions[0]:
            var d_idx = self.default_type_idx
            return TzOffsetInfo(
                Offset._unchecked(self.types[d_idx].utoff),
                self.types[d_idx].is_dst,
                self.types[d_idx].abbrev,
            )

        var tidx = Int(self.type_indices[self._find_trans_idx(utc_secs)])
        return TzOffsetInfo(
            Offset._unchecked(self.types[tidx].utoff),
            self.types[tidx].is_dst,
            self.types[tidx].abbrev,
        )
