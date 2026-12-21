"""Difftest driver: RFC 8536 TZif binary parser and offset resolver."""

from std.sys import argv

from tempo.tzif import TzifData

from _dtio import read_be_i64, read_cases, write_lines


def main() raises:
    var args = argv()
    var lines = List[String]()
    for c in read_cases(String(args[1])):
        if c.target == "tzif_parse_resolve":
            if len(c.data) < 8:
                lines.append("ERR")
                continue
            var q_utc = read_be_i64(c.data, 0)
            var payload = Span(
                unsafe_ptr=c.data.unsafe_ptr().unsafe_offset(8),
                length=len(c.data) - 8,
            )
            try:
                var tz = TzifData.parse(payload)
                var info = tz.resolve(q_utc)
                lines.append(
                    "OK:"
                    + String(len(tz.transitions))
                    + ","
                    + String(len(tz.types))
                    + ","
                    + String(info.offset.total_secs())
                )
            except:
                lines.append("ERR")
        else:
            lines.append("BAD:unknown target " + c.target)
    write_lines(String(args[2]), lines)
