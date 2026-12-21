"""Exhaustive tests for SIMD RFC 3339, ISO 8601, HTTP-date, RFC 2822, and strftime/strptime codecs.

Run with:

    mojo -I . tests/test_codec.mojo

or via pixi:

    pixi run test-codec
"""

from std.testing import assert_equal, assert_false, assert_true
from tempo import Timestamp


def test_rfc3339_and_iso8601_valid_vectors() raises:
    # Epoch & standard UTC
    assert_equal(Timestamp.parse_rfc3339("1970-01-01T00:00:00Z").unix_secs(), 0)
    assert_equal(Timestamp.parse_rfc3339("1970-01-01t00:00:00z").unix_secs(), 0)
    assert_equal(Timestamp.parse_rfc3339("1970-01-01 00:00:00Z").unix_secs(), 0)

    # Offsets (+05:30, -07:00, +00:00, -00:00)
    var t_ist = Timestamp.parse_rfc3339("2026-04-06T20:00:00+05:30")
    assert_equal(t_ist.format_iso8601(), "2026-04-06T14:30:00Z")

    var t_pdt = Timestamp.parse_rfc3339("2026-04-06T07:30:00-07:00")
    assert_equal(t_pdt.format_iso8601(), "2026-04-06T14:30:00Z")

    var t_neg_zero = Timestamp.parse_rfc3339("2026-04-06T14:30:00-00:00")
    assert_equal(t_neg_zero.format_iso8601(), "2026-04-06T14:30:00Z")

    # ISO 8601 compact offset & naive-UTC fallback
    var t_compact = Timestamp.parse_iso8601("2026-04-06T20:00:00+0530")
    assert_equal(t_compact.format_iso8601(), "2026-04-06T14:30:00Z")
    var t_naive = Timestamp.parse_iso8601("2026-04-06T14:30:00")
    assert_equal(t_naive.format_iso8601(), "2026-04-06T14:30:00Z")

    # Strict RFC 3339 rejects missing timezone designator
    assert_false(Bool(Timestamp.try_parse_rfc3339("2026-04-06T14:30:00")))

    # Fractional digits 1..9
    assert_equal(
        Timestamp.parse_rfc3339("2026-01-01T00:00:00.5Z").nsecs(),
        500_000_000,
    )
    assert_equal(
        Timestamp.parse_rfc3339("2026-01-01T00:00:00.123Z").nsecs(),
        123_000_000,
    )
    assert_equal(
        Timestamp.parse_rfc3339("2026-01-01T00:00:00.123456Z").nsecs(),
        123_456_000,
    )
    assert_equal(
        Timestamp.parse_rfc3339("2026-01-01T00:00:00.123456789Z").nsecs(),
        123_456_789,
    )
    assert_equal(
        Timestamp.parse_rfc3339("2026-01-01T00:00:00.1234567899Z").nsecs(),
        123_456_789,
    )
    assert_equal(
        Timestamp.parse_rfc3339("2026-01-01T00:00:00.000000001Z").nsecs(),
        1,
    )

    # Leap day & RFC 3339 §5.6 leap second (only valid at 23:59:60 UTC)
    assert_equal(
        Timestamp.parse_rfc3339("2024-02-29T12:00:00Z").format_iso8601(),
        "2024-02-29T12:00:00Z",
    )
    assert_equal(
        Timestamp.parse_rfc3339("2016-12-31T23:59:60Z").format_iso8601(),
        "2016-12-31T23:59:59Z",
    )
    assert_equal(
        Timestamp.parse_rfc3339("2016-12-31T18:59:60-05:00").format_iso8601(),
        "2016-12-31T23:59:59Z",
    )
    # Invalid leap seconds (not 23:59 UTC) must be rejected
    assert_false(Bool(Timestamp.try_parse_rfc3339("2016-12-31T12:34:60Z")))
    assert_false(Bool(Timestamp.try_parse_rfc3339("2016-12-31T23:59:60-05:00")))

    # Zero-cost comptime parsing
    comptime LAUNCH = Timestamp.parse_comptime["2026-12-21T00:00:00Z"]()
    assert_equal(LAUNCH.format_iso8601(), "2026-12-21T00:00:00Z")


def test_rfc3339_invalid_vectors() raises:
    var invalids = List[String]()
    invalids.append("")
    invalids.append("2026-04-06")
    invalids.append("2026/04/06T14:30:00Z")
    invalids.append("2026-04-06X14:30:00Z")
    invalids.append("2026-04-06T14.30:00Z")
    invalids.append("2025-02-29T00:00:00Z")
    invalids.append("2026-00-01T00:00:00Z")
    invalids.append("2026-13-01T00:00:00Z")
    invalids.append("2026-04-00T00:00:00Z")
    invalids.append("2026-04-31T00:00:00Z")
    invalids.append("2026-04-06T24:00:00Z")
    invalids.append("2026-04-06T00:60:00Z")
    invalids.append("2026-04-06T00:00:61Z")
    invalids.append("2026-04-06T00:00:00.Z")
    invalids.append("2026-04-06T00:00:00Zextra")
    invalids.append("2026-04-06T00:00:00+24:00")
    invalids.append("2026-04-06T00:00:00+00:60")
    invalids.append("202a-04-06T00:00:00Z")
    invalids.append("2026-04-06T00:00:00+05:3")
    # RFC 3339 §5.6 strictly requires ±HH:MM (colonless ±HHMM is ISO 8601 only)
    invalids.append("2026-07-04T12:34:56+0530")
    invalids.append("2026-07-04T12:34:56-0400")

    for i in range(len(invalids)):
        var res = Timestamp.try_parse_rfc3339(invalids[i])
        if Bool(res):
            raise Error(
                "Expected invalid RFC 3339 vector to fail: " + invalids[i]
            )


def test_http_date_and_rfc2822() raises:
    # IMF-fixdate (RFC 9110)
    var t = Timestamp.parse_http_date("Sun, 06 Nov 1994 08:49:37 GMT")
    assert_equal(t.format_iso8601(), "1994-11-06T08:49:37Z")
    assert_equal(t.format_http_date(), "Sun, 06 Nov 1994 08:49:37 GMT")

    # RFC 850 obsolete HTTP format
    var t850 = Timestamp.parse_http_date("Sunday, 06-Nov-94 08:49:37 GMT")
    assert_equal(t850, t)

    # ANSI C asctime() format
    var t_asc = Timestamp.parse_http_date("Sun Nov  6 08:49:37 1994")
    assert_equal(t_asc, t)

    # RFC 2822 with numeric offset & legacy US timezone abbreviations
    var t2822 = Timestamp.parse_rfc2822("Mon, 06 Apr 2026 10:30:00 -0400")
    assert_equal(t2822.format_iso8601(), "2026-04-06T14:30:00Z")

    var t_edt = Timestamp.parse_rfc2822("Mon, 6 Apr 2026 10:30:00 EDT")
    assert_equal(t_edt.format_iso8601(), "2026-04-06T14:30:00Z")

    var t_pst = Timestamp.parse_rfc2822("Mon, 06 Apr 2026 06:30:00 PST")
    assert_equal(t_pst.format_iso8601(), "2026-04-06T14:30:00Z")

    # RFC 5322 §3.3 optional seconds, trailing comment, military obs-zone
    var t_nosec = Timestamp.parse_rfc2822("Mon, 06 Apr 2026 10:30 -0400 (EDT)")
    assert_equal(t_nosec.format_iso8601(), "2026-04-06T14:30:00Z")

    var t_mil = Timestamp.parse_rfc2822("06 Apr 2026 14:30:00 Z (UTC)")
    assert_equal(t_mil.format_iso8601(), "2026-04-06T14:30:00Z")

    # Strict RFC 9110 §5.6.7 HTTP-date requires literal GMT (rejects -0400 / EDT)
    assert_false(
        Bool(Timestamp.try_parse_http_date("Mon, 06 Apr 2026 10:30:00 -0400"))
    )
    assert_false(
        Bool(Timestamp.try_parse_http_date("Mon, 06 Apr 2026 10:30:00 EDT"))
    )
    # RFC 9110 §5.6.7 & RFC 5322 §3.3 require valid weekday names and field separators
    assert_false(
        Bool(Timestamp.try_parse_http_date("XXX, 06 Nov 1994 08:49:37 GMT"))
    )
    assert_false(
        Bool(Timestamp.try_parse_http_date("ZZZ Nov  6 08:49:37 1994"))
    )
    assert_false(Bool(Timestamp.try_parse_http_date("6Nov199408:49:37GMT")))
    var bad_rfc5322 = List[String]()
    bad_rfc5322.append("Foo, 06 Apr 2026 14:30:00 +0000")
    bad_rfc5322.append("6Apr202610:00+0000")
    for i in range(len(bad_rfc5322)):
        var raised = False
        try:
            _ = Timestamp.parse_rfc2822(bad_rfc5322[i])
        except:
            raised = True
        assert_true(raised)

    # Non-raising try_parse_http_date
    assert_false(Bool(Timestamp.try_parse_http_date("not a date")))


def test_strftime_and_strptime() raises:
    var t = Timestamp.parse_rfc3339("2026-04-06T14:30:05.123456789Z")
    assert_equal(t.format("%Y-%m-%d %H:%M:%S"), "2026-04-06 14:30:05")
    assert_equal(t.format("%F %T %Z"), "2026-04-06 14:30:05 UTC")
    assert_equal(t.format("%a, %d %b %Y %I:%M %p"), "Mon, 06 Apr 2026 02:30 PM")
    assert_equal(t.format("%A %B %e"), "Monday April  6")
    assert_equal(t.format("%3f / %6f / %9f"), "123 / 123456 / 123456789")
    assert_equal(t.format("%z %:z %%"), "+0000 +00:00 %")
    assert_equal(t.format("%G-W%V-%u"), "2026-W15-1")

    # Round-trip strptime
    var p1 = Timestamp.parse(
        "Mon, 06 Apr 2026 10:30:05 -0400",
        "%a, %d %b %Y %H:%M:%S %z",
    )
    assert_equal(p1.format_iso8601(), "2026-04-06T14:30:05Z")

    var p2 = Timestamp.parse(
        "04/06/26 02:30:05 PM",
        "%m/%d/%y %I:%M:%S %p",
    )
    assert_equal(p2.format_iso8601(), "2026-04-06T14:30:05Z")

    var p3 = Timestamp.parse(
        "2026-04-06 14:30:05.123456",
        "%F %T.%f",
    )
    assert_equal(p3.usecs(), 123_456)

    # Midnight 12:00 AM vs Noon 12:00 PM
    var mid = Timestamp.parse("2026-04-06 12:00 AM", "%F %I:%M %p")
    assert_equal(mid.time().hour(), 0)
    var noon = Timestamp.parse("2026-04-06 12:00 PM", "%F %I:%M %p")
    assert_equal(noon.time().hour(), 12)


def main() raises:
    test_rfc3339_and_iso8601_valid_vectors()
    test_rfc3339_invalid_vectors()
    test_http_date_and_rfc2822()
    test_strftime_and_strptime()
    print("All codec tests passed.")
