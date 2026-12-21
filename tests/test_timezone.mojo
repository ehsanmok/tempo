"""Exhaustive tests for Offset, RFC 8536 TZif, POSIX TZ rules, TimeZone, and ZonedDateTime.

Run with:

    mojo -I . tests/test_timezone.mojo

or via pixi:

    pixi run test-timezone
"""

from std.testing import assert_equal, assert_false, assert_true
from tempo import (
    Date,
    DateTime,
    Disambiguation,
    Duration,
    Offset,
    Time,
    TimeZone,
    Timestamp,
    ZonedDateTime,
)
from tempo.tzif import PosixTzRule, TzifData


def test_offset() raises:
    assert_equal(Offset.utc().total_secs(), 0)
    assert_equal(Offset.utc().format_iso8601(z_for_utc=True), "Z")
    assert_equal(Offset.utc().format_iso8601(), "+00:00")
    assert_equal(Offset.from_hours(-5).format_iso8601(), "-05:00")
    assert_equal(Offset.from_hours_minutes(5, 30).format_iso8601(), "+05:30")
    assert_equal(Offset.from_hours_minutes(-3, -30).format_iso8601(), "-03:30")
    assert_equal(Offset.from_secs(3661).format_iso8601(), "+01:01:01")

    # Sign mismatch in from_hours_minutes rejected
    var mismatch = False
    try:
        _ = Offset.from_hours_minutes(-5, 30)
    except:
        mismatch = True
    assert_true(mismatch)

    # Parse, try_parse, comptime
    assert_equal(Offset.parse("Z"), Offset.utc())
    assert_equal(Offset.parse("+05:30").total_secs(), 5 * 3600 + 1800)
    assert_equal(Offset.parse("-0400").total_secs(), -4 * 3600)
    assert_equal(Offset.parse("+01:02:03").total_secs(), 3723)
    assert_false(Bool(Offset.try_parse("+24:00")))
    assert_false(Bool(Offset.try_parse("+00:60")))
    assert_false(Bool(Offset.try_parse("UTC")))

    comptime IST = Offset.parse_comptime["+05:30"]()
    assert_equal(IST.total_secs(), 19_800)


def test_posix_tz_rules() raises:
    # Northern hemisphere US rule
    var us = PosixTzRule.parse("EST5EDT,M3.2.0,M11.1.0")
    assert_true(us.has_dst)
    assert_equal(us.std_offset, -18_000)
    assert_equal(us.dst_offset, -14_400)
    assert_equal(us.std_abbrev, "EST")
    assert_equal(us.dst_abbrev, "EDT")

    # 2050-01-15T12:00:00Z -> EST (-05:00)
    var winter_2050 = Timestamp.parse_rfc3339("2050-01-15T12:00:00Z")
    var w_info = us.resolve(winter_2050.unix_secs())
    assert_equal(w_info.offset.total_secs(), -18_000)
    assert_false(w_info.is_dst)
    assert_equal(w_info.abbrev, "EST")

    # 2050-07-15T12:00:00Z -> EDT (-04:00)
    var summer_2050 = Timestamp.parse_rfc3339("2050-07-15T12:00:00Z")
    var s_info = us.resolve(summer_2050.unix_secs())
    assert_equal(s_info.offset.total_secs(), -14_400)
    assert_true(s_info.is_dst)
    assert_equal(s_info.abbrev, "EDT")

    # Southern hemisphere New Zealand rule (DST crosses Dec->Jan)
    var nz = PosixTzRule.parse("NZST-12NZDT,M9.5.0,M4.1.0/3")
    var nz_jan = nz.resolve(
        Timestamp.parse_rfc3339("2050-01-15T00:00:00Z").unix_secs()
    )
    assert_true(nz_jan.is_dst)
    assert_equal(nz_jan.offset.total_secs(), 13 * 3600)

    var nz_jul = nz.resolve(
        Timestamp.parse_rfc3339("2050-07-15T00:00:00Z").unix_secs()
    )
    assert_false(nz_jul.is_dst)
    assert_equal(nz_jul.offset.total_secs(), 12 * 3600)

    # Angle-bracket quoted abbreviation (RFC 8536)
    var ist = PosixTzRule.parse("<+0530>-5:30")
    assert_false(ist.has_dst)
    assert_equal(ist.std_abbrev, "+0530")
    assert_equal(ist.std_offset, 19_800)


def _append_be32(mut out: List[UInt8], val: Int32):
    var u = UInt32(val)
    out.append(UInt8((u >> 24) & 0xFF))
    out.append(UInt8((u >> 16) & 0xFF))
    out.append(UInt8((u >> 8) & 0xFF))
    out.append(UInt8(u & 0xFF))


def _build_synthetic_tzif_v1() -> List[UInt8]:
    """Minimal valid TZif v1 buffer with 1 transition at t=1000: +01:00 -> +02:00 DST.
    """
    var b = List[UInt8]()
    b.append(84)
    b.append(90)
    b.append(105)
    b.append(102)
    for _ in range(16):
        b.append(0)
    _append_be32(b, 0)  # isutcnt
    _append_be32(b, 0)  # isstdcnt
    _append_be32(b, 0)  # leapcnt
    _append_be32(b, 1)  # timecnt = 1
    _append_be32(b, 2)  # typecnt = 2
    _append_be32(b, 8)  # charcnt = 8 ("STD\0DST\0")

    _append_be32(b, 1000)
    b.append(1)

    _append_be32(b, 3600)
    b.append(0)
    b.append(0)
    _append_be32(b, 7200)
    b.append(1)
    b.append(4)

    b.append(83)
    b.append(84)
    b.append(68)
    b.append(0)
    b.append(68)
    b.append(83)
    b.append(84)
    b.append(0)
    return b^


def test_synthetic_tzif_v1() raises:
    var raw = _build_synthetic_tzif_v1()
    var tz = TimeZone.from_tzif_bytes("Test/SyntheticV1", raw)
    var before = tz.info_at(Timestamp.from_unix_secs(999))
    assert_equal(before.offset.total_secs(), 3600)
    assert_false(before.is_dst)
    assert_equal(before.abbrev, "STD")

    var at = tz.info_at(Timestamp.from_unix_secs(1000))
    assert_equal(at.offset.total_secs(), 7200)
    assert_true(at.is_dst)
    assert_equal(at.abbrev, "DST")

    # Bad magic fails cleanly
    var bad = List[UInt8]()
    for _ in range(44):
        bad.append(0)
    var raised = False
    try:
        _ = TzifData.parse(bad)
    except:
        raised = True
    assert_true(raised)

    # RFC 8536 §3.1/§3.2 adversarial malformed TZif payloads rejected
    # 1. Unknown version byte ('9')
    var bad_ver = raw.copy()
    bad_ver[4] = 57
    var r_ver = False
    try:
        _ = TzifData.parse(bad_ver)
    except:
        r_ver = True
    assert_true(r_ver)

    # 2. Overflowing u32::MAX header count (timecnt = 0xFFFFFFFF)
    var bad_ovf = raw.copy()
    bad_ovf[32] = 0xFF
    bad_ovf[33] = 0xFF
    bad_ovf[34] = 0xFF
    bad_ovf[35] = 0xFF
    var r_ovf = False
    try:
        _ = TzifData.parse(bad_ovf)
    except:
        r_ovf = True
    assert_true(r_ovf)

    # 3. Invalid isdst byte (2)
    var bad_dst = raw.copy()
    bad_dst[44 + 4 + 1 + 4] = 2
    var r_dst = False
    try:
        _ = TzifData.parse(bad_dst)
    except:
        r_dst = True
    assert_true(r_dst)

    # 4. Forbidden Int32.MIN utoff (-2^31)
    var bad_utoff = raw.copy()
    bad_utoff[44 + 4 + 1 + 0] = 0x80
    bad_utoff[44 + 4 + 1 + 1] = 0x00
    bad_utoff[44 + 4 + 1 + 2] = 0x00
    bad_utoff[44 + 4 + 1 + 3] = 0x00
    var r_utoff = False
    try:
        _ = TzifData.parse(bad_utoff)
    except:
        r_utoff = True
    assert_true(r_utoff)


def test_system_iana_zones() raises:
    var ny = TimeZone.load("America/New_York")
    assert_equal(ny.name(), "America/New_York")

    # Winter 2026-01-15 -> EST (-05:00)
    var jan = Timestamp.parse_rfc3339("2026-01-15T12:00:00Z")
    var jan_zdt = ZonedDateTime.from_timestamp(jan, ny)
    assert_equal(jan_zdt.offset().total_secs(), -5 * 3600)
    assert_equal(jan_zdt.abbrev(), "EST")
    assert_false(jan_zdt.is_dst())
    assert_equal(
        jan_zdt.format_rfc9557(), "2026-01-15T07:00:00-05:00[America/New_York]"
    )

    # Summer 2026-07-15 -> EDT (-04:00)
    var jul = Timestamp.parse_rfc3339("2026-07-15T12:00:00Z")
    var jul_zdt = ZonedDateTime.from_timestamp(jul, ny)
    assert_equal(jul_zdt.offset().total_secs(), -4 * 3600)
    assert_equal(jul_zdt.abbrev(), "EDT")
    assert_true(jul_zdt.is_dst())
    assert_equal(
        jul_zdt.format_rfc9557(), "2026-07-15T08:00:00-04:00[America/New_York]"
    )

    # Post-2038 DST via POSIX TZ footer in TZif v2/v3!
    var jul_2050 = ZonedDateTime.from_timestamp(
        Timestamp.parse_rfc3339("2050-07-15T12:00:00Z"), ny
    )
    assert_equal(jul_2050.offset().total_secs(), -4 * 3600)
    assert_true(jul_2050.is_dst())

    # Asia/Tokyo (no DST, +09:00)
    var tokyo = TimeZone.load("Asia/Tokyo")
    assert_equal(
        ZonedDateTime.from_timestamp(jul, tokyo).offset().total_secs(), 9 * 3600
    )
    assert_equal(ZonedDateTime.from_timestamp(jul, tokyo).abbrev(), "JST")

    # Asia/Kolkata (half-hour +05:30, no DST)
    var kolkata = TimeZone.load("Asia/Kolkata")
    assert_equal(
        ZonedDateTime.from_timestamp(jul, kolkata).offset().total_secs(),
        5 * 3600 + 1800,
    )

    # Europe/London (GMT in Jan, BST in Jul)
    var london = TimeZone.load("Europe/London")
    assert_equal(
        ZonedDateTime.from_timestamp(jan, london).offset().total_secs(), 0
    )
    assert_equal(
        ZonedDateTime.from_timestamp(jul, london).offset().total_secs(), 3600
    )
    assert_equal(ZonedDateTime.from_timestamp(jul, london).abbrev(), "BST")

    # Australia/Lord_Howe (30-minute DST shift: +11:00 in Jan, +10:30 in Jul!)
    var lh = TimeZone.load("Australia/Lord_Howe")
    assert_equal(
        ZonedDateTime.from_timestamp(jan, lh).offset().total_secs(), 11 * 3600
    )
    assert_equal(
        ZonedDateTime.from_timestamp(jul, lh).offset().total_secs(),
        10 * 3600 + 1800,
    )

    # System local timezone loads cleanly
    var loc = TimeZone.local()
    var now_local = ZonedDateTime.now(loc)
    assert_true(now_local.timestamp().unix_secs() > 1_577_836_800)


def test_dst_gap_and_fold_disambiguation() raises:
    var ny = TimeZone.load("America/New_York")

    # 1. Spring-forward GAP: 2026-03-08 02:00 EST -> 03:00 EDT.
    #    02:30 does not exist!
    var gap_dt = DateTime.new(2026, 3, 8, 2, 30, 0)

    var g_compat = ZonedDateTime.from_civil(
        gap_dt, ny, Disambiguation.COMPATIBLE
    )
    assert_equal(g_compat.offset().total_secs(), -4 * 3600)
    assert_equal(g_compat.hour(), 3)
    assert_equal(g_compat.minute(), 30)

    var g_later = ZonedDateTime.from_civil(gap_dt, ny, Disambiguation.LATER)
    assert_equal(g_later.timestamp(), g_compat.timestamp())

    var g_earlier = ZonedDateTime.from_civil(gap_dt, ny, Disambiguation.EARLIER)
    assert_equal(g_earlier.offset().total_secs(), -5 * 3600)
    assert_equal(g_earlier.hour(), 1)
    assert_equal(g_earlier.minute(), 30)

    var gap_rejected = False
    try:
        _ = ZonedDateTime.from_civil(gap_dt, ny, Disambiguation.REJECT)
    except:
        gap_rejected = True
    assert_true(gap_rejected)

    # 2. Fall-back FOLD: 2026-11-01 02:00 EDT -> 01:00 EST.
    #    01:30 occurs TWICE (first at -04:00 EDT, second at -05:00 EST).
    var fold_dt = DateTime.new(2026, 11, 1, 1, 30, 0)

    var f_compat = ZonedDateTime.from_civil(
        fold_dt, ny, Disambiguation.COMPATIBLE
    )
    assert_equal(f_compat.offset().total_secs(), -4 * 3600)
    assert_equal(f_compat.abbrev(), "EDT")

    var f_earlier = ZonedDateTime.from_civil(
        fold_dt, ny, Disambiguation.EARLIER
    )
    assert_equal(f_earlier.timestamp(), f_compat.timestamp())

    var f_later = ZonedDateTime.from_civil(fold_dt, ny, Disambiguation.LATER)
    assert_equal(f_later.offset().total_secs(), -5 * 3600)
    assert_equal(f_later.abbrev(), "EST")
    assert_equal(
        f_later.timestamp() - f_earlier.timestamp(), Duration.from_hours(1)
    )

    var fold_rejected = False
    try:
        _ = ZonedDateTime.from_civil(fold_dt, ny, Disambiguation.REJECT)
    except:
        fold_rejected = True
    assert_true(fold_rejected)


def test_physical_vs_civil_dst_arithmetic_and_rfc9557() raises:
    var ny = TimeZone.load("America/New_York")
    # 2026-03-07 12:00 EST (day before spring-forward)
    var before = ZonedDateTime.from_civil(
        DateTime.new(2026, 3, 7, 12, 0, 0), ny
    )

    # Physical + 24h crosses the 23-hour day -> lands at 13:00 EDT!
    var phys = before + Duration.from_hours(24)
    assert_equal(phys.hour(), 13)
    assert_equal(phys.abbrev(), "EDT")

    # Civil add_days(1) preserves wall-clock 12:00 -> 23 physical hours elapsed!
    var civ = before.add_days(1)
    assert_equal(civ.hour(), 12)
    assert_equal(civ.abbrev(), "EDT")
    assert_equal(civ.timestamp() - before.timestamp(), Duration.from_hours(23))

    # RFC 9557 IXDTF round-trip
    var ixdtf = civ.format_rfc9557()
    assert_equal(ixdtf, "2026-03-08T12:00:00-04:00[America/New_York]")
    var parsed = ZonedDateTime.parse_rfc9557(ixdtf)
    assert_equal(parsed.timestamp(), civ.timestamp())
    assert_equal(parsed.timezone().name(), "America/New_York")

    # RFC 9557 §4.3: 'Z' and '-00:00' project UTC instant into bracketed zone
    var z_proj = ZonedDateTime.parse_rfc9557(
        "2026-07-15T12:00:00Z[America/New_York]"
    )
    assert_equal(z_proj.hour(), 8)
    assert_equal(z_proj.offset().total_secs(), -4 * 3600)

    var neg0_proj = ZonedDateTime.parse_rfc9557(
        "2026-07-15T12:00:00-00:00[!America/New_York][u-ca=iso8601][foo=bar]"
    )
    assert_equal(neg0_proj.timestamp(), z_proj.timestamp())
    assert_equal(neg0_proj.hour(), 8)

    # RFC 9557 §3.1: critical recognized tag accepted; critical unknown tag rejected
    var crit_ok = ZonedDateTime.parse_rfc9557(
        "2026-07-15T08:00:00-04:00[!America/New_York][!u-ca=iso8601]"
    )
    assert_equal(crit_ok.timestamp(), z_proj.timestamp())

    var crit_bad = False
    try:
        _ = ZonedDateTime.parse_rfc9557(
            "2026-07-15T08:00:00-04:00[America/New_York][!u-ca=hebrew]"
        )
    except:
        crit_bad = True
    assert_true(crit_bad)

    var crit_unknown = False
    try:
        _ = ZonedDateTime.parse_rfc9557(
            "2026-07-15T08:00:00-04:00[America/New_York][!x-custom=1]"
        )
    except:
        crit_unknown = True
    assert_true(crit_unknown)

    # Inconsistent explicit numeric offset in IXDTF raises
    var bad_off = False
    try:
        _ = ZonedDateTime.parse_rfc9557(
            "2026-03-08T12:00:00-05:00[America/New_York]"
        )
    except:
        bad_off = True
    assert_true(bad_off)


def test_path_traversal_rejected() raises:
    var bad_names = List[String]()
    bad_names.append("")
    bad_names.append("../etc/passwd")
    bad_names.append("America/../../etc/passwd")
    bad_names.append("/etc/passwd")
    bad_names.append("America\\New_York")
    bad_names.append("./UTC")
    bad_names.append("America//New_York")
    bad_names.append("America/New_York/")
    bad_names.append("America/New York")

    for i in range(len(bad_names)):
        var raised = False
        try:
            _ = TimeZone.load(bad_names[i])
        except:
            raised = True
        assert_true(raised)


def test_adversarial_posix_and_rfc9557() raises:
    # Adversarial: POSIX TZ offsets beyond ±23:59:59 MUST raise (Offset invariant)
    var bad_posix = List[String]()
    bad_posix.append("BAD+24:00")
    bad_posix.append("BAD-24:00")
    bad_posix.append(
        "BAD-23:30DST,M3.2.0,M11.1.0"
    )  # dst_offset = +24:30 > 86399
    for i in range(len(bad_posix)):
        var raised = False
        try:
            _ = PosixTzRule.parse(bad_posix[i])
        except:
            raised = True
        assert_true(raised)

    # Adversarial: RFC 9557 §3.1 bracketed numeric offset must be strictly ±HH:MM
    var bad_ixdtf = List[String]()
    bad_ixdtf.append("2026-07-04T12:00:00Z[+0530]")
    bad_ixdtf.append("2026-07-04T12:00:00Z[+05:30:00]")
    bad_ixdtf.append("2026-07-04T12:00:00+0530[+05:30]")
    for i in range(len(bad_ixdtf)):
        var raised = False
        try:
            _ = ZonedDateTime.parse_rfc9557(bad_ixdtf[i])
        except:
            raised = True
        assert_true(raised)

    # Adversarial: RFC 8536 §3.2 TZif designation array must end with NUL
    var bad_tzif = List[UInt8](capacity=54)
    bad_tzif.append(84)  # 'T'
    bad_tzif.append(90)  # 'Z'
    bad_tzif.append(105)  # 'i'
    bad_tzif.append(102)  # 'f'
    bad_tzif.append(0)  # v1
    for _ in range(15):
        bad_tzif.append(0)
    # isut=0, isstd=0, leap=0, timecnt=0, typecnt=1, charcnt=4
    for _ in range(16):
        bad_tzif.append(0)
    bad_tzif.append(0)
    bad_tzif.append(0)
    bad_tzif.append(0)
    bad_tzif.append(1)
    bad_tzif.append(0)
    bad_tzif.append(0)
    bad_tzif.append(0)
    bad_tzif.append(4)
    # 1 ttinfo: utoff=0, isdst=0, desig=0
    for _ in range(6):
        bad_tzif.append(0)
    # chars = "UTCX" (missing trailing NUL)
    bad_tzif.append(85)
    bad_tzif.append(84)
    bad_tzif.append(67)
    bad_tzif.append(88)
    var tzif_err = False
    try:
        _ = TzifData.parse(bad_tzif)
    except:
        tzif_err = True
    assert_true(tzif_err)


def main() raises:
    test_offset()
    test_posix_tz_rules()
    test_synthetic_tzif_v1()
    test_system_iana_zones()
    test_dst_gap_and_fold_disambiguation()
    test_physical_vs_civil_dst_arithmetic_and_rfc9557()
    test_path_traversal_rejected()
    test_adversarial_posix_and_rfc9557()
    print("All timezone & ZonedDateTime tests passed.")
