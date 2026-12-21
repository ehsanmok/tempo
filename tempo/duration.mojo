"""Signed nanosecond-resolution duration type for representing spans of time.

`Duration` stores a normalized `(secs: Int64, nsecs: Int32)` pair where
`0 <= nsecs < 1_000_000_000` and the exact span equals `secs + nsecs * 1e-9`.
This covers roughly +/-292 billion years at 1-nanosecond resolution with
branchless carry/borrow arithmetic and zero-allocation formatting.

Example:

```mojo
from tempo import Duration

var d = Duration.from_hours(2) + Duration.from_minutes(30)
print(d)                # "2h30m0s"
print(d.secs())         # 9000

var fast = Duration.from_millis(250)
print(fast)             # "250ms"
print(fast.micros())    # 250000
```
"""

from std.collections import Array, Optional
from std.hash import Hasher
from tempo._calendar import write_2digits
from tempo._platform import string_from_bytes

comptime _NANOS_PER_SEC: Int32 = 1_000_000_000
comptime _NANOS_PER_SEC_I64: Int64 = 1_000_000_000
comptime _MICROS_PER_SEC: Int64 = 1_000_000
comptime _MILLIS_PER_SEC: Int64 = 1_000
comptime _SECS_PER_MINUTE: Int64 = 60
comptime _SECS_PER_HOUR: Int64 = 3600
comptime _SECS_PER_DAY: Int64 = 86400
comptime _SECS_PER_WEEK: Int64 = 604800

comptime _MAX_MAG_NS: Int128 = (
    Int128(9_223_372_036_854_775_807) * Int128(1_000_000_000)
    + Int128(1_000_000_000)
)
comptime _MAX_MAG_NS_DIV10: Int128 = _MAX_MAG_NS // 10
comptime _UNIT_W_NS: Int128 = Int128(_SECS_PER_WEEK) * Int128(
    _NANOS_PER_SEC_I64
)
comptime _UNIT_D_NS: Int128 = Int128(_SECS_PER_DAY) * Int128(_NANOS_PER_SEC_I64)
comptime _UNIT_H_NS: Int128 = Int128(_SECS_PER_HOUR) * Int128(
    _NANOS_PER_SEC_I64
)
comptime _UNIT_M_NS: Int128 = Int128(_SECS_PER_MINUTE) * Int128(
    _NANOS_PER_SEC_I64
)
comptime _UNIT_S_NS: Int128 = Int128(_NANOS_PER_SEC_I64)
comptime _MAX_W: Int128 = _MAX_MAG_NS // _UNIT_W_NS
comptime _MAX_D: Int128 = _MAX_MAG_NS // _UNIT_D_NS
comptime _MAX_H: Int128 = _MAX_MAG_NS // _UNIT_H_NS
comptime _MAX_M: Int128 = _MAX_MAG_NS // _UNIT_M_NS
comptime _MAX_S: Int128 = _MAX_MAG_NS // _UNIT_S_NS
comptime _MAX_MS: Int128 = _MAX_MAG_NS // 1_000_000
comptime _MAX_US: Int128 = _MAX_MAG_NS // 1_000


@always_inline
def _write_u2[
    origin: MutOrigin
](ptr: Pointer[UInt8, origin], pos: Int, val: Int) -> Int:
    """Write unsigned integer in `[0, 99]` without temporary buffer."""
    if val < 10:
        ptr[unsafe_offset=pos] = UInt8(48 + val)
        return pos + 1
    write_2digits(ptr, pos, val)
    return pos + 2


@always_inline
def _write_uint[
    origin: MutOrigin
](ptr: Pointer[UInt8, origin], pos: Int, value: UInt64) -> Int:
    """Write base-10 unsigned integer at `ptr[pos..]` and return new position.
    """
    if value == 0:
        ptr[unsafe_offset=pos] = 48  # '0'
        return pos + 1
    var tmp = Array[UInt8, 24](uninitialized=True)
    var n = 0
    var v = value
    while v > 0:
        var q = v // 10
        tmp[n] = UInt8(48 + Int(v - q * 10))
        v = q
        n += 1
    var out = pos
    var i = n - 1
    while i >= 0:
        ptr[unsafe_offset=out] = tmp[i]
        out += 1
        i -= 1
    return out


@always_inline
def _write_frac_trimmed[
    origin: MutOrigin
](ptr: Pointer[UInt8, origin], pos: Int, nsecs: Int32) -> Int:
    """Write `.` + trimmed fractional digits for `nsecs` in `(0, 999_999_999]`.
    """
    var digits = Array[UInt8, 9](uninitialized=True)
    var v = Int(nsecs)
    var i = 8
    while i >= 0:
        var q = v // 10
        digits[i] = UInt8(48 + (v - q * 10))
        v = q
        i -= 1
    var end = 9
    while end > 1 and digits[end - 1] == 48:
        end -= 1
    ptr[unsafe_offset=pos] = 46  # '.'
    var out = pos + 1
    for j in range(end):
        ptr[unsafe_offset=out] = digits[j]
        out += 1
    return out


def _comptime_parse_duration[s: StringLiteral]() -> Duration:
    var res = Duration.try_parse(StringSpan(s))
    debug_assert(res.__bool__(), "tempo: invalid compile-time Duration literal")
    return res.value()


struct Duration(
    Comparable,
    Copyable,
    Defaultable,
    Equatable,
    Hashable,
    ImplicitlyCopyable,
    Movable,
    Writable,
):
    """A signed span of time with nanosecond resolution.

    Internally stored as a normalized `(secs: Int64, nsecs: Int32)` pair with
    `0 <= nsecs < 1_000_000_000` so that the exact value is
    `secs + nsecs * 10^-9` seconds.
    """

    var _secs: Int64
    var _nsecs: Int32

    @always_inline
    def __init__(out self):
        """Construct a zero duration."""
        self._secs = 0
        self._nsecs = 0

    @always_inline
    def __init__(out self, secs: Int64, nsecs: Int32 = 0):
        """Construct a Duration from seconds and optional nanoseconds.

        Normalizes `nsecs` into `[0, 999_999_999]`.

        Args:
            secs: Signed whole seconds.
            nsecs: Signed nanosecond adjustment (normalized automatically).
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
    def _from_normalized(secs: Int64, nsecs: Int32) -> Duration:
        """Fast internal constructor when `0 <= nsecs < 1_000_000_000` holds."""
        var d = Duration()
        d._secs = secs
        d._nsecs = nsecs
        return d

    # -------------------------------------------------------------------------
    # Factory methods
    # -------------------------------------------------------------------------

    @staticmethod
    @always_inline
    def zero() -> Duration:
        """Return a zero-length duration."""
        return Duration()

    @staticmethod
    @always_inline
    def from_nanos(n: Int64) -> Duration:
        """Construct a Duration from signed nanoseconds."""
        var q = n // _NANOS_PER_SEC_I64
        var r = n - q * _NANOS_PER_SEC_I64
        if r < 0:
            q -= 1
            r += _NANOS_PER_SEC_I64
        return Duration._from_normalized(q, Int32(r))

    @staticmethod
    @always_inline
    def from_micros(n: Int64) -> Duration:
        """Construct a Duration from signed microseconds."""
        var q = n // _MICROS_PER_SEC
        var r = n - q * _MICROS_PER_SEC
        if r < 0:
            q -= 1
            r += _MICROS_PER_SEC
        return Duration._from_normalized(q, Int32(r * 1_000))

    @staticmethod
    @always_inline
    def from_millis(n: Int64) -> Duration:
        """Construct a Duration from signed milliseconds."""
        var q = n // _MILLIS_PER_SEC
        var r = n - q * _MILLIS_PER_SEC
        if r < 0:
            q -= 1
            r += _MILLIS_PER_SEC
        return Duration._from_normalized(q, Int32(r * 1_000_000))

    @staticmethod
    @always_inline
    def from_secs(n: Int64) -> Duration:
        """Construct a Duration from signed whole seconds."""
        return Duration._from_normalized(n, 0)

    @staticmethod
    @always_inline
    def from_minutes(n: Int64) -> Duration:
        """Construct a Duration from signed minutes."""
        return Duration._from_normalized(n * _SECS_PER_MINUTE, 0)

    @staticmethod
    @always_inline
    def from_hours(n: Int64) -> Duration:
        """Construct a Duration from signed hours."""
        return Duration._from_normalized(n * _SECS_PER_HOUR, 0)

    @staticmethod
    @always_inline
    def from_days(n: Int64) -> Duration:
        """Construct a Duration from signed 24-hour days."""
        return Duration._from_normalized(n * _SECS_PER_DAY, 0)

    @staticmethod
    @always_inline
    def from_weeks(n: Int64) -> Duration:
        """Construct a Duration from signed 7-day weeks."""
        return Duration._from_normalized(n * _SECS_PER_WEEK, 0)

    @staticmethod
    @always_inline
    def from_secs_f64(secs: Float64) -> Duration:
        """Construct a Duration from floating-point seconds (rounded to nearest ns).
        """
        var whole = Int64(secs)
        var frac = secs - Float64(whole)
        var nsecs: Int64
        if frac >= 0.0:
            nsecs = Int64(frac * 1_000_000_000.0 + 0.5)
        else:
            nsecs = Int64(frac * 1_000_000_000.0 - 0.5)
        return Duration(whole, Int32(nsecs))

    # -------------------------------------------------------------------------
    # Parsing
    # -------------------------------------------------------------------------

    @staticmethod
    @always_inline
    def parse(s: StringSpan) raises -> Duration:
        """Parse a compact human-readable duration string.

        Accepts optional leading `+` or `-` followed by one or more
        `<number><unit>` components where `<unit>` is one of:
        `w` (weeks), `d` (days), `h` (hours), `m` (minutes), `s` (seconds),
        `ms` (milliseconds), `us` / `µs` (microseconds), `ns` (nanoseconds).
        Fractional decimal numbers are supported (e.g. `"1.5h"`, `"2m30.5s"`).
        """
        var b = s.as_bytes()
        var n = len(b)
        if n == 0:
            return Duration._parse_duration_slow(s)

        var ptr = b.unsafe_ptr()
        var first = ptr[unsafe_offset=0]
        var neg = first == 45
        var i = 1 if (neg or first == 43) else 0

        if i >= n or n > 18:
            return Duration._parse_duration_slow(s)

        # Fast Int64 path for compact strings (<= 18 bytes -> zero overflow checks
        # needed inside loops; handles "2h30m45s", "500ms", "1d12h30m45s", etc.).
        var fast_secs: Int64 = 0
        var fast_ns: Int64 = 0
        while i < n:
            var d0 = ptr[unsafe_offset=i] - 48
            if d0 > 9:
                return Duration._parse_duration_slow(s)
            var d_start = i
            var val = Int64(d0)
            i += 1
            if i < n:
                var d1 = ptr[unsafe_offset=i] - 48
                if d1 <= 9:
                    val = val * 10 + Int64(d1)
                    i += 1
                    while i < n:
                        var d = ptr[unsafe_offset=i] - 48
                        if d > 9:
                            break
                        val = val * 10 + Int64(d)
                        i += 1
            if i - d_start > 9 or i >= n:
                return Duration._parse_duration_slow(s)
            var u0 = ptr[unsafe_offset=i]
            if u0 == 104:  # 'h'
                fast_secs += val * 3600
                i += 1
            elif u0 == 109:  # 'm' or 'ms'
                if i + 1 < n and ptr[unsafe_offset=i + 1] == 115:
                    fast_ns += val * 1_000_000
                    i += 2
                else:
                    fast_secs += val * 60
                    i += 1
            elif u0 == 115:  # 's'
                fast_secs += val
                i += 1
            elif u0 == 100:  # 'd'
                fast_secs += val * 86400
                i += 1
            elif u0 == 119:  # 'w'
                fast_secs += val * 604800
                i += 1
            elif (
                u0 == 117 and i + 1 < n and ptr[unsafe_offset=i + 1] == 115
            ):  # 'us'
                fast_ns += val * 1_000
                i += 2
            elif (
                u0 == 110 and i + 1 < n and ptr[unsafe_offset=i + 1] == 115
            ):  # 'ns'
                fast_ns += val
                i += 2
            else:
                return Duration._parse_duration_slow(s)

        if fast_ns == 0:
            if neg:
                return Duration._from_normalized(-fast_secs, 0)
            return Duration._from_normalized(fast_secs, 0)
        var u_ns = UInt64(fast_ns)
        var carry = Int64(u_ns // 1_000_000_000)
        var rem_ns = Int32(u_ns - UInt64(carry) * 1_000_000_000)
        var out = Duration._from_normalized(fast_secs + carry, rem_ns)
        if neg:
            return -out
        return out

    @staticmethod
    @no_inline
    def _parse_duration_slow(s: StringSpan) raises -> Duration:
        """Exact `Int128` path for fractional durations, UTF-8 `µs`, overflow & errors.
        """
        var b = s.as_bytes()
        var n = len(b)
        if n == 0:
            raise Error("tempo: empty duration string")

        var i = 0
        var neg = False
        if b[0] == 45:  # '-'
            neg = True
            i = 1
        elif b[0] == 43:  # '+'
            i = 1

        if i >= n:
            raise Error("tempo: duration missing value: " + String(s))

        var total_ns: Int128 = 0
        var any_part = False

        while i < n:
            var int_start = i
            var int_val: Int128 = 0
            while i < n and b[i] >= 48 and b[i] <= 57:
                var digit = Int128(Int(b[i]) - 48)
                if (
                    int_val >= _MAX_MAG_NS_DIV10
                    and int_val > (_MAX_MAG_NS - digit) // 10
                ):
                    raise Error("tempo: duration overflow: " + String(s))
                int_val = int_val * 10 + digit
                i += 1
            var has_int = i > int_start

            var frac_val: Int128 = 0
            var frac_scale: Int128 = 1
            var has_frac = False
            if i < n and b[i] == 46:  # '.'
                i += 1
                var frac_start = i
                var frac_digits = 0
                while i < n and b[i] >= 48 and b[i] <= 57:
                    if frac_digits < 12:
                        frac_val = frac_val * 10 + Int128(Int(b[i]) - 48)
                        frac_scale *= 10
                        frac_digits += 1
                    i += 1
                has_frac = i > frac_start
                if not has_frac:
                    raise Error(
                        "tempo: trailing decimal point in duration: "
                        + String(s)
                    )

            if not has_int and not has_frac:
                raise Error("tempo: expected number in duration: " + String(s))

            if i >= n:
                raise Error("tempo: missing unit in duration: " + String(s))

            var unit_ns: Int128
            var max_unit: Int128
            var c0 = b[i]
            if c0 == 119:  # 'w'
                unit_ns = _UNIT_W_NS
                max_unit = _MAX_W
                i += 1
            elif c0 == 100:  # 'd'
                unit_ns = _UNIT_D_NS
                max_unit = _MAX_D
                i += 1
            elif c0 == 104:  # 'h'
                unit_ns = _UNIT_H_NS
                max_unit = _MAX_H
                i += 1
            elif c0 == 109:  # 'm' or 'ms'
                if i + 1 < n and b[i + 1] == 115:  # 'ms'
                    unit_ns = 1_000_000
                    max_unit = _MAX_MS
                    i += 2
                else:
                    unit_ns = _UNIT_M_NS
                    max_unit = _MAX_M
                    i += 1
            elif c0 == 115:  # 's'
                unit_ns = _UNIT_S_NS
                max_unit = _MAX_S
                i += 1
            elif c0 == 117 and i + 1 < n and b[i + 1] == 115:  # 'us'
                unit_ns = 1_000
                max_unit = _MAX_US
                i += 2
            elif (
                c0 == 0xC2
                and i + 2 < n
                and b[i + 1] == 0xB5
                and b[i + 2] == 115
            ):  # UTF-8 'µs'
                unit_ns = 1_000
                max_unit = _MAX_US
                i += 3
            elif c0 == 110 and i + 1 < n and b[i + 1] == 115:  # 'ns'
                unit_ns = 1
                max_unit = _MAX_MAG_NS
                i += 2
            else:
                raise Error("tempo: unknown duration unit in: " + String(s))

            if int_val > max_unit:
                raise Error("tempo: duration overflow: " + String(s))
            var part_ns = int_val * unit_ns
            if has_frac:
                var frac_ns = (frac_val * unit_ns) // frac_scale
                if part_ns > _MAX_MAG_NS - frac_ns:
                    raise Error("tempo: duration overflow: " + String(s))
                part_ns += frac_ns
            if total_ns > _MAX_MAG_NS - part_ns:
                raise Error("tempo: duration overflow: " + String(s))
            total_ns += part_ns
            any_part = True

        if not any_part:
            raise Error("tempo: invalid duration string: " + String(s))

        if neg:
            total_ns = -total_ns
        return Duration._from_total_nanos_checked(total_ns, s)

    @staticmethod
    def try_parse(s: StringSpan) -> Optional[Duration]:
        """Parse a compact duration string, returning `None` on invalid input.
        """
        try:
            return Duration.parse(s)
        except:
            return None

    @staticmethod
    def parse_comptime[s: StringLiteral]() -> Duration:
        """Parse a compact duration string at compile time with zero runtime cost.
        """
        comptime result = _comptime_parse_duration[s]()
        return result

    @staticmethod
    def parse_iso8601(s: StringSpan) raises -> Duration:
        """Parse an ISO 8601 duration string (e.g. `"P1DT2H30M45.5S"`, `"-PT15M"`).

        Supports weeks (`W`), days (`D`), and time designator `T` with hours
        (`H`), minutes (`M`), and seconds (`S`, including fractional seconds).
        Calendar-varying years (`Y`) and months (`M` before `T`) are rejected
        because `Duration` represents an exact physical span of time.
        """
        var b = s.as_bytes()
        var n = len(b)
        if n < 2:
            raise Error("tempo: ISO 8601 duration too short: " + String(s))

        var i = 0
        var neg = False
        if b[0] == 45:  # '-'
            neg = True
            i = 1
        elif b[0] == 43:  # '+'
            i = 1

        if i >= n or (b[i] != 80 and b[i] != 112):  # 'P' / 'p'
            raise Error(
                "tempo: ISO 8601 duration must start with 'P': " + String(s)
            )
        i += 1
        if i >= n:
            raise Error("tempo: empty ISO 8601 duration: " + String(s))

        var in_time = False
        var total_ns: Int128 = 0
        var any_part = False
        comptime _MAX_MAG_NS: Int128 = (
            Int128(9_223_372_036_854_775_807) * Int128(1_000_000_000)
            + Int128(1_000_000_000)
        )

        while i < n:
            if b[i] == 84 or b[i] == 116:  # 'T' / 't'
                if in_time:
                    raise Error(
                        "tempo: duplicate 'T' in ISO 8601 duration: "
                        + String(s)
                    )
                in_time = True
                i += 1
                if i >= n:
                    raise Error(
                        "tempo: trailing 'T' in ISO 8601 duration: " + String(s)
                    )
                continue

            var num_start = i
            var val: Int128 = 0
            while i < n and b[i] >= 48 and b[i] <= 57:
                var digit = Int128(Int(b[i]) - 48)
                if val > (_MAX_MAG_NS - digit) // 10:
                    raise Error(
                        "tempo: ISO 8601 duration overflow: " + String(s)
                    )
                val = val * 10 + digit
                i += 1
            if i == num_start:
                raise Error(
                    "tempo: expected number in ISO 8601 duration: " + String(s)
                )

            var frac_val: Int128 = 0
            var frac_scale: Int128 = 1
            var has_frac = False
            if i < n and (b[i] == 46 or b[i] == 44):  # '.' or ','
                i += 1
                var fstart = i
                var fdigits = 0
                while i < n and b[i] >= 48 and b[i] <= 57:
                    if fdigits < 9:
                        frac_val = frac_val * 10 + Int128(Int(b[i]) - 48)
                        frac_scale *= 10
                        fdigits += 1
                    i += 1
                if i == fstart:
                    raise Error(
                        "tempo: invalid fraction in ISO 8601 duration: "
                        + String(s)
                    )
                has_frac = True

            if i >= n:
                raise Error(
                    "tempo: missing designator in ISO 8601 duration: "
                    + String(s)
                )

            var d = b[i]
            if d >= 97 and d <= 122:
                d -= 32
            i += 1

            var unit_ns: Int128
            if not in_time:
                if d == 87:  # 'W'
                    unit_ns = Int128(_SECS_PER_WEEK) * Int128(
                        _NANOS_PER_SEC_I64
                    )
                elif d == 68:  # 'D'
                    unit_ns = Int128(_SECS_PER_DAY) * Int128(_NANOS_PER_SEC_I64)
                else:
                    raise Error(
                        "tempo: unsupported date designator in exact Duration"
                        " (only W/D allowed): "
                        + String(s)
                    )
            else:
                if d == 72:  # 'H'
                    unit_ns = Int128(_SECS_PER_HOUR) * Int128(
                        _NANOS_PER_SEC_I64
                    )
                elif d == 77:  # 'M'
                    unit_ns = Int128(_SECS_PER_MINUTE) * Int128(
                        _NANOS_PER_SEC_I64
                    )
                elif d == 83:  # 'S'
                    unit_ns = Int128(_NANOS_PER_SEC_I64)
                else:
                    raise Error(
                        "tempo: invalid time designator in ISO 8601 duration: "
                        + String(s)
                    )

            if val > _MAX_MAG_NS // unit_ns:
                raise Error("tempo: ISO 8601 duration overflow: " + String(s))
            var part_ns = val * unit_ns
            if has_frac:
                var frac_ns = (frac_val * unit_ns) // frac_scale
                if part_ns > _MAX_MAG_NS - frac_ns:
                    raise Error(
                        "tempo: ISO 8601 duration overflow: " + String(s)
                    )
                part_ns += frac_ns
            if total_ns > _MAX_MAG_NS - part_ns:
                raise Error("tempo: ISO 8601 duration overflow: " + String(s))
            total_ns += part_ns
            any_part = True

        if not any_part:
            raise Error("tempo: empty ISO 8601 duration: " + String(s))

        if neg:
            total_ns = -total_ns
        return Duration._from_total_nanos_checked(total_ns, s)

    @staticmethod
    def _from_total_nanos_checked(
        total_ns: Int128, s: StringSpan
    ) raises -> Duration:
        var denom = Int128(_NANOS_PER_SEC_I64)
        var q = total_ns // denom
        var r = total_ns - q * denom
        if r < 0:
            q -= 1
            r += denom
        comptime _I64_MIN_128 = Int128(-9_223_372_036_854_775_807) - Int128(1)
        comptime _I64_MAX_128 = Int128(9_223_372_036_854_775_807)
        if q < _I64_MIN_128 or q > _I64_MAX_128:
            raise Error("tempo: duration seconds overflow Int64: " + String(s))
        return Duration._from_normalized(Int64(q), Int32(r))

    @staticmethod
    @always_inline
    def _from_total_nanos(total_ns: Int128) -> Duration:
        var denom = Int128(_NANOS_PER_SEC_I64)
        var q = total_ns // denom
        var r = total_ns - q * denom
        if r < 0:
            q -= 1
            r += denom
        return Duration._from_normalized(Int64(q), Int32(r))

    @always_inline
    def _to_total_nanos(self) -> Int128:
        return Int128(self._secs) * Int128(_NANOS_PER_SEC_I64) + Int128(
            self._nsecs
        )

    # -------------------------------------------------------------------------
    # Accessors
    # -------------------------------------------------------------------------

    @always_inline
    def is_zero(self) -> Bool:
        """Return True if this duration is exactly zero."""
        return self._secs == 0 and self._nsecs == 0

    @always_inline
    def is_negative(self) -> Bool:
        """Return True if this duration is strictly less than zero."""
        return self._secs < 0

    @always_inline
    def is_positive(self) -> Bool:
        """Return True if this duration is strictly greater than zero."""
        return self._secs > 0 or (self._secs == 0 and self._nsecs > 0)

    @always_inline
    def raw_secs(self) -> Int64:
        """Return the normalized floor seconds field (internal invariant)."""
        return self._secs

    @always_inline
    def raw_nsecs(self) -> Int32:
        """Return the normalized non-negative nanoseconds field `[0, 999_999_999]`.
        """
        return self._nsecs

    @always_inline
    def secs(self) -> Int64:
        """Return total duration in whole seconds (truncated toward zero, signed).
        """
        if self._secs < 0 and self._nsecs > 0:
            return self._secs + 1
        return self._secs

    @always_inline
    def millis(self) -> Int64:
        """Return total duration in whole milliseconds (truncated toward zero, signed).
        """
        if self._secs < 0 and self._nsecs > 0:
            var s = self._secs + 1
            var ns_mag = Int64(_NANOS_PER_SEC - self._nsecs)
            return s * _MILLIS_PER_SEC - (ns_mag // 1_000_000)
        return self._secs * _MILLIS_PER_SEC + Int64(self._nsecs) // 1_000_000

    @always_inline
    def micros(self) -> Int64:
        """Return total duration in whole microseconds (truncated toward zero, signed).
        """
        if self._secs < 0 and self._nsecs > 0:
            var s = self._secs + 1
            var ns_mag = Int64(_NANOS_PER_SEC - self._nsecs)
            return s * _MICROS_PER_SEC - (ns_mag // 1_000)
        return self._secs * _MICROS_PER_SEC + Int64(self._nsecs) // 1_000

    @always_inline
    def nanos(self) -> Int64:
        """Return total duration in signed nanoseconds (fits +/-292 years)."""
        return self._secs * _NANOS_PER_SEC_I64 + Int64(self._nsecs)

    @always_inline
    def subsec_nanos(self) -> Int32:
        """Return signed sub-second nanoseconds in `[-999_999_999, 999_999_999]`.

        Satisfies `self.secs() * 1_000_000_000 + Int64(self.subsec_nanos()) == self.nanos()`.
        """
        if self._secs < 0 and self._nsecs > 0:
            return self._nsecs - _NANOS_PER_SEC
        return self._nsecs

    @always_inline
    def subsec_micros(self) -> Int32:
        """Return signed sub-second microseconds in `[-999_999, 999_999]` (truncated toward zero).
        """
        var ns = self.subsec_nanos()
        if ns < 0:
            return -((-ns) // 1_000)
        return ns // 1_000

    @always_inline
    def subsec_millis(self) -> Int32:
        """Return signed sub-second milliseconds in `[-999, 999]` (truncated toward zero).
        """
        var ns = self.subsec_nanos()
        if ns < 0:
            return -((-ns) // 1_000_000)
        return ns // 1_000_000

    @always_inline
    def secs_f64(self) -> Float64:
        """Return the duration as floating-point seconds."""
        return Float64(self._secs) + Float64(self._nsecs) * 1e-9

    @always_inline
    def minutes(self) -> Int64:
        """Return total duration in whole minutes (truncated toward zero, signed).
        """
        var s = self.secs()
        if s >= 0:
            return s // _SECS_PER_MINUTE
        return Int64(-((-Int128(s)) // Int128(_SECS_PER_MINUTE)))

    @always_inline
    def hours(self) -> Int64:
        """Return total duration in whole hours (truncated toward zero, signed).
        """
        var s = self.secs()
        if s >= 0:
            return s // _SECS_PER_HOUR
        return Int64(-((-Int128(s)) // Int128(_SECS_PER_HOUR)))

    @always_inline
    def days(self) -> Int64:
        """Return total duration in whole 24-hour days (truncated toward zero, signed).
        """
        var s = self.secs()
        if s >= 0:
            return s // _SECS_PER_DAY
        return Int64(-((-Int128(s)) // Int128(_SECS_PER_DAY)))

    @always_inline
    def abs(self) -> Duration:
        """Return the non-negative magnitude of this duration."""
        if self._secs < 0:
            return -self
        return self

    # -------------------------------------------------------------------------
    # Arithmetic
    # -------------------------------------------------------------------------

    @always_inline
    def __add__(self, other: Duration) -> Duration:
        """Add two durations with branchless nanosecond carry."""
        var ns = self._nsecs + other._nsecs
        var carry = Int32(ns >= _NANOS_PER_SEC)
        return Duration._from_normalized(
            self._secs + other._secs + Int64(carry),
            ns - carry * _NANOS_PER_SEC,
        )

    @always_inline
    def __sub__(self, other: Duration) -> Duration:
        """Subtract `other` from `self` with branchless nanosecond borrow."""
        var ns = self._nsecs - other._nsecs
        var borrow = Int32(ns < 0)
        return Duration._from_normalized(
            self._secs - other._secs - Int64(borrow),
            ns + borrow * _NANOS_PER_SEC,
        )

    @always_inline
    def __neg__(self) -> Duration:
        """Negate the duration, preserving the normalized invariant."""
        if self._nsecs == 0:
            return Duration._from_normalized(-self._secs, 0)
        return Duration._from_normalized(
            -self._secs - 1, _NANOS_PER_SEC - self._nsecs
        )

    @always_inline
    def __mul__(self, factor: Int64) -> Duration:
        """Scale this duration by an integer factor."""
        return Duration._from_total_nanos(
            self._to_total_nanos() * Int128(factor)
        )

    @always_inline
    def __floordiv__(self, divisor: Int64) -> Duration:
        """Divide this duration by a non-zero integer divisor (truncated toward zero).
        """
        var total = self._to_total_nanos()
        var div = Int128(divisor)
        var neg = (total < 0) ^ (div < 0)
        var a = -total if total < 0 else total
        var b = -div if div < 0 else div
        var q = a // b
        return Duration._from_total_nanos(-q if neg else q)

    @always_inline
    def __iadd__(mut self, other: Duration):
        """In-place duration addition."""
        self = self + other

    @always_inline
    def __isub__(mut self, other: Duration):
        """In-place duration subtraction."""
        self = self - other

    # -------------------------------------------------------------------------
    # Comparison & Hashing
    # -------------------------------------------------------------------------

    @always_inline
    def __eq__(self, other: Duration) -> Bool:
        return self._secs == other._secs and self._nsecs == other._nsecs

    @always_inline
    def __ne__(self, other: Duration) -> Bool:
        return self._secs != other._secs or self._nsecs != other._nsecs

    @always_inline
    def __lt__(self, other: Duration) -> Bool:
        if self._secs != other._secs:
            return self._secs < other._secs
        return self._nsecs < other._nsecs

    @always_inline
    def __le__(self, other: Duration) -> Bool:
        if self._secs != other._secs:
            return self._secs < other._secs
        return self._nsecs <= other._nsecs

    @always_inline
    def __gt__(self, other: Duration) -> Bool:
        if self._secs != other._secs:
            return self._secs > other._secs
        return self._nsecs > other._nsecs

    @always_inline
    def __ge__(self, other: Duration) -> Bool:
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

    # -------------------------------------------------------------------------
    # Formatting
    # -------------------------------------------------------------------------

    @always_inline
    def format_into[
        origin: MutOrigin
    ](self, mut buf: Span[UInt8, origin]) -> Int:
        """Write compact human-readable representation into caller buffer `buf`.

        Requires `len(buf) >= 48`. Returns the number of bytes written with
        zero heap allocations.
        """
        var ptr = buf.unsafe_ptr()
        var pos = 0
        var mag = self
        if self._secs < 0:
            ptr[unsafe_offset=pos] = 45  # '-'
            pos += 1
            mag = -self

        var total_secs = UInt64(mag._secs)
        var ns = mag._nsecs

        # Pure sub-second durations use ms / us / ns directly (Go-style readable).
        if total_secs == 0 and ns > 0:
            if ns >= 1_000_000:
                var ms = ns // 1_000_000
                var rem = ns - ms * 1_000_000
                pos = _write_uint(ptr, pos, UInt64(ms))
                if rem > 0:
                    pos = _write_frac_trimmed(ptr, pos, rem * 1_000)
                ptr[unsafe_offset=pos] = 109  # 'm'
                ptr[unsafe_offset=pos + 1] = 115  # 's'
                return pos + 2
            if ns >= 1_000:
                var us = ns // 1_000
                var rem = ns - us * 1_000
                pos = _write_uint(ptr, pos, UInt64(us))
                if rem > 0:
                    pos = _write_frac_trimmed(ptr, pos, rem * 1_000_000)
                ptr[unsafe_offset=pos] = 117  # 'u'
                ptr[unsafe_offset=pos + 1] = 115  # 's'
                return pos + 2
            pos = _write_uint(ptr, pos, UInt64(ns))
            ptr[unsafe_offset=pos] = 110  # 'n'
            ptr[unsafe_offset=pos + 1] = 115  # 's'
            return pos + 2

        if total_secs < 86400:
            var rem32 = UInt32(total_secs)
            var h = rem32 // 3600
            rem32 = rem32 - h * 3600
            var m = rem32 // 60
            var s = rem32 - m * 60
            if h > 0:
                pos = _write_u2(ptr, pos, Int(h))
                ptr[unsafe_offset=pos] = 104  # 'h'
                pos += 1
            if m > 0 or h > 0:
                pos = _write_u2(ptr, pos, Int(m))
                ptr[unsafe_offset=pos] = 109  # 'm'
                pos += 1
            pos = _write_u2(ptr, pos, Int(s))
            if ns > 0:
                pos = _write_frac_trimmed(ptr, pos, ns)
            ptr[unsafe_offset=pos] = 115  # 's'
            return pos + 1

        var d = total_secs // 86400
        var rem = UInt32(total_secs - d * 86400)
        var h = rem // 3600
        rem = rem - h * 3600
        var m = rem // 60
        var s = rem - m * 60

        pos = _write_uint(ptr, pos, d)
        ptr[unsafe_offset=pos] = 100  # 'd'
        pos += 1
        pos = _write_u2(ptr, pos, Int(h))
        ptr[unsafe_offset=pos] = 104  # 'h'
        pos += 1
        pos = _write_u2(ptr, pos, Int(m))
        ptr[unsafe_offset=pos] = 109  # 'm'
        pos += 1
        pos = _write_u2(ptr, pos, Int(s))
        if ns > 0:
            pos = _write_frac_trimmed(ptr, pos, ns)
        ptr[unsafe_offset=pos] = 115  # 's'
        return pos + 1

    @always_inline
    def __str__(self) -> String:
        """Format directly into an inline SSO `String` with zero heap allocs for <= 23B.
        """
        if self._secs >= 0 and self._secs < 86400 and self._nsecs == 0:
            var rem32 = UInt32(self._secs)
            var h = Int(rem32 // 3600)
            rem32 = rem32 - UInt32(h) * 3600
            var m = Int(rem32 // 60)
            var s = Int(rem32 - UInt32(m) * 60)
            var total_len = (2 if s >= 10 else 1) + 1
            if h > 0:
                total_len += (
                    (2 if h >= 10 else 1) + 1 + (2 if m >= 10 else 1) + 1
                )
            elif m > 0:
                total_len += (2 if m >= 10 else 1) + 1
            var out = String(unsafe_uninit_length=total_len)
            var ptr = out.unsafe_ptr_mut()
            var pos = 0
            if h > 0:
                pos = _write_u2(ptr, pos, h)
                ptr[unsafe_offset=pos] = 104  # 'h'
                pos += 1
                pos = _write_u2(ptr, pos, m)
                ptr[unsafe_offset=pos] = 109  # 'm'
                pos += 1
            elif m > 0:
                pos = _write_u2(ptr, pos, m)
                ptr[unsafe_offset=pos] = 109  # 'm'
                pos += 1
            pos = _write_u2(ptr, pos, s)
            ptr[unsafe_offset=pos] = 115  # 's'
            return out^
        return self._str_slow()

    @no_inline
    def _str_slow(self) -> String:
        var buf = Array[UInt8, 64](uninitialized=True)
        var span = Span(buf)
        var n = self.format_into(span)
        return string_from_bytes(buf.unsafe_ptr(), n)

    def write_to[W: Writer](self, mut writer: W):
        """Write a compact human-readable representation with zero heap allocations.

        Examples: `"0s"`, `"45s"`, `"500ms"`, `"250us"`, `"42ns"`,
        `"5m0s"`, `"1h30m0s"`, `"2d3h0m0s"`, `"1.5s"`, `"-1h0m0s"`.
        """
        var buf = Array[UInt8, 64](uninitialized=True)
        var span = Span(buf)
        var n = self.format_into(span)
        writer.write(
            StringSpan(
                unsafe_from_utf8=Span(unsafe_ptr=buf.unsafe_ptr(), length=n)
            )
        )

    def format_iso8601(self) -> String:
        """Format as an ISO 8601 duration string (e.g. `"P1DT2H30M"`, `"PT0S"`).
        """
        var buf = Array[UInt8, 64](uninitialized=True)
        var ptr = buf.unsafe_ptr()
        var pos = 0
        var mag = self
        if self._secs < 0:
            ptr[unsafe_offset=pos] = 45  # '-'
            pos += 1
            mag = -self

        ptr[unsafe_offset=pos] = 80  # 'P'
        pos += 1

        var total_secs = UInt64(mag._secs)
        var ns = mag._nsecs
        if total_secs == 0 and ns == 0:
            ptr[unsafe_offset=pos] = 84  # 'T'
            ptr[unsafe_offset=pos + 1] = 48  # '0'
            ptr[unsafe_offset=pos + 2] = 83  # 'S'
            return string_from_bytes(ptr, pos + 3)

        var d = total_secs // 86400
        var rem = total_secs - d * 86400
        var h = rem // 3600
        rem = rem - h * 3600
        var m = rem // 60
        var s = rem - m * 60

        if d > 0:
            pos = _write_uint(ptr, pos, d)
            ptr[unsafe_offset=pos] = 68  # 'D'
            pos += 1

        if h > 0 or m > 0 or s > 0 or ns > 0:
            ptr[unsafe_offset=pos] = 84  # 'T'
            pos += 1
            if h > 0:
                pos = _write_uint(ptr, pos, h)
                ptr[unsafe_offset=pos] = 72  # 'H'
                pos += 1
            if m > 0:
                pos = _write_uint(ptr, pos, m)
                ptr[unsafe_offset=pos] = 77  # 'M'
                pos += 1
            if s > 0 or ns > 0:
                pos = _write_uint(ptr, pos, s)
                if ns > 0:
                    pos = _write_frac_trimmed(ptr, pos, ns)
                ptr[unsafe_offset=pos] = 83  # 'S'
                pos += 1

        return string_from_bytes(ptr, pos)
