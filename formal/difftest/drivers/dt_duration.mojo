"""Difftest driver: Duration normalization, arithmetic, negation, abs, ordering."""

from std.sys import argv

from tempo.duration import Duration

from _dtio import clamp_i64, read_be_i32, read_be_i64, read_cases, write_lines


def main() raises:
    var args = argv()
    var lines = List[String]()
    for c in read_cases(String(args[1])):
        if c.target == "duration_arith":
            if len(c.data) < 24:
                lines.append("ERR")
                continue
            var a_s = clamp_i64(read_be_i64(c.data, 0), -1000000000000, 1000000000000)
            var a_n = read_be_i32(c.data, 8)
            var b_s = clamp_i64(read_be_i64(c.data, 12), -1000000000000, 1000000000000)
            var b_n = read_be_i32(c.data, 20)
            var a = Duration(a_s, a_n)
            var bv = Duration(b_s, b_n)
            var sum = a + bv
            var diff = a - bv
            var neg = -a
            var ab = a.abs()
            var lt = 1 if a < bv else 0
            var sc = a.secs()
            var sub = a.subsec_nanos()
            lines.append(
                "OK:"
                + String(a._secs)
                + ","
                + String(a._nsecs)
                + ","
                + String(sum._secs)
                + ","
                + String(sum._nsecs)
                + ","
                + String(diff._secs)
                + ","
                + String(diff._nsecs)
                + ","
                + String(neg._secs)
                + ","
                + String(neg._nsecs)
                + ","
                + String(ab._secs)
                + ","
                + String(ab._nsecs)
                + ","
                + String(lt)
                + ","
                + String(sc)
                + ","
                + String(sub)
            )
        else:
            lines.append("BAD:unknown target " + c.target)
    write_lines(String(args[2]), lines)
