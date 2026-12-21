"""Core usage tour for tempo v1.0.0.

Demonstrates Timestamp, Duration, civil Date/Time/DateTime, RFC 3339 & HTTP
codecs, compile-time parsing, and strftime/strptime formatting.

Run with:

    mojo -I . examples/example.mojo

or via pixi:

    pixi run example
"""

from tempo import Date, DateTime, Duration, Offset, Time, Timestamp, Weekday


def section(name: String):
    print("\n--- " + name + " ---")


def main() raises:
    print("=" * 60)
    print("tempo v1.0.0 — Core Usage Tour")
    print("=" * 60)

    section("Current UTC time (nanosecond precision)")
    var now = Timestamp.now()
    print("ISO 8601:       ", now.format_iso8601())
    print("HTTP-date:      ", now.format_http_date())
    print("Unix seconds:   ", now.unix_secs())
    print("Unix nanos:     ", now.unix_ns())

    section("SIMD RFC 3339 & HTTP-date parsing")
    var rfc = Timestamp.parse_rfc3339("2026-04-06T20:00:00.123456789+05:30")
    print("Normalized UTC: ", rfc)
    print("Subsec nanos:   ", rfc.nsecs())

    var http_ts = Timestamp.parse_http_date("Sun, 06 Nov 1994 08:49:37 GMT")
    print("HTTP -> ISO:    ", http_ts)

    # Zero-cost compile-time parsing
    comptime RELEASE = Timestamp.parse_comptime["2026-12-21T00:00:00Z"]()
    print("Comptime ts:    ", RELEASE)

    section("Duration factories, parsing & ISO 8601")
    var timeout = Duration.parse("2m30s500ms")
    print("Compact:        ", timeout)
    print("ISO 8601:       ", timeout.format_iso8601())
    print("Millis:         ", timeout.millis())
    print("Doubled:        ", timeout * 2)

    section("Civil calendar types (naive Date, Time, DateTime)")
    var jan31 = Date.new(2026, 1, 31)
    print("Date:           ", jan31, "(" + jan31.weekday().full_name() + ")")
    print("+1 month clamp: ", jan31.add_months(1))
    print("Next Monday:    ", jan31.next_weekday(Weekday.MONDAY))
    var iw = jan31.iso_week()
    print("ISO week:        " + String(iw[0]) + "-W" + String(iw[1]))

    var meeting = DateTime(jan31, Time.new(14, 30, 0))
    print("Civil DateTime: ", meeting)

    section("Custom strftime / strptime")
    print("Formatted:      ", rfc.format("%a, %d %b %Y %I:%M %p %Z"))
    var custom = Timestamp.parse(
        "04/06/26 02:30:05 PM +0000", "%m/%d/%y %I:%M:%S %p %z"
    )
    print("Parsed custom:  ", custom)

    print("\n" + "=" * 60)
    print("All core examples completed successfully.")
    print("=" * 60)
