"""IANA timezone, DST disambiguation, and RFC 9557 IXDTF examples.

Run with:

    mojo -I . examples/timezones.mojo

or via pixi:

    pixi run example-timezones
"""

from tempo import (
    DateTime,
    Disambiguation,
    Duration,
    TimeZone,
    Timestamp,
    ZonedDateTime,
)


def main() raises:
    print("=" * 60)
    print("tempo v1.0.0 — IANA TimeZones & DST")
    print("=" * 60)

    var ny = TimeZone.load("America/New_York")
    var tokyo = TimeZone.load("Asia/Tokyo")
    var london = TimeZone.load("Europe/London")
    var local = TimeZone.local()

    # Convert a UTC instant across global zones
    var instant = Timestamp.parse_rfc3339("2026-07-15T12:00:00Z")
    var ny_dt = ZonedDateTime.from_timestamp(instant, ny)
    var tokyo_dt = ny_dt.in_zone(tokyo)
    var london_dt = ny_dt.in_zone(london)

    print("UTC:      ", instant)
    print("New York: ", ny_dt.format_rfc9557(), "(" + ny_dt.abbrev() + ")")
    print(
        "London:   ", london_dt.format_rfc9557(), "(" + london_dt.abbrev() + ")"
    )
    print(
        "Tokyo:    ", tokyo_dt.format_rfc9557(), "(" + tokyo_dt.abbrev() + ")"
    )
    print("Local now:", ZonedDateTime.now(local).format_rfc9557())

    # Physical duration (+24h) vs civil calendar addition (+1 day) across spring-forward
    print(
        "\n--- Crossing spring-forward DST (2026-03-08 in America/New_York) ---"
    )
    var noon_before = ZonedDateTime.from_civil(
        DateTime.new(2026, 3, 7, 12, 0, 0), ny
    )
    var plus_24h = noon_before + Duration.from_hours(24)
    var plus_1day = noon_before.add_days(1)
    print("Start:         ", noon_before)
    print("+ 24h physical:", plus_24h)
    print(
        "+ 1d civil:    ", plus_1day, "(elapsed:", plus_1day - noon_before, ")"
    )

    # Disambiguating a spring-forward gap (02:30 does not exist)
    print("\n--- Spring-forward gap (2026-03-08T02:30) ---")
    var gap = DateTime.new(2026, 3, 8, 2, 30, 0)
    print(
        "COMPATIBLE:    ",
        ZonedDateTime.from_civil(gap, ny, Disambiguation.COMPATIBLE),
    )
    print(
        "EARLIER:       ",
        ZonedDateTime.from_civil(gap, ny, Disambiguation.EARLIER),
    )

    # Disambiguating a fall-back fold (01:30 occurs twice)
    print("\n--- Fall-back fold (2026-11-01T01:30) ---")
    var fold = DateTime.new(2026, 11, 1, 1, 30, 0)
    var first = ZonedDateTime.from_civil(fold, ny, Disambiguation.EARLIER)
    var second = ZonedDateTime.from_civil(fold, ny, Disambiguation.LATER)
    print("First (EDT):   ", first)
    print("Second (EST):  ", second)

    # RFC 9557 IXDTF round-trip
    var wire = ny_dt.format_rfc9557()
    var roundtrip = ZonedDateTime.parse_rfc9557(wire)
    print("\nRFC 9557 round-trip OK:", roundtrip == ny_dt)
