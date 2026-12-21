"""Difftest driver: RFC 3339, RFC 9110 HTTP-date, and RFC 5322 email-date codecs."""

from std.collections import Array
from std.sys import argv

from tempo._codec import (
    format_iso8601_buf,
    parse_http_or_rfc2822,
    parse_rfc3339_checked,
)
from tempo._platform import StringSpan, string_from_bytes

from _dtio import clamp_i64, read_be_i64, read_cases, write_lines


def main() raises:
    var args = argv()
    var lines = List[String]()
    for c in read_cases(String(args[1])):
        if c.target == "rfc3339_parse":
            var s = StringSpan(unsafe_from_utf8=Span[UInt8, _](c.data))
            try:
                var res = parse_rfc3339_checked(s, require_tz=True)
                lines.append(
                    "OK:"
                    + String(res[0])
                    + ","
                    + String(res[1])
                    + ","
                    + String(res[2])
                )
            except:
                lines.append("ERR")
        elif c.target == "rfc3339_format":
            if len(c.data) < 8:
                lines.append("ERR")
                continue
            var s = clamp_i64(read_be_i64(c.data, 0), -62167219200, 253402300799)
            var buf = Array[UInt8, 40](uninitialized=True)
            var n = format_iso8601_buf(s, 0, 0, True, 0, buf.unsafe_ptr())
            lines.append("OK:" + string_from_bytes(buf.unsafe_ptr(), n))
        elif c.target == "http_date_parse":
            var s = StringSpan(unsafe_from_utf8=Span[UInt8, _](c.data))
            try:
                var res = parse_http_or_rfc2822(s, strict_http=True)
                lines.append("OK:" + String(res[0]) + "," + String(res[1]))
            except:
                lines.append("ERR")
        elif c.target == "rfc5322_parse":
            var s = StringSpan(unsafe_from_utf8=Span[UInt8, _](c.data))
            try:
                var res = parse_http_or_rfc2822(s, strict_http=False)
                lines.append("OK:" + String(res[0]) + "," + String(res[1]))
            except:
                lines.append("ERR")
        else:
            lines.append("BAD:unknown target " + c.target)
    write_lines(String(args[2]), lines)
