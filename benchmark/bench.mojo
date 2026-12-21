"""Comprehensive runtime throughput benchmarks for tempo v1.0.0.

All inputs are held in runtime values guarded by `clobber_memory()` and
`keep()` so LLVM cannot constant-fold away any work.

Run with:

    mojo -I . benchmark/bench.mojo

or via pixi:

    pixi run bench
"""

from std.benchmark import Bench, BenchConfig, BenchId, clobber_memory, keep
from tempo import (
    Date,
    DateTime,
    Duration,
    Instant,
    TimeZone,
    Timestamp,
    ZonedDateTime,
)
from tempo._calendar import days_to_ymd, ymd_to_days


def main() raises:
    var bench = Bench(BenchConfig(max_iters=50_000))

    # =========================================================================
    # Clocks (POSIX clock_gettime vDSO)
    # =========================================================================

    @always_inline
    def bench_ts_now() raises:
        var t = Timestamp.now()
        keep(t._secs)

    bench.bench_function(bench_ts_now, BenchId("clock", "Timestamp.now"))

    @always_inline
    def bench_ts_now_coarse() raises:
        var t = Timestamp.now_coarse()
        keep(t._secs)

    bench.bench_function(
        bench_ts_now_coarse, BenchId("clock", "Timestamp.now_coarse")
    )

    @always_inline
    def bench_instant_now() raises:
        var t = Instant.now()
        keep(t._secs)

    bench.bench_function(bench_instant_now, BenchId("clock", "Instant.now"))

    # =========================================================================
    # Parsing (SIMD RFC 3339, HTTP-date, Duration) — runtime Strings!
    # =========================================================================

    var iso_utc = String("2026-04-06T14:30:00Z")
    var iso_frac_off = String("2026-04-06T20:00:00.123456789+05:30")
    var http_str = String("Mon, 06 Apr 2026 14:30:00 GMT")
    var dur_str = String("2h30m45s")

    @always_inline
    def bench_parse_rfc3339_utc() raises {imm iso_utc}:
        clobber_memory()
        var t = Timestamp.parse_rfc3339(iso_utc)
        keep(t._secs)

    bench.bench_function(
        bench_parse_rfc3339_utc, BenchId("parse", "parse_rfc3339 (UTC)")
    )

    @always_inline
    def bench_parse_rfc3339_full() raises {imm iso_frac_off}:
        clobber_memory()
        var t = Timestamp.parse_rfc3339(iso_frac_off)
        keep(t._secs)

    bench.bench_function(
        bench_parse_rfc3339_full,
        BenchId("parse", "parse_rfc3339 (frac+offset)"),
    )

    @always_inline
    def bench_parse_http_date() raises {imm http_str}:
        clobber_memory()
        var t = Timestamp.parse_http_date(http_str)
        keep(t._secs)

    bench.bench_function(
        bench_parse_http_date, BenchId("parse", "parse_http_date")
    )

    @always_inline
    def bench_parse_duration() raises {imm dur_str}:
        clobber_memory()
        var d = Duration.parse(dur_str)
        keep(d._secs)

    bench.bench_function(
        bench_parse_duration, BenchId("parse", "Duration.parse")
    )

    # =========================================================================
    # Formatting (SSO String & zero-alloc stack buffers)
    # =========================================================================

    var fmt_ts = Timestamp.from_unix_secs(1_775_485_800)  # 2026-04-06T14:30:00Z
    var fmt_dur = (
        Duration.from_hours(2)
        + Duration.from_minutes(30)
        + Duration.from_secs(45)
    )

    @always_inline
    def bench_format_iso_string() raises {imm fmt_ts}:
        clobber_memory()
        var s = fmt_ts.format_iso8601()
        keep(s.as_bytes().unsafe_ptr())

    bench.bench_function(
        bench_format_iso_string, BenchId("format", "format_iso8601 (String)")
    )

    @always_inline
    def bench_format_iso_bytes() raises {imm fmt_ts}:
        clobber_memory()
        var res = fmt_ts.to_iso8601_bytes()
        keep(res[1])

    bench.bench_function(
        bench_format_iso_bytes, BenchId("format", "to_iso8601_bytes (0-alloc)")
    )

    @always_inline
    def bench_format_http_date() raises {imm fmt_ts}:
        clobber_memory()
        var s = fmt_ts.format_http_date()
        keep(s.as_bytes().unsafe_ptr())

    bench.bench_function(
        bench_format_http_date, BenchId("format", "format_http_date")
    )

    @always_inline
    def bench_format_http_bytes() raises {imm fmt_ts}:
        clobber_memory()
        var b = fmt_ts.to_http_date_bytes()
        keep(b[0])

    bench.bench_function(
        bench_format_http_bytes,
        BenchId("format", "to_http_date_bytes (0-alloc)"),
    )

    @always_inline
    def bench_format_duration() raises {imm fmt_dur}:
        clobber_memory()
        var s = String(fmt_dur)
        keep(s.as_bytes().unsafe_ptr())

    bench.bench_function(
        bench_format_duration, BenchId("format", "String(Duration)")
    )

    # =========================================================================
    # Calendar math, Arithmetic & Hashing
    # =========================================================================

    var day_num: Int64 = 20_549
    var da = Duration.from_hours(1)
    var db = Duration.from_minutes(30)
    var shift = Duration.from_days(1)
    var ts_b = fmt_ts + shift

    @always_inline
    def bench_days_to_ymd() raises {imm day_num}:
        clobber_memory()
        var ymd = days_to_ymd(day_num)
        keep(ymd[0])

    bench.bench_function(
        bench_days_to_ymd, BenchId("calendar", "days_to_ymd (EAF)")
    )

    @always_inline
    def bench_ymd_to_days() raises:
        clobber_memory()
        var d = ymd_to_days(2026, 4, 6)
        keep(d)

    bench.bench_function(
        bench_ymd_to_days, BenchId("calendar", "ymd_to_days (EAF)")
    )

    @always_inline
    def bench_dur_add() raises {imm da, imm db}:
        clobber_memory()
        var d = da + db
        keep(d._secs)

    bench.bench_function(
        bench_dur_add, BenchId("arithmetic", "Duration.__add__")
    )

    @always_inline
    def bench_ts_add() raises {imm fmt_ts, imm shift}:
        clobber_memory()
        var t = fmt_ts + shift
        keep(t._secs)

    bench.bench_function(
        bench_ts_add, BenchId("arithmetic", "Timestamp.__add__")
    )

    @always_inline
    def bench_ts_since() raises {imm fmt_ts, imm ts_b}:
        clobber_memory()
        var d = ts_b.since(fmt_ts)
        keep(d._secs)

    bench.bench_function(
        bench_ts_since, BenchId("arithmetic", "Timestamp.since")
    )

    @always_inline
    def bench_ts_hash() raises {imm fmt_ts}:
        clobber_memory()
        var h = hash(fmt_ts)
        keep(h)

    bench.bench_function(bench_ts_hash, BenchId("hash", "hash(Timestamp)"))

    # =========================================================================
    # IANA TimeZone (TZif binary search & post-2038 POSIX rule)
    # =========================================================================

    var ny = TimeZone.load("America/New_York")
    var ts_2050 = Timestamp.parse_rfc3339("2050-07-15T12:00:00Z")

    @always_inline
    def bench_tz_offset_at() raises {imm ny, imm fmt_ts}:
        clobber_memory()
        var off = ny.offset_at(fmt_ts)
        keep(off.total_secs())

    bench.bench_function(
        bench_tz_offset_at, BenchId("timezone", "TimeZone.offset_at (TZif)")
    )

    @always_inline
    def bench_tz_offset_2050() raises {imm ny, imm ts_2050}:
        clobber_memory()
        var off = ny.offset_at(ts_2050)
        keep(off.total_secs())

    bench.bench_function(
        bench_tz_offset_2050,
        BenchId("timezone", "TimeZone.offset_at (POSIX 2050)"),
    )

    @always_inline
    def bench_zdt_from_ts() raises {imm ny, imm fmt_ts}:
        clobber_memory()
        var zdt = ZonedDateTime.from_timestamp(fmt_ts, ny)
        keep(zdt.offset().total_secs())

    bench.bench_function(
        bench_zdt_from_ts,
        BenchId("timezone", "ZonedDateTime.from_timestamp"),
    )

    print(bench)
