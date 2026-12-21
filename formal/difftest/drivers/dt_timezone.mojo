"""Difftest driver: RFC 9557 IXDTF parser + DST civil disambiguation."""

from std.sys import argv

from tempo._platform import StringSpan
from tempo.civil import DateTime
from tempo.timezone import Disambiguation, TimeZone, ZonedDateTime

from _dtio import (
    append_be_i32,
    append_be_i64,
    append_be_u32,
    clamp_i64,
    read_be_i32,
    read_be_i64,
    read_cases,
    write_lines,
)


def _synth_single_transition_tzif(
    trans_utc: Int64, off_before: Int32, off_after: Int32
) -> List[UInt8]:
    """Synthesize a minimal valid RFC 8536 TZif v2 payload with 1 transition.

    Type 0 = off_before (non-DST default), Type 1 = off_after (DST).
    For u < trans_utc, resolves to off_before; for u >= trans_utc, off_after.
    """
    var buf = List[UInt8]()

    # v1 header (44 bytes): 0 transitions, 1 type, 4 char bytes ("STD\0")
    buf.append(84)  # 'T'
    buf.append(90)  # 'Z'
    buf.append(105)  # 'i'
    buf.append(102)  # 'f'
    buf.append(50)  # '2'
    for _ in range(15):
        buf.append(0)
    append_be_u32(buf, 0)  # isutcnt
    append_be_u32(buf, 0)  # isstdcnt
    append_be_u32(buf, 0)  # leapcnt
    append_be_u32(buf, 0)  # timecnt
    append_be_u32(buf, 1)  # typecnt
    append_be_u32(buf, 4)  # charcnt
    # v1 body: 1 ttinfo (6 bytes) + 4 chars ("STD\0")
    append_be_i32(buf, off_before)
    buf.append(0)
    buf.append(0)
    buf.append(83)
    buf.append(84)
    buf.append(68)
    buf.append(0)

    # v2 header (44 bytes): 1 transition, 2 types, 8 char bytes ("STD\0DST\0")
    buf.append(84)
    buf.append(90)
    buf.append(105)
    buf.append(102)
    buf.append(50)
    for _ in range(15):
        buf.append(0)
    append_be_u32(buf, 0)  # isutcnt
    append_be_u32(buf, 0)  # isstdcnt
    append_be_u32(buf, 0)  # leapcnt
    append_be_u32(buf, 1)  # timecnt
    append_be_u32(buf, 2)  # typecnt
    append_be_u32(buf, 8)  # charcnt

    # v2 body: 1 x 8-byte transition, 1 x type_index (1), 2 x ttinfo, 8 chars
    append_be_i64(buf, trans_utc)
    buf.append(1)  # type index 1 at and after trans_utc
    # type 0: off_before (is_dst=0, desig=0)
    append_be_i32(buf, off_before)
    buf.append(0)
    buf.append(0)
    # type 1: off_after (is_dst=1, desig=4)
    append_be_i32(buf, off_after)
    buf.append(1)
    buf.append(4)
    # abbrev table: "STD\0DST\0"
    buf.append(83)
    buf.append(84)
    buf.append(68)
    buf.append(0)
    buf.append(68)
    buf.append(83)
    buf.append(84)
    buf.append(0)
    # empty footer "\n\n"
    buf.append(10)
    buf.append(10)
    return buf^


def main() raises:
    var args = argv()
    var lines = List[String]()
    for c in read_cases(String(args[1])):
        if c.target == "rfc9557_parse":
            var s = StringSpan(unsafe_from_utf8=Span[UInt8, _](c.data))
            try:
                var zdt = ZonedDateTime.parse_rfc9557(s)
                lines.append(
                    "OK:"
                    + String(zdt.timestamp().unix_secs())
                    + ","
                    + String(zdt.timestamp().nsecs())
                    + ","
                    + String(zdt.offset().total_secs())
                )
            except:
                lines.append("ERR")
        elif c.target == "disambiguation":
            if len(c.data) < 25:
                lines.append("ERR")
                continue
            var local_secs = clamp_i64(
                read_be_i64(c.data, 0), -2000000000, 2000000000
            )
            var trans_utc = clamp_i64(
                read_be_i64(c.data, 8), -2000000000, 2000000000
            )
            var off_before = Int32(
                clamp_i64(Int64(read_be_i32(c.data, 16)), -50400, 50400)
            )
            var off_after = Int32(
                clamp_i64(Int64(read_be_i32(c.data, 20)), -50400, 50400)
            )
            var strat_id = Int(c.data[24]) % 4
            var disambig = Disambiguation.COMPATIBLE
            if strat_id == 1:
                disambig = Disambiguation.EARLIER
            elif strat_id == 2:
                disambig = Disambiguation.LATER
            elif strat_id == 3:
                disambig = Disambiguation.REJECT
            var tzif_bytes = _synth_single_transition_tzif(
                trans_utc, off_before, off_after
            )
            try:
                var tz = TimeZone.from_tzif_bytes("Syn", Span(tzif_bytes))
                var dt = DateTime.from_epoch_secs_nsecs(local_secs, 0)
                var res = tz.resolve_civil(dt, disambig)
                lines.append(
                    "OK:"
                    + String(res[0].unix_secs())
                    + ","
                    + String(res[1].offset.total_secs())
                )
            except:
                lines.append("ERR")
        else:
            lines.append("BAD:unknown target " + c.target)
    write_lines(String(args[2]), lines)
