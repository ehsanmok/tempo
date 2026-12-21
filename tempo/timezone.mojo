"""IANA / POSIX `TimeZone` and timezone-aware `ZonedDateTime` (RFC 9557 IXDTF).

`TimeZone` provides:
- Zero-allocation inline fast paths for `TimeZone.utc()` and `TimeZone.fixed()`
  (< 1 ns offset resolution).
- Pure-Mojo IANA zone loading (`TimeZone.load("America/New_York")`) directly
  from POSIX `/usr/share/zoneinfo` (or `$TZDIR` / macOS `/var/db/timezone/zoneinfo`)
  with path-traversal rejection.
- System local zone detection (`TimeZone.local()`) honoring `$TZ` and
  `/etc/localtime`.

`ZonedDateTime` pairs an exact UTC `Timestamp` with a `TimeZone`, resolved
`Offset`, and civil `DateTime`, cleanly handling DST spring-forward gaps and
fall-back folds via `Disambiguation` and supporting RFC 9557 IXDTF round-trips
(`"2026-07-04T12:00:00-04:00[America/New_York]"`).
"""

from std.collections import Array, Optional
from std.hash import Hasher
from std.memory import ArcPointer
from tempo._codec import (
    format_iso8601_buf,
    parse_rfc3339_checked,
    strftime_format,
)
from tempo._platform import (
    get_env,
    read_file_bytes,
    readlink_path,
    string_from_bytes,
)
from tempo.civil import Date, DateTime, Time, Weekday
from tempo.duration import Duration
from tempo.offset import Offset
from tempo.timestamp import Timestamp
from tempo.tzif import PosixTzRule, TzOffsetInfo, TzifData


# =============================================================================
# Disambiguation for DST gaps and folds
# =============================================================================


struct Disambiguation(Copyable, Equatable, ImplicitlyCopyable, Movable):
    """Policy for resolving ambiguous (fold) or nonexistent (gap) local times.
    """

    var _value: UInt8

    comptime COMPATIBLE = Disambiguation._unchecked(0)
    """Earlier offset for folds (fall-back), push forward by gap for spring-forward (RFC 5545 / Temporal default)."""
    comptime EARLIER = Disambiguation._unchecked(1)
    """Earlier offset for folds; pull backward across spring-forward gaps."""
    comptime LATER = Disambiguation._unchecked(2)
    """Later offset for folds; push forward across spring-forward gaps."""
    comptime REJECT = Disambiguation._unchecked(3)
    """Raise a descriptive `Error` on any DST fold or gap."""

    @always_inline
    def __init__(out self):
        self._value = 0

    @staticmethod
    @always_inline
    def _unchecked(v: UInt8) -> Disambiguation:
        var d = Disambiguation()
        d._value = v
        return d

    @always_inline
    def __eq__(self, other: Disambiguation) -> Bool:
        return self._value == other._value

    @always_inline
    def __ne__(self, other: Disambiguation) -> Bool:
        return self._value != other._value


# =============================================================================
# Zone name validation & system discovery helpers
# =============================================================================


def _validate_iana_name(name: StringSpan) raises:
    """Reject empty names, traversal (`..`, `.`), non-IANA chars, and bad slashes.
    """
    var b = name.as_bytes()
    var n = len(b)
    if n == 0 or n > 255:
        raise Error("tempo: invalid IANA timezone name length")
    if b[0] == 47 or b[0] == 46 or b[n - 1] == 47:  # '/', '.'
        raise Error(
            "tempo: IANA timezone name has invalid leading/trailing char: "
            + String(name)
        )
    for i in range(n):
        var c = b[i]
        var ok = (
            (c >= 65 and c <= 90)
            or (c >= 97 and c <= 122)
            or (c >= 48 and c <= 57)
            or c == 47  # '/'
            or c == 95  # '_'
            or c == 45  # '-'
            or c == 43  # '+'
            or c == 46  # '.'
        )
        if not ok:
            raise Error(
                "tempo: IANA timezone name contains illegal character: "
                + String(name)
            )
        if c == 46 and i + 1 < n and b[i + 1] == 46:  # ".."
            raise Error(
                "tempo: IANA timezone name must not contain '..': "
                + String(name)
            )
        if c == 47 and i + 1 < n and (b[i + 1] == 47 or b[i + 1] == 46):
            raise Error(
                "tempo: IANA timezone name contains invalid path segment: "
                + String(name)
            )


def _extract_zoneinfo_name(link_target: StringSpan) -> Optional[String]:
    """Extract `"America/New_York"` from `".../zoneinfo/America/New_York"`."""
    var needle = StaticString("zoneinfo/")
    var lb = link_target.as_bytes()
    var nb = needle.as_bytes()
    var ln = len(lb)
    var nn = len(nb)
    if ln <= nn:
        return None
    for i in range(ln - nn):
        var ok = True
        for j in range(nn):
            if lb[i + j] != nb[j]:
                ok = False
                break
        if ok:
            var start = i + nn
            return string_from_bytes(
                lb.unsafe_ptr().unsafe_offset(start), ln - start
            )
    return None


# =============================================================================
# TimeZone
# =============================================================================


struct TimeZone(Copyable, Equatable, Movable, Writable):
    """A timezone backed by UTC, a fixed `Offset`, or an RFC 8536 TZif / POSIX rule.

    `TimeZone.utc()` and `TimeZone.fixed()` use an inline fast path with zero
    transition-table allocations (< 1 ns offset resolution).
    """

    var _kind: UInt8  # 0=UTC, 1=Fixed, 2=TZif/POSIX
    var _fixed_offset: Int32
    var _name: String
    var _fixed_abbrev: String
    var _tzif: Optional[ArcPointer[TzifData]]

    def __init__(out self):
        """Construct the UTC timezone."""
        self._kind = 0
        self._fixed_offset = 0
        self._name = "UTC"
        self._fixed_abbrev = "UTC"
        self._tzif = None

    @staticmethod
    def utc() -> TimeZone:
        """Return the UTC timezone (zero-allocation inline fast path)."""
        return TimeZone()

    @staticmethod
    def fixed(offset: Offset, abbrev: StringSpan = "") -> TimeZone:
        """Return a fixed-offset timezone (zero-allocation inline fast path)."""
        var tz = TimeZone()
        tz._kind = 1
        tz._fixed_offset = offset.total_secs()
        var iso = offset.format_iso8601(z_for_utc=False)
        tz._name = iso
        tz._fixed_abbrev = String(abbrev) if abbrev.byte_length() > 0 else iso
        return tz^

    @staticmethod
    def from_tzif_bytes(
        name: StringSpan, data: Span[UInt8, _]
    ) raises -> TimeZone:
        """Construct a `TimeZone` from raw RFC 8536 TZif bytes."""
        var tz = TimeZone()
        tz._kind = 2
        tz._name = String(name)
        tz._tzif = ArcPointer(TzifData.parse(data))
        return tz^

    @staticmethod
    def from_posix_tz(
        spec: StringSpan, name: StringSpan = ""
    ) raises -> TimeZone:
        """Construct a `TimeZone` from a POSIX TZ rule string (e.g. `"EST5EDT,M3.2.0,M11.1.0"`).
        """
        var rule = PosixTzRule.parse(spec)
        var tz = TimeZone()
        tz._kind = 2
        tz._name = String(name) if name.byte_length() > 0 else String(spec)
        tz._tzif = ArcPointer(TzifData.from_posix_rule(rule))
        return tz^

    @staticmethod
    def load(iana_name: StringSpan) raises -> TimeZone:
        """Load an IANA timezone from POSIX zoneinfo (e.g. `"America/New_York"`).

        Searches `$TZDIR`, `/usr/share/zoneinfo`, and macOS
        `/var/db/timezone/zoneinfo`. Rejects path traversal (`..`, leading `/`).
        """
        if iana_name == "UTC" or iana_name == "Etc/UTC" or iana_name == "GMT":
            return TimeZone.utc()
        _validate_iana_name(iana_name)

        var tzdir = get_env("TZDIR")
        if tzdir:
            var p = tzdir.value() + "/" + String(iana_name)
            try:
                var bytes = read_file_bytes(p)
                return TimeZone.from_tzif_bytes(iana_name, Span(bytes))
            except:
                pass

        var p1 = "/usr/share/zoneinfo/" + String(iana_name)
        try:
            var bytes = read_file_bytes(p1)
            return TimeZone.from_tzif_bytes(iana_name, Span(bytes))
        except:
            pass

        var p2 = "/var/db/timezone/zoneinfo/" + String(iana_name)
        try:
            var bytes = read_file_bytes(p2)
            return TimeZone.from_tzif_bytes(iana_name, Span(bytes))
        except:
            pass

        raise Error(
            "tempo: IANA timezone not found in system zoneinfo: "
            + String(iana_name)
        )

    @staticmethod
    def local() raises -> TimeZone:
        """Detect the system's local POSIX timezone via `$TZ` or `/etc/localtime`.
        """
        var tz_env = get_env("TZ")
        if tz_env:
            var raw = tz_env.value()
            if raw.byte_length() == 0:
                return TimeZone.utc()
            var rb = raw.as_bytes()
            if rb[0] == 58:  # leading ':' indicates zoneinfo name or path
                var rest = StringSpan(
                    unsafe_from_utf8=Span(
                        unsafe_ptr=rb.unsafe_ptr().unsafe_offset(1),
                        length=len(rb) - 1,
                    )
                )
                if rest.byte_length() > 0 and rest.as_bytes()[0] == 47:
                    var bytes = read_file_bytes(rest)
                    return TimeZone.from_tzif_bytes(rest, Span(bytes))
                return TimeZone.load(rest)
            if rb[0] == 47:  # absolute path to TZif file
                var bytes = read_file_bytes(raw)
                return TimeZone.from_tzif_bytes(raw, Span(bytes))
            try:
                return TimeZone.load(raw)
            except:
                return TimeZone.from_posix_tz(raw)

        var link = readlink_path("/etc/localtime")
        var detected_name = String("Local")
        if link:
            var extracted = _extract_zoneinfo_name(link.value())
            if extracted:
                detected_name = extracted.value()
                if detected_name == "UTC" or detected_name == "Etc/UTC":
                    return TimeZone.utc()

        try:
            var bytes = read_file_bytes("/etc/localtime")
            return TimeZone.from_tzif_bytes(detected_name, Span(bytes))
        except:
            return TimeZone.utc()

    @always_inline
    def name(self) -> String:
        return self._name

    @always_inline
    def is_utc(self) -> Bool:
        return self._kind == 0

    @always_inline
    def is_fixed(self) -> Bool:
        return self._kind <= 1

    @always_inline
    def offset_at(self, ts: Timestamp) -> Offset:
        """Return the `Offset` active at UTC instant `ts`."""
        if self._kind == 0:
            return Offset.utc()
        if self._kind == 1:
            return Offset._unchecked(self._fixed_offset)
        return Offset._unchecked(
            self._tzif.value()[].resolve_offset(ts.unix_secs())
        )

    @always_inline
    def info_at(self, ts: Timestamp) -> TzOffsetInfo:
        """Return `(offset, is_dst, abbrev)` active at UTC instant `ts`."""
        if self._kind == 0:
            return TzOffsetInfo(Offset.utc(), False, "UTC")
        if self._kind == 1:
            return TzOffsetInfo(
                Offset._unchecked(self._fixed_offset),
                False,
                self._fixed_abbrev,
            )
        return self._tzif.value()[].resolve(ts.unix_secs())

    def resolve_civil(
        self,
        dt: DateTime,
        disambig: Disambiguation = Disambiguation.COMPATIBLE,
    ) raises -> Tuple[Timestamp, TzOffsetInfo]:
        """Resolve a civil wall-clock `DateTime` in this timezone into a UTC `Timestamp`.

        Handles unambiguous instants, DST fall-back folds (2 valid UTC instants),
        and DST spring-forward gaps (0 valid UTC instants) per `disambig`.
        """
        var sn = dt.to_epoch_secs_nsecs()
        var local_secs = sn[0]
        var nsecs = sn[1]

        if self._kind == 0:
            return (
                Timestamp._from_normalized(local_secs, nsecs),
                TzOffsetInfo(Offset.utc(), False, "UTC"),
            )
        if self._kind == 1:
            var off = self._fixed_offset
            return (
                Timestamp._from_normalized(local_secs - Int64(off), nsecs),
                TzOffsetInfo(Offset._unchecked(off), False, self._fixed_abbrev),
            )

        var info_before = self._tzif.value()[].resolve(local_secs - 86400)
        var info_after = self._tzif.value()[].resolve(local_secs + 86400)
        var off_before = Int64(info_before.offset.total_secs())
        var off_after = Int64(info_after.offset.total_secs())

        var cand1 = local_secs - off_before
        var check1 = self._tzif.value()[].resolve(cand1)
        var match1 = Int64(check1.offset.total_secs()) == off_before

        if off_before == off_after:
            if match1:
                return (Timestamp._from_normalized(cand1, nsecs), check1^)
            var info_mid = self._tzif.value()[].resolve(local_secs)
            var mid_off = Int64(info_mid.offset.total_secs())
            var cand_m = local_secs - mid_off
            return (
                Timestamp._from_normalized(cand_m, nsecs),
                self._tzif.value()[].resolve(cand_m),
            )

        var cand2 = local_secs - off_after
        var check2 = self._tzif.value()[].resolve(cand2)
        var match2 = Int64(check2.offset.total_secs()) == off_after

        if match1 and not match2:
            return (Timestamp._from_normalized(cand1, nsecs), check1^)
        if match2 and not match1:
            return (Timestamp._from_normalized(cand2, nsecs), check2^)

        if match1 and match2:
            var earlier_u = cand1 if cand1 <= cand2 else cand2
            var later_u = cand2 if cand1 <= cand2 else cand1
            var earlier_info = (
                check1.copy() if cand1 <= cand2 else check2.copy()
            )
            var later_info = check2.copy() if cand1 <= cand2 else check1.copy()

            if disambig == Disambiguation.REJECT:
                raise Error(
                    "tempo: ambiguous local time "
                    + String(dt)
                    + " in "
                    + self._name
                    + " (DST fall-back fold between "
                    + earlier_info.abbrev
                    + " "
                    + String(earlier_info.offset)
                    + " and "
                    + later_info.abbrev
                    + " "
                    + String(later_info.offset)
                    + ")"
                )
            if disambig == Disambiguation.LATER:
                return (
                    Timestamp._from_normalized(later_u, nsecs),
                    later_info^,
                )
            return (
                Timestamp._from_normalized(earlier_u, nsecs),
                earlier_info^,
            )

        if disambig == Disambiguation.REJECT:
            raise Error(
                "tempo: nonexistent local time "
                + String(dt)
                + " in "
                + self._name
                + " (DST spring-forward gap from "
                + String(info_before.offset)
                + " to "
                + String(info_after.offset)
                + ")"
            )
        if disambig == Disambiguation.EARLIER:
            var u = local_secs - off_after
            return (
                Timestamp._from_normalized(u, nsecs),
                self._tzif.value()[].resolve(u),
            )
        var u = local_secs - off_before
        return (
            Timestamp._from_normalized(u, nsecs),
            self._tzif.value()[].resolve(u),
        )

    def __eq__(self, other: TimeZone) -> Bool:
        return (
            self._kind == other._kind
            and self._fixed_offset == other._fixed_offset
            and self._name == other._name
        )

    def __ne__(self, other: TimeZone) -> Bool:
        return not (self == other)

    def write_to[W: Writer](self, mut writer: W):
        writer.write(self._name)

    def __str__(self) -> String:
        return self._name


# =============================================================================
# ZonedDateTime (RFC 9557 IXDTF)
# =============================================================================


struct ZonedDateTime(
    Comparable,
    Copyable,
    Equatable,
    Hashable,
    Movable,
    Writable,
):
    """A timezone-aware instant pairing a `Timestamp`, `TimeZone`, `Offset`, and civil `DateTime`.
    """

    var _timestamp: Timestamp
    var _datetime: DateTime
    var _offset: Offset
    var _timezone: TimeZone
    var _is_dst: Bool
    var _abbrev: String

    @always_inline
    def __init__(
        out self,
        timestamp: Timestamp,
        datetime: DateTime,
        offset: Offset,
        timezone: TimeZone,
        is_dst: Bool,
        abbrev: String,
    ):
        self._timestamp = timestamp
        self._datetime = datetime
        self._offset = offset
        self._timezone = timezone.copy()
        self._is_dst = is_dst
        self._abbrev = abbrev

    @staticmethod
    @always_inline
    def from_timestamp(ts: Timestamp, tz: TimeZone) -> ZonedDateTime:
        """Project a UTC `Timestamp` into `tz`."""
        var info = tz.info_at(ts)
        var dt = ts.to_datetime(info.offset)
        return ZonedDateTime(ts, dt, info.offset, tz, info.is_dst, info.abbrev)

    @staticmethod
    def from_civil(
        dt: DateTime,
        tz: TimeZone,
        disambig: Disambiguation = Disambiguation.COMPATIBLE,
    ) raises -> ZonedDateTime:
        """Construct a `ZonedDateTime` from a wall-clock `DateTime` in `tz`."""
        var res = tz.resolve_civil(dt, disambig)
        var ts = res[0]
        var info = res[1].copy()
        var resolved_dt = ts.to_datetime(info.offset)
        return ZonedDateTime(
            ts, resolved_dt, info.offset, tz, info.is_dst, info.abbrev
        )

    @staticmethod
    def now(tz: TimeZone) -> ZonedDateTime:
        """Return the current time in `tz`."""
        return ZonedDateTime.from_timestamp(Timestamp.now(), tz)

    @staticmethod
    def now_local() raises -> ZonedDateTime:
        """Return the current time in the system's local POSIX timezone."""
        return ZonedDateTime.from_timestamp(Timestamp.now(), TimeZone.local())

    @staticmethod
    def parse_rfc9557(s: StringSpan) raises -> ZonedDateTime:
        """Parse an RFC 9557 IXDTF string.

        Supports timezone annotations (`[America/New_York]`, `[!America/New_York]`,
        `[+05:30]`), RFC 9557 §4.3 `Z` / `-00:00` instant-to-zone projection,
        and trailing suffix tags (`[u-ca=iso8601]`, ignoring unknown non-critical
        tags `[k=v]` and rejecting unknown critical tags `[!k=v]`).
        """
        var b = s.as_bytes()
        var n = len(b)
        var bracket_open = -1
        for i in range(n):
            if b[i] == 91:  # '['
                bracket_open = i
                break

        if bracket_open < 0:
            var res = parse_rfc3339_checked(s, require_tz=True)
            var ts = Timestamp._from_normalized(res[0], res[1])
            var off = Offset._unchecked(res[2])
            var tz = TimeZone.utc() if off.is_utc() else TimeZone.fixed(off)
            return ZonedDateTime.from_timestamp(ts, tz)

        var ts_part = StringSpan(
            unsafe_from_utf8=Span(
                unsafe_ptr=b.unsafe_ptr(), length=bracket_open
            )
        )
        var res = parse_rfc3339_checked(ts_part, require_tz=True)
        var ts = Timestamp._from_normalized(res[0], res[1])
        var parsed_off = Offset._unchecked(res[2])

        # RFC 9557 §4.3: 'Z'/'z' and '-00:00' denote UTC instant with no
        # conflicting local offset claim; explicit numeric offsets must agree.
        var last_ts_byte = b[bracket_open - 1]
        var is_utc_designator = last_ts_byte == 90 or last_ts_byte == 122
        var is_neg_zero = (
            bracket_open >= 6
            and b[bracket_open - 6] == 45  # '-'
            and b[bracket_open - 5] == 48
            and b[bracket_open - 4] == 48
            and b[bracket_open - 3] == 58
            and b[bracket_open - 2] == 48
            and b[bracket_open - 1] == 48
        )
        var must_match_offset = not (is_utc_designator or is_neg_zero)

        # Parse one or more bracketed RFC 9557 annotations:
        # optional [(!)tz-name | (!)±HH:MM] followed by zero or more [(!)key=val].
        var pos = bracket_open
        var has_tz = False
        var tz = TimeZone.utc() if parsed_off.is_utc() else TimeZone.fixed(
            parsed_off
        )
        var saw_suffix_tag = False

        while pos < n:
            if b[pos] != 91:  # '['
                raise Error(
                    "tempo: unexpected characters between RFC 9557 brackets: "
                    + String(s)
                )
            var close = pos + 1
            while close < n and b[close] != 93 and b[close] != 91:
                close += 1
            if close >= n or b[close] != 93:  # ']'
                raise Error(
                    "tempo: unclosed '[' bracket in RFC 9557: " + String(s)
                )
            var inner_start = pos + 1
            var inner_len = close - inner_start
            if inner_len == 0:
                raise Error("tempo: empty '[]' annotation in RFC 9557")

            var critical = False
            if b[inner_start] == 33:  # '!'
                critical = True
                inner_start += 1
                inner_len -= 1
                if inner_len == 0:
                    raise Error("tempo: empty '[!]' annotation in RFC 9557")

            # Check if this bracket is a key=value suffix tag.
            var eq_pos = -1
            for k in range(inner_start, close):
                if b[k] == 61:  # '='
                    eq_pos = k
                    break

            if eq_pos < 0:
                # Timezone annotation: must appear at most once and before tags.
                if has_tz or saw_suffix_tag:
                    raise Error(
                        "tempo: duplicate or misplaced RFC 9557 timezone"
                        " annotation"
                    )
                var tz_span = StringSpan(
                    unsafe_from_utf8=Span(
                        unsafe_ptr=b.unsafe_ptr().unsafe_offset(inner_start),
                        length=inner_len,
                    )
                )
                if b[inner_start] == 43 or b[inner_start] == 45:
                    # RFC 9557 §3.1: time-numoffset is strictly 6 bytes ±HH:MM
                    if inner_len != 6 or b[inner_start + 3] != 58:
                        raise Error(
                            "tempo: RFC 9557 numeric zone offset must be"
                            " ±HH:MM: "
                            + String(tz_span)
                        )
                    tz = TimeZone.fixed(Offset.parse(tz_span))
                else:
                    tz = TimeZone.load(tz_span)
                has_tz = True
            else:
                saw_suffix_tag = True
                var key_len = eq_pos - inner_start
                var val_start = eq_pos + 1
                var val_len = close - val_start
                if key_len == 0 or val_len == 0:
                    raise Error(
                        "tempo: malformed RFC 9557 suffix tag in: " + String(s)
                    )
                # Validate RFC 9557 tag key: [a-z_][a-z0-9_-]*
                var k0 = b[inner_start]
                if not ((k0 >= 97 and k0 <= 122) or k0 == 95):
                    raise Error(
                        "tempo: invalid RFC 9557 tag key in: " + String(s)
                    )
                for k in range(inner_start + 1, eq_pos):
                    var kc = b[k]
                    if not (
                        (kc >= 97 and kc <= 122)
                        or (kc >= 48 and kc <= 57)
                        or kc == 95
                        or kc == 45
                    ):
                        raise Error(
                            "tempo: invalid RFC 9557 tag key char in: "
                            + String(s)
                        )
                # Validate RFC 9557 tag value: [A-Za-z0-9]+ ( '-' [A-Za-z0-9]+ )*
                var prev_dash = True
                for k in range(val_start, close):
                    var vc = b[k]
                    var is_alnum = (
                        (vc >= 65 and vc <= 90)
                        or (vc >= 97 and vc <= 122)
                        or (vc >= 48 and vc <= 57)
                    )
                    if is_alnum:
                        prev_dash = False
                    elif vc == 45 and not prev_dash:
                        prev_dash = True
                    else:
                        raise Error(
                            "tempo: invalid RFC 9557 tag value in: " + String(s)
                        )
                if prev_dash:
                    raise Error(
                        "tempo: trailing '-' in RFC 9557 tag value: "
                        + String(s)
                    )

                if critical:
                    var key_str = StringSpan(
                        unsafe_from_utf8=Span(
                            unsafe_ptr=b.unsafe_ptr().unsafe_offset(
                                inner_start
                            ),
                            length=key_len,
                        )
                    )
                    var val_str = StringSpan(
                        unsafe_from_utf8=Span(
                            unsafe_ptr=b.unsafe_ptr().unsafe_offset(val_start),
                            length=val_len,
                        )
                    )
                    if not (
                        key_str == "u-ca"
                        and (val_str == "iso8601" or val_str == "gregory")
                    ):
                        raise Error(
                            "tempo: unsupported critical RFC 9557 tag '[!"
                            + String(key_str)
                            + "="
                            + String(val_str)
                            + "]'"
                        )

            pos = close + 1

        var info = tz.info_at(ts)
        if has_tz and must_match_offset and info.offset != parsed_off:
            raise Error(
                "tempo: RFC 9557 offset "
                + String(parsed_off)
                + " conflicts with "
                + tz.name()
                + " offset "
                + String(info.offset)
                + " at "
                + String(ts)
            )
        return ZonedDateTime(
            ts,
            ts.to_datetime(info.offset),
            info.offset,
            tz,
            info.is_dst,
            info.abbrev,
        )

    # -------------------------------------------------------------------------
    # Accessors
    # -------------------------------------------------------------------------

    @always_inline
    def timestamp(self) -> Timestamp:
        return self._timestamp

    @always_inline
    def datetime(self) -> DateTime:
        return self._datetime

    @always_inline
    def date(self) -> Date:
        return self._datetime.date

    @always_inline
    def time(self) -> Time:
        return self._datetime.time

    @always_inline
    def offset(self) -> Offset:
        return self._offset

    def timezone(self) -> TimeZone:
        return self._timezone.copy()

    @always_inline
    def is_dst(self) -> Bool:
        return self._is_dst

    def abbrev(self) -> String:
        return self._abbrev

    @always_inline
    def year(self) -> Int:
        return self._datetime.year()

    @always_inline
    def month(self) -> Int:
        return self._datetime.month()

    @always_inline
    def day(self) -> Int:
        return self._datetime.day()

    @always_inline
    def hour(self) -> Int:
        return self._datetime.hour()

    @always_inline
    def minute(self) -> Int:
        return self._datetime.minute()

    @always_inline
    def second(self) -> Int:
        return self._datetime.second()

    @always_inline
    def nanosecond(self) -> Int:
        return self._datetime.nanosecond()

    @always_inline
    def weekday(self) -> Weekday:
        return self._datetime.weekday()

    # -------------------------------------------------------------------------
    # Conversions & Arithmetic (Physical vs Civil DST-Aware)
    # -------------------------------------------------------------------------

    def in_zone(self, other: TimeZone) -> ZonedDateTime:
        """Convert this exact instant into another `TimeZone`."""
        return ZonedDateTime.from_timestamp(self._timestamp, other)

    def add(self, d: Duration) -> ZonedDateTime:
        """Add an exact physical `Duration` and re-project into the same `TimeZone`.
        """
        return ZonedDateTime.from_timestamp(self._timestamp + d, self._timezone)

    def sub(self, d: Duration) -> ZonedDateTime:
        """Subtract an exact physical `Duration` and re-project into the same `TimeZone`.
        """
        return ZonedDateTime.from_timestamp(self._timestamp - d, self._timezone)

    def since(self, earlier: ZonedDateTime) -> Duration:
        """Return exact physical `Duration` between two `ZonedDateTime` instants.
        """
        return self._timestamp - earlier._timestamp

    def __add__(self, d: Duration) -> ZonedDateTime:
        return self.add(d)

    def __sub__(self, d: Duration) -> ZonedDateTime:
        return self.sub(d)

    def __sub__(self, earlier: ZonedDateTime) -> Duration:
        return self.since(earlier)

    def add_days(
        self,
        days: Int64,
        disambig: Disambiguation = Disambiguation.COMPATIBLE,
    ) raises -> ZonedDateTime:
        """Shift calendar date by `days` preserving wall-clock time across DST.
        """
        return ZonedDateTime.from_civil(
            self._datetime.add_days(days), self._timezone, disambig
        )

    def add_months(
        self,
        months: Int,
        disambig: Disambiguation = Disambiguation.COMPATIBLE,
    ) raises -> ZonedDateTime:
        """Shift calendar date by `months` preserving wall-clock time across DST.
        """
        return ZonedDateTime.from_civil(
            self._datetime.add_months(months), self._timezone, disambig
        )

    def add_years(
        self,
        years: Int,
        disambig: Disambiguation = Disambiguation.COMPATIBLE,
    ) raises -> ZonedDateTime:
        """Shift calendar date by `years` preserving wall-clock time across DST.
        """
        return ZonedDateTime.from_civil(
            self._datetime.add_years(years), self._timezone, disambig
        )

    # -------------------------------------------------------------------------
    # Comparison, Hashing, Formatting
    # -------------------------------------------------------------------------

    @always_inline
    def __eq__(self, other: ZonedDateTime) -> Bool:
        return (
            self._timestamp == other._timestamp
            and self._timezone == other._timezone
        )

    @always_inline
    def __ne__(self, other: ZonedDateTime) -> Bool:
        return not (self == other)

    @always_inline
    def __lt__(self, other: ZonedDateTime) -> Bool:
        return self._timestamp < other._timestamp

    @always_inline
    def __le__(self, other: ZonedDateTime) -> Bool:
        return self._timestamp <= other._timestamp

    @always_inline
    def __gt__(self, other: ZonedDateTime) -> Bool:
        return self._timestamp > other._timestamp

    @always_inline
    def __ge__(self, other: ZonedDateTime) -> Bool:
        return self._timestamp >= other._timestamp

    @always_inline
    def __hash__[H: Hasher](self, mut hasher: H):
        self._timestamp.__hash__(hasher)

    def format_rfc3339(self, precision: Int = -1) -> String:
        """Format as RFC 3339 with the resolved offset (e.g. `"2026-07-04T12:00:00-04:00"`).
        """
        var buf = Array[UInt8, 40](uninitialized=True)
        var n = format_iso8601_buf(
            self._timestamp.unix_secs(),
            self._timestamp.nsecs(),
            self._offset.total_secs(),
            z_for_utc=self._timezone.is_utc(),
            precision=precision,
            ptr=buf.unsafe_ptr(),
        )
        return string_from_bytes(buf.unsafe_ptr(), n)

    def format_rfc9557(self, precision: Int = -1) -> String:
        """Format as RFC 9557 IXDTF (`"2026-07-04T12:00:00-04:00[America/New_York]"`).
        """
        var base = self.format_rfc3339(precision=precision)
        if self._timezone._kind == 2:
            return base + "[" + self._timezone._name + "]"
        if self._timezone.is_utc():
            return base + "[UTC]"
        return base

    def format(self, fmt: StringSpan) -> String:
        """Format using `strftime`-style directives with resolved `%z`, `%:z`, and `%Z`.
        """
        return strftime_format(
            self._datetime,
            self._offset.total_secs(),
            StringSpan(self._abbrev),
            fmt,
        )

    def write_to[W: Writer](self, mut writer: W):
        writer.write(self.format_rfc9557())

    def __str__(self) -> String:
        return self.format_rfc9557()
