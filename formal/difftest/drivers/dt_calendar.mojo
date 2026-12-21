"""Difftest driver: Calendar EAF (Neri-Schneider) + weekday + nth_weekday."""

from std.sys import argv

from tempo._calendar import (
    days_in_month,
    days_to_ymd,
    nth_weekday_of_month,
    weekday_from_days,
    ymd_to_days,
)

from _dtio import clamp_i64, read_be_i32, read_cases, write_lines


def main() raises:
    var args = argv()
    var lines = List[String]()
    for c in read_cases(String(args[1])):
        if c.target == "calendar_ymd":
            if len(c.data) < 8:
                lines.append("ERR")
                continue
            var y = clamp_i64(Int64(read_be_i32(c.data, 0)), -10000000, 10000000)
            var m = Int(c.data[4])
            var d = Int(c.data[5])
            var w = Int(c.data[6])
            var dow = Int(c.data[7])
            if m < 1 or m > 12:
                lines.append("ERR")
                continue
            var dim = days_in_month(y, m)
            if d < 1 or d > dim:
                lines.append("ERR")
                continue
            var days = ymd_to_days(y, m, d)
            var ymd = days_to_ymd(days)
            var wd = weekday_from_days(days)
            var nth: Int64 = 0
            if w >= 1 and w <= 5 and dow <= 6:
                nth = nth_weekday_of_month(y, m, w, dow)
            lines.append(
                "OK:"
                + String(dim)
                + ","
                + String(days)
                + ","
                + String(ymd[0])
                + ","
                + String(ymd[1])
                + ","
                + String(ymd[2])
                + ","
                + String(wd)
                + ","
                + String(nth)
            )
        else:
            lines.append("BAD:unknown target " + c.target)
    write_lines(String(args[2]), lines)
