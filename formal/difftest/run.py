#!/usr/bin/env python3
"""Differential testing: Lean 4 impl models (and specs) against compiled Mojo.

For every target in `targets.py`, this runner generates structured edge cases +
seeded fuzz inputs + saved regression vectors, runs both `tempo-oracle` (Lean 4)
and the compiled Mojo driver (`formal/difftest/drivers/dt_*.mojo`), and asserts
exact output agreement:

  drift   Mojo answer differs from Lean impl (transliteration drift or bug)
  spec    Lean impl differs from Lean spec (real bug candidate)
  harness BAD:... response from oracle or driver

Any mismatch is delta-minimized and appended to `regressions/<target>.txt`.
"""

import argparse
import hashlib
import json
import os
import random
import struct
import subprocess
import sys
import tempfile
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
FORMAL = HERE.parent
REPO = FORMAL.parent
sys.path[:0] = [str(HERE), str(FORMAL / "scripts")]

from targets import TARGETS  # noqa: E402

ORACLE = FORMAL / ".lake" / "build" / "bin" / "tempo-oracle"
WORK = FORMAL / ".lake" / "difftest"
DRIVERS = HERE / "drivers"
REGRESS = HERE / "regressions"


def sh(cmd, cwd=REPO):
    env = dict(os.environ)
    elan = str(Path.home() / ".elan" / "bin")
    if elan not in env.get("PATH", ""):
        env["PATH"] = f"{elan}:{env.get('PATH', '')}"
    r = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True, env=env)
    if r.returncode != 0:
        sys.stderr.write(r.stdout + r.stderr)
        raise SystemExit(f"difftest: command failed: {' '.join(map(str, cmd))}")
    return r.stdout


# ── Builds ──────────────────────────────────────────────────────────────────


def build_oracle():
    sh(["lake", "build", "tempo-oracle"], cwd=FORMAL)
    names = sh([str(ORACLE), "--list"]).split()
    if set(names) != set(TARGETS):
        raise SystemExit(
            f"difftest: Oracle/Registry.lean and targets.py disagree: "
            f"{sorted(set(names) ^ set(TARGETS))}"
        )


def _sources_digest(driver):
    h = hashlib.sha256()
    paths = [
        DRIVERS / f"{driver}.mojo",
        DRIVERS / "_dtio.mojo",
        *sorted((REPO / "tempo").rglob("*.mojo")),
    ]
    for p in paths:
        h.update(p.as_posix().encode() + p.read_bytes())
    return h.hexdigest()


def build_driver(driver):
    out = WORK / "bin" / driver
    stamp = out.with_suffix(".stamp")
    digest = _sources_digest(driver)
    if out.exists() and stamp.exists() and stamp.read_text() == digest:
        return out
    out.parent.mkdir(parents=True, exist_ok=True)
    sh(
        [
            "pixi",
            "run",
            "mojo",
            "build",
            "-I",
            ".",
            str(DRIVERS / f"{driver}.mojo"),
            "-o",
            str(out),
        ],
        cwd=REPO,
    )
    stamp.write_text(digest)
    return out


# ── Structured + Fuzz Input Generators ──────────────────────────────────────


def _mutate_bytes(r: random.Random, data: bytes) -> bytes:
    if not data:
        return bytes([r.randrange(128)])
    b = bytearray(data)
    op = r.randrange(4)
    if op == 0 and len(b) > 0:
        idx = r.randrange(len(b))
        b[idx] = r.choice([0, 32, 33, 43, 45, 46, 48, 57, 58, 61, 84, 90, 91, 93, 122, r.randrange(32, 127)])
    elif op == 1 and len(b) > 1:
        del b[r.randrange(len(b))]
    elif op == 2:
        b.insert(r.randrange(len(b) + 1), r.randrange(32, 127))
    else:
        b = b[: r.randrange(len(b))]
    return bytes(b)


def gen_calendar_ymd(r: random.Random, count: int) -> list[bytes]:
    out = []
    # Edge cases: leap years, century years, year 0, negative years, invalid dates
    fixed = [
        (1970, 1, 1, 1, 4),
        (1969, 12, 31, 5, 3),
        (2000, 2, 29, 2, 0),
        (1900, 2, 28, 1, 1),
        (1900, 2, 29, 1, 1),  # ERR non-leap century
        (2024, 2, 29, 5, 4),
        (2023, 2, 29, 1, 0),  # ERR
        (0, 1, 1, 1, 6),
        (0, 2, 29, 4, 2),
        (-1, 12, 31, 5, 5),
        (-4, 2, 29, 1, 0),
        (-100, 2, 29, 1, 0),  # ERR
        (-400, 2, 29, 1, 0),
        (9999, 12, 31, 5, 5),
        (-10000000, 1, 1, 1, 0),
        (10000000, 12, 31, 5, 6),
        (2026, 0, 1, 1, 0),   # ERR
        (2026, 13, 1, 1, 0),  # ERR
        (2026, 4, 31, 1, 0),  # ERR
        (2026, 1, 0, 1, 0),   # ERR
    ]
    for y, m, d, w, dow in fixed:
        out.append(struct.pack(">iBBBB", y, m, d, w, dow))
    while len(out) < count:
        y = r.choice([
            r.randint(-5000, 10000),
            r.randint(-10000000, 10000000),
            r.choice([-400, -100, -4, -1, 0, 1, 1900, 1969, 1970, 2000, 2024, 2100, 2400]),
        ])
        m = r.randint(1, 12) if r.random() < 0.85 else r.choice([0, 13, 99, 255])
        d = r.randint(1, 31) if r.random() < 0.9 else r.choice([0, 32, 99])
        w = r.randint(1, 5)
        dow = r.randint(0, 6)
        out.append(struct.pack(">iBBBB", y, m, d, w, dow))
    return out[:count]


def gen_duration_arith(r: random.Random, count: int) -> list[bytes]:
    out = []
    fixed = [
        (0, 0, 0, 0),
        (0, 1, 0, -1),
        (0, -1, 0, 1),
        (0, -999999999, 0, -1),
        (0, 999999999, 0, 1),
        (-1, 500000000, 1, -500000000),
        (-1, 1, -1, 999999999),
        (10, -2000000000, -10, 2000000000),
        (1000000000000, 999999999, -1000000000000, -999999999),
        (0, -2147483648, 0, 2147483647),
    ]
    for a_s, a_n, b_s, b_n in fixed:
        out.append(struct.pack(">qiqi", a_s, a_n, b_s, b_n))
    while len(out) < count:
        a_s = r.choice([0, -1, 1, -2, 2, r.randint(-1000000, 1000000), r.randint(-10**12, 10**12)])
        a_n = r.choice([0, 1, -1, 999999999, -999999999, 1000000000, -1000000000, r.randint(-2**31, 2**31 - 1)])
        b_s = r.choice([0, -1, 1, a_s, -a_s, r.randint(-1000000, 1000000)])
        b_n = r.choice([0, 1, -1, 999999999, -999999999, a_n, -a_n, r.randint(-2**31, 2**31 - 1)])
        out.append(struct.pack(">qiqi", a_s, a_n, b_s, b_n))
    return out[:count]


def gen_rfc3339_parse(r: random.Random, count: int) -> list[bytes]:
    seeds = [
        b"1970-01-01T00:00:00Z",
        b"0000-01-01T00:00:00Z",
        b"9999-12-31T23:59:59Z",
        b"2026-07-04t12:34:56z",
        b"2026-07-04 12:34:56+05:30",
        b"2026-07-04T12:34:56-00:00",
        b"2026-07-04T12:34:56.1Z",
        b"2026-07-04T12:34:56.123456789Z",
        b"2026-07-04T12:34:56.123456789999Z",
        b"2016-12-31T23:59:60Z",          # valid leap second
        b"2016-12-31T18:59:60-05:00",     # valid leap second (UTC 23:59:60)
        b"2017-01-01T00:59:60+01:00",     # valid leap second (UTC 23:59:60)
        b"2016-12-31T12:34:60Z",          # ERR invalid leap second
        b"2016-12-31T23:59:60-05:00",     # ERR invalid leap second (UTC 04:59:60)
        b"2016-12-31T23:58:60Z",          # ERR
        b"2024-02-29T00:00:00Z",          # valid leap day
        b"2023-02-29T00:00:00Z",          # ERR non-leap day
        b"2026-01-01T00:00:00.Z",         # ERR empty frac
        b"2026-01-01T00:00:00+24:00",     # ERR offset hour
        b"2026-01-01T00:00:00+00:60",     # ERR offset min
        b"2026-01-01T24:00:00Z",          # ERR hour 24
        b"2026-01-01T00:60:00Z",          # ERR min 60
        b"2026-01-01T00:00:61Z",          # ERR sec 61
        b"2026-01-01T00:00:00Z ",         # ERR trailing space
        b"2026-01-01T00:00:00",           # ERR missing tz
        b"2026-07-04T12:34:56+0530",      # ERR colonless ±HHMM forbidden by RFC 3339 §5.6
        b"",
    ]
    out = list(seeds)
    while len(out) < count:
        if r.random() < 0.55:
            y = r.randint(0, 9999)
            mo = r.randint(1, 12) if r.random() < 0.9 else r.choice([0, 13])
            d = r.randint(1, 31)
            h = r.randint(0, 23) if r.random() < 0.9 else 24
            mi = r.randint(0, 59) if r.random() < 0.9 else 60
            sec = r.choice([r.randint(0, 59), 60, 61]) if r.random() < 0.2 else r.randint(0, 59)
            sep = r.choice(["T", "t", " ", "X"]) if r.random() < 0.1 else r.choice(["T", "t", " "])
            frac = ""
            if r.random() < 0.45:
                nfrac = r.randint(0, 11)
                frac = "." + "".join(str(r.randint(0, 9)) for _ in range(nfrac))
            tz = r.choice([
                "Z", "z", "-00:00", "+00:00",
                f"{r.choice(['+', '-'])}{r.randint(0, 23):02d}:{r.randint(0, 59):02d}",
                "+24:00", "-05:60", "",
            ])
            s = f"{y:04d}-{mo:02d}-{d:02d}{sep}{h:02d}:{mi:02d}:{sec:02d}{frac}{tz}".encode()
            out.append(s)
        else:
            out.append(_mutate_bytes(r, r.choice(seeds)))
    return out[:count]


def gen_rfc3339_format(r: random.Random, count: int) -> list[bytes]:
    fixed = [
        -62167219200,   # 0000-01-01T00:00:00Z
        -62167219199,
        -1,
        0,
        1,
        86399,
        86400,
        951782400,      # 2000-02-29T00:00:00Z
        1775485800,
        253402300799,   # 9999-12-31T23:59:59Z
    ]
    out = [struct.pack(">q", v) for v in fixed]
    while len(out) < count:
        v = r.randint(-62167219200, 253402300799)
        out.append(struct.pack(">q", v))
    return out[:count]


def gen_rfc9557_parse(r: random.Random, count: int) -> list[bytes]:
    seeds = [
        b"2026-07-04T12:00:00Z",
        b"2026-07-04T12:00:00Z[UTC]",
        b"2026-07-04T12:00:00Z[!UTC]",
        b"2026-07-04T12:00:00Z[+05:30]",
        b"2026-07-04T12:00:00-00:00[+05:30]",
        b"2026-07-04T12:00:00+05:30[+05:30]",
        b"2026-07-04T12:00:00+05:30[!+05:30]",
        b"2026-07-04T12:00:00+02:00[+05:30]",     # ERR offset mismatch
        b"2026-07-04T12:00:00+00:00[UTC]",        # OK explicit +00:00 matches UTC
        b"2026-07-04T12:00:00+01:00[UTC]",        # ERR explicit +01:00 mismatches UTC
        b"2026-07-04T12:00:00Z[UTC][u-ca=iso8601]",
        b"2026-07-04T12:00:00Z[UTC][!u-ca=iso8601]",
        b"2026-07-04T12:00:00Z[UTC][!u-ca=gregory]",
        b"2026-07-04T12:00:00Z[UTC][!u-ca=hebrew]",   # ERR critical unknown cal
        b"2026-07-04T12:00:00Z[UTC][x-foo=bar-123]",  # OK non-critical
        b"2026-07-04T12:00:00Z[UTC][!x-foo=bar]",     # ERR critical unknown
        b"2026-07-04T12:00:00Z[u-ca=iso8601]",        # OK suffix without tz
        b"2026-07-04T12:00:00Z[u-ca=iso8601][UTC]",   # ERR tz after suffix
        b"2026-07-04T12:00:00Z[UTC][GMT]",            # ERR duplicate tz
        b"2026-07-04T12:00:00Z[]",                    # ERR empty
        b"2026-07-04T12:00:00Z[!]",                   # ERR empty critical
        b"2026-07-04T12:00:00Z[UTC",                  # ERR unclosed
        b"2026-07-04T12:00:00Z[UTC]extra",            # ERR trailing junk
        b"2026-07-04T12:00:00Z[../etc/passwd]",       # ERR path traversal
        b"2026-07-04T12:00:00Z[UTC][BadKey=val]",     # ERR uppercase key
        b"2026-07-04T12:00:00Z[UTC][k=val-]",         # ERR trailing dash in val
        b"2026-07-04T12:00:00Z[UTC][k=-val]",         # ERR leading dash in val
        b"2026-07-04T12:00:00Z[UTC][k=a--b]",         # ERR double dash in val
        b"2026-07-04T12:00:00Z[UTC][k=a_b]",          # ERR underscore in val
        b"2026-07-04T12:00:00Z[UTC][=val]",           # ERR empty key
        b"2026-07-04T12:00:00Z[UTC][k=]",             # ERR empty val
    ]
    out = list(seeds)
    zones = ["UTC", "Etc/UTC", "GMT", "+00:00", "+05:30", "-04:00", "+14:00", "-12:00", "No/SuchZone"]
    tags = [
        "[u-ca=iso8601]", "[!u-ca=iso8601]", "[!u-ca=gregory]", "[!u-ca=hebrew]",
        "[x-custom=abc-123]", "[!x-custom=abc]", "[_key=V1]", "[bad_val=a_b]",
        "[bad-dash=a-]", "[1bad=x]",
    ]
    while len(out) < count:
        if r.random() < 0.65:
            y = r.randint(1970, 2099)
            mo = r.randint(1, 12)
            d = r.randint(1, 28)
            h = r.randint(0, 23)
            mi = r.randint(0, 59)
            sec = r.randint(0, 59)
            off = r.choice(["Z", "z", "-00:00", "+00:00", "+05:30", "-04:00", "+02:00"])
            s = f"{y:04d}-{mo:02d}-{d:02d}T{h:02d}:{mi:02d}:{sec:02d}{off}"
            if r.random() < 0.85:
                crit = "!" if r.random() < 0.35 else ""
                s += f"[{crit}{r.choice(zones)}]"
            for _ in range(r.randint(0, 2)):
                s += r.choice(tags)
            out.append(s.encode())
        else:
            out.append(_mutate_bytes(r, r.choice(seeds)))
    return out[:count]


def gen_http_date_parse(r: random.Random, count: int) -> list[bytes]:
    seeds = [
        b"Sun, 06 Nov 1994 08:49:37 GMT",
        b"Thu, 01 Jan 1970 00:00:00 GMT",
        b"Sunday, 06-Nov-94 08:49:37 GMT",
        b"Sun Nov  6 08:49:37 1994",
        b"Sun Nov 16 08:49:37 1994",
        b"Sat, 31 Dec 2016 23:59:60 GMT",     # valid leap second
        b"Sat, 31 Dec 2016 12:00:60 GMT",     # ERR invalid leap second
        b"Sat Dec 31 23:59:60 2016",          # valid asctime leap second
        b"Sat Dec 31 12:00:60 2016",          # ERR invalid asctime leap second
        b"Sun, 06 Nov 1994 08:49:37 EST",     # ERR strict HTTP requires GMT
        b"Sun, 06 Nov 1994 08:49:37 +0000",   # ERR strict HTTP requires GMT
        b"Sun, 06 Nov 1994 08:49:37 UTC",     # ERR strict HTTP requires GMT
        b"Sun, 06 Nov 1994 08:49 GMT",        # ERR strict HTTP requires seconds
        b"Sun, 06 Nov 1994 08:49:37 GMT (UTC)",  # ERR strict HTTP forbids comments
        b"Thu, 29 Feb 2024 12:00:00 GMT",
        b"Wed, 29 Feb 2023 12:00:00 GMT",     # ERR non-leap
        b"XXX, 06 Nov 1994 08:49:37 GMT",     # ERR invalid weekday (RFC 9110 §5.6.7)
        b"ZZZ Nov  6 08:49:37 1994",          # ERR invalid asctime weekday
        b"",
    ]
    out = list(seeds)
    months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec", "Foo"]
    wds = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
    while len(out) < count:
        mode = r.randrange(4)
        mo = r.choice(months)
        d = r.randint(1, 31)
        h = r.randint(0, 23)
        mi = r.randint(0, 59)
        sec = r.choice([r.randint(0, 59), 60]) if r.random() < 0.1 else r.randint(0, 59)
        if mode == 0:
            y = r.randint(1970, 2099)
            tz = r.choice(["GMT", "GMT", "GMT", "EST", "+0000", "UTC"])
            out.append(f"{r.choice(wds)}, {d:02d} {mo} {y:04d} {h:02d}:{mi:02d}:{sec:02d} {tz}".encode())
        elif mode == 1:
            y2 = r.randint(0, 99)
            tz = r.choice(["GMT", "GMT", "EST"])
            out.append(f"Sunday, {d:02d}-{mo}-{y2:02d} {h:02d}:{mi:02d}:{sec:02d} {tz}".encode())
        elif mode == 2:
            y = r.randint(1970, 2099)
            ds = f" {d}" if d < 10 else f"{d}"
            out.append(f"{r.choice(wds)} {mo} {ds} {h:02d}:{mi:02d}:{sec:02d} {y:04d}".encode())
        else:
            out.append(_mutate_bytes(r, r.choice(seeds)))
    return out[:count]


def gen_rfc5322_parse(r: random.Random, count: int) -> list[bytes]:
    seeds = [
        b"Sun, 06 Nov 1994 08:49:37 GMT",
        b"Sun, 6 Nov 1994 08:49:37 +0530",
        b"06 Nov 1994 08:49:37 -0400",
        b"Sun, 06 Nov 1994 08:49 -0500",          # optional seconds
        b"Sun, 06 Nov 1994 08:49:37 -0400 (EDT)", # trailing comment
        b"Sun, 06 Nov 1994 08:49:37 EST",
        b"Sun, 06 Nov 1994 08:49:37 EDT",
        b"Sun, 06 Nov 1994 08:49:37 PST",
        b"Sun, 06 Nov 1994 08:49:37 UT",
        b"Sun, 06 Nov 1994 08:49:37 A",           # military obs-zone -> 0
        b"Sun, 06 Nov 1994 08:49:37 Z",           # military obs-zone -> 0
        b"Sun, 06 Nov 1994 08:49:37 J",           # ERR 'J' excluded
        b"Sat, 31 Dec 2016 23:59:60 +0000",       # valid leap second
        b"Sat, 31 Dec 2016 18:59:60 -0500",       # valid leap second
        b"Sat, 31 Dec 2016 12:00:60 +0000",       # ERR invalid leap second
        b"Sun, 06 Nov 1994 08:49:37 +0000 (unclosed",  # ERR
        b"Sun, 06 Nov 1994 08:49:37 +2400",       # ERR
        b"Foo, 06 Apr 2026 14:30:00 +0000",       # ERR invalid weekday (RFC 5322 §3.3)
        b"",
    ]
    out = list(seeds)
    months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
    tzs = [
        "GMT", "UT", "EST", "EDT", "CST", "CDT", "MST", "MDT", "PST", "PDT",
        "+0000", "-0000", "+0530", "-0400", "+1400", "-1200", "+2400",
        "A", "I", "J", "K", "M", "N", "Z", "BAD",
    ]
    while len(out) < count:
        if r.random() < 0.7:
            mo = r.choice(months)
            d = r.randint(1, 31)
            y = r.choice([r.randint(1970, 2099), r.randint(0, 99)])
            h = r.randint(0, 23)
            mi = r.randint(0, 59)
            tz = r.choice(tzs)
            wd_prefix = "Sun, " if r.random() < 0.7 else ""
            if r.random() < 0.8:
                sec = r.choice([r.randint(0, 59), 60]) if r.random() < 0.1 else r.randint(0, 59)
                tm = f"{h:02d}:{mi:02d}:{sec:02d}"
            else:
                tm = f"{h:02d}:{mi:02d}"
            cmt = r.choice(["", " (UTC)", " (EST)", " (bad"]) if r.random() < 0.25 else ""
            out.append(f"{wd_prefix}{d} {mo} {y} {tm} {tz}{cmt}".encode())
        else:
            out.append(_mutate_bytes(r, r.choice(seeds)))
    return out[:count]


def _build_tzif(
    version_byte: int,
    transitions: list[int],
    type_indices: list[int],
    types: list[tuple[int, int, int]],
    chars: bytes,
    *,
    isstd_cnt: int = 0,
    isut_cnt: int = 0,
    v2_version_byte: int | None = None,
) -> bytes:
    def pack_block(ver: int, use64: bool) -> bytes:
        hdr = (
            b"TZif"
            + bytes([ver])
            + b"\x00" * 15
            + struct.pack(">6I", isut_cnt, isstd_cnt, 0, len(transitions), len(types), len(chars))
        )
        t_bytes = b"".join(struct.pack(">q" if use64 else ">i", t) for t in transitions)
        ti_bytes = bytes(type_indices)
        ty_bytes = b"".join(struct.pack(">iBB", utoff, isdst, desig) for utoff, isdst, desig in types)
        tail = b"\x00" * (isstd_cnt + isut_cnt)
        return hdr + t_bytes + ti_bytes + ty_bytes + chars + tail

    if version_byte == 0:
        return pack_block(0, False)
    # v2/v3: minimal v1 block + v2/v3 64-bit block (no POSIX footer so pure table model matches)
    v1 = (
        b"TZif"
        + bytes([version_byte])
        + b"\x00" * 15
        + struct.pack(">6I", 0, 0, 0, 0, 1, 4)
        + struct.pack(">iBB", 0, 0, 0)
        + b"UTC\x00"
    )
    v2 = pack_block(v2_version_byte if v2_version_byte is not None else version_byte, True)
    return v1 + v2 + b"\n\n"


def gen_tzif_parse_resolve(r: random.Random, count: int) -> list[bytes]:
    out = []
    # Valid v1, v2, v3 payloads + adversarial invalid payloads
    v1_simple = _build_tzif(0, [1000, 2000], [1, 0], [(-18000, 0, 0), (-14400, 1, 4)], b"EST\x00EDT\x00")
    v2_simple = _build_tzif(50, [-5000000000, 0, 1700000000], [0, 1, 0], [(-18000, 0, 0), (-14400, 1, 4)], b"EST\x00EDT\x00")
    v3_dst_first = _build_tzif(51, [100], [0], [(3600, 1, 0), (0, 0, 4)], b"DST\x00STD\x00")
    v2_empty_trans = _build_tzif(50, [], [], [(32400, 0, 0)], b"JST\x00")
    # Adversarial invalid payloads
    bad_non_asc = _build_tzif(50, [2000, 1000], [0, 1], [(0, 0, 0), (3600, 1, 4)], b"STD\x00DST\x00")
    bad_dup = _build_tzif(50, [1000, 1000], [0, 1], [(0, 0, 0), (3600, 1, 4)], b"STD\x00DST\x00")
    bad_utoff_min = _build_tzif(50, [], [], [(-2147483648, 0, 0)], b"BAD\x00")
    bad_utoff_hi = _build_tzif(50, [], [], [(86400, 0, 0)], b"BAD\x00")
    bad_isdst = _build_tzif(50, [], [], [(0, 2, 0)], b"BAD\x00")
    bad_desig = _build_tzif(50, [], [], [(0, 0, 4)], b"BAD\x00")
    bad_ver_mismatch = _build_tzif(50, [], [], [(0, 0, 0)], b"UTC\x00", v2_version_byte=51)
    bad_isstd = _build_tzif(50, [], [], [(0, 0, 0), (3600, 1, 4)], b"STD\x00DST\x00", isstd_cnt=1)
    bad_isut = _build_tzif(50, [], [], [(0, 0, 0), (3600, 1, 4)], b"STD\x00DST\x00", isut_cnt=1)
    bad_ver4 = b"TZif4" + b"\x00" * 50
    bad_overflow = b"TZif\x00" + b"\x00" * 15 + struct.pack(">6I", 0, 0, 0, 0x40000000, 1, 1)
    bad_unterm_chars = _build_tzif(50, [], [], [(0, 0, 0)], b"UTCX")

    for q in [-6000000000, 0, 999, 1000, 1500, 2000, 1700000000, 9999999999]:
        for payload in [v1_simple, v2_simple, v3_dst_first, v2_empty_trans]:
            out.append(struct.pack(">q", q) + payload)
    for payload in [
        bad_non_asc, bad_dup, bad_utoff_min, bad_utoff_hi, bad_isdst,
        bad_desig, bad_ver_mismatch, bad_isstd, bad_isut, bad_ver4, bad_overflow, bad_unterm_chars, b"", b"TZif",
    ]:
        out.append(struct.pack(">q", 0) + payload)

    while len(out) < count:
        if r.random() < 0.6:
            ver = r.choice([0, 50, 51])
            ntypes = r.randint(1, 4)
            types = []
            chars = b""
            for i in range(ntypes):
                utoff = r.choice([r.randint(-50400, 50400), -86399, 86399, 86400, -86400]) if r.random() < 0.1 else r.randint(-50400, 50400)
                isdst = r.choice([0, 1]) if r.random() < 0.95 else 2
                desig = len(chars)
                chars += f"T{i}\x00".encode()
                types.append((utoff, isdst, desig))
            ntrans = r.randint(0, 12)
            if ver == 0:
                trans = sorted(set(r.randint(-2000000000, 2000000000) for _ in range(ntrans)))
            else:
                trans = sorted(set(r.randint(-5000000000, 5000000000) for _ in range(ntrans)))
            if r.random() < 0.15 and len(trans) >= 2:
                trans[0], trans[1] = trans[1], trans[0]  # inject unsorted
            tidx = [r.randrange(ntypes) for _ in trans]
            if r.random() < 0.1 and tidx:
                tidx[0] = ntypes  # out-of-bounds type index
            payload = _build_tzif(ver, trans, tidx, types, chars)
            if trans:
                lo_t, hi_t = min(trans), max(trans)
                q = r.choice([lo_t - 1, lo_t, hi_t, hi_t + 1, r.choice(trans), r.randint(lo_t - 100, hi_t + 100)])
            else:
                q = r.randint(-1000000, 1000000)
            out.append(struct.pack(">q", q) + payload)
        else:
            base = r.choice([v1_simple, v2_simple, v3_dst_first])
            out.append(struct.pack(">q", r.randint(-10000, 10000)) + _mutate_bytes(r, base))
    return out[:count]


def gen_disambiguation(r: random.Random, count: int) -> list[bytes]:
    out = []
    # Spring-forward gap: trans=1700000000, off_before=-18000 (-5h), off_after=-14400 (-4h)
    # Local gap is [trans - 18000, trans - 14400) = [1699982000, 1699985600)
    trans = 1700000000
    for delta in [1800, 0, 3599, -1, 3600, 1, -7200, 3601, 7200]:
        for strat in range(4):
            # Gap
            out.append(struct.pack(">qqiiB", trans - 18000 + delta, trans, -18000, -14400, strat))
            # Fold (fall-back: -4h -> -5h, local fold is [trans - 18000, trans - 14400))
            out.append(struct.pack(">qqiiB", trans - 18000 + delta, trans, -14400, -18000, strat))
            # Constant
            out.append(struct.pack(">qqiiB", trans - 18000 + delta, trans, -18000, -18000, strat))
    while len(out) < count:
        t = r.randint(-1000000000, 1900000000)
        ob = r.choice([-50400, -36000, -18000, -14400, 0, 3600, 7200, 19800, 36000, 39600, 50400])
        oa = r.choice([ob, ob + 3600, ob - 3600, ob + 1800, ob - 1800, ob + 7200, ob - 7200])
        oa = max(-50400, min(50400, oa))
        local_center = t + (ob + oa) // 2
        local = local_center + r.randint(-10000, 10000)
        strat = r.randrange(4)
        out.append(struct.pack(">qqiiB", local, t, ob, oa, strat))
    return out[:count]


GENERATORS = {
    "calendar_ymd": gen_calendar_ymd,
    "duration_arith": gen_duration_arith,
    "rfc3339_parse": gen_rfc3339_parse,
    "rfc3339_format": gen_rfc3339_format,
    "rfc9557_parse": gen_rfc9557_parse,
    "http_date_parse": gen_http_date_parse,
    "rfc5322_parse": gen_rfc5322_parse,
    "tzif_parse_resolve": gen_tzif_parse_resolve,
    "disambiguation": gen_disambiguation,
}


# ── Execution & Delta-Minimization ──────────────────────────────────────────


def run_batch(target: str, driver_bin: Path, cases: list[bytes]):
    with tempfile.TemporaryDirectory(prefix="tempo-dt-") as td:
        td_p = Path(td)
        inp = td_p / "in.txt"
        ora_out = td_p / "ora.txt"
        drv_out = td_p / "drv.txt"
        inp.write_text("\n".join(f"{target}\t{c.hex()}" for c in cases) + "\n")
        sh([str(ORACLE), str(inp), str(ora_out)])
        sh([str(driver_bin), str(inp), str(drv_out)])
        ora_lines = ora_out.read_text().splitlines()
        drv_lines = drv_out.read_text().splitlines()
        return ora_lines, drv_lines


def load_regressions(target: str) -> list[bytes]:
    p = REGRESS / f"{target}.txt"
    if not p.exists():
        return []
    out = []
    for line in p.read_text().splitlines():
        line = line.strip()
        if line and not line.startswith("#"):
            out.append(bytes.fromhex(line))
    return out


def save_regression(target: str, data: bytes):
    REGRESS.mkdir(parents=True, exist_ok=True)
    p = REGRESS / f"{target}.txt"
    h = data.hex()
    existing = set(p.read_text().splitlines()) if p.exists() else set()
    if h not in existing:
        with p.open("a") as f:
            f.write(h + "\n")


def delta_minimize(target: str, driver_bin: Path, failing: bytes) -> bytes:
    """Simple binary-chunk delta minimizer for text/binary mismatch inputs."""
    cur = failing

    def fails(candidate: bytes) -> bool:
        ora, drv = run_batch(target, driver_bin, [candidate])
        impl, spec = ora[0].split("\t")
        if drv[0] != impl:
            return True
        if spec != "-" and impl != spec:
            return True
        return False

    step = max(1, len(cur) // 2)
    while len(cur) > 1 and step >= 1:
        shrunk = False
        i = 0
        while i < len(cur):
            cand = cur[:i] + cur[i + step :]
            if cand and fails(cand):
                cur = cand
                shrunk = True
            else:
                i += step
        if not shrunk:
            step //= 2
    return cur


def run_target(target: str, count: int, seed: int) -> dict:
    meta = TARGETS[target]
    driver_bin = build_driver(meta["driver"])
    r = random.Random(f"{seed}:{target}")
    regress = load_regressions(target)
    generated = GENERATORS[target](r, count)
    cases = regress + generated

    t0 = time.monotonic()
    ora_lines, drv_lines = run_batch(target, driver_bin, cases)
    dt_ms = int((time.monotonic() - t0) * 1000)

    if len(ora_lines) != len(cases) or len(drv_lines) != len(cases):
        return {
            "target": target,
            "cases": len(cases),
            "ok": 0,
            "err": 0,
            "mismatches": [{"kind": "harness", "detail": "line count mismatch"}],
            "ms": dt_ms,
        }

    ok_cnt = 0
    err_cnt = 0
    mismatches = []
    for i, (case, ora_l, drv_l) in enumerate(zip(cases, ora_lines, drv_lines)):
        parts = ora_l.split("\t")
        if len(parts) != 2 or parts[0].startswith("BAD:") or drv_l.startswith("BAD:"):
            mismatches.append({"kind": "harness", "index": i, "hex": case.hex(), "ora": ora_l, "mojo": drv_l})
            continue
        impl_l, spec_l = parts
        if impl_l.startswith("OK:"):
            ok_cnt += 1
        else:
            err_cnt += 1
        if drv_l != impl_l:
            minimized = delta_minimize(target, driver_bin, case)
            save_regression(target, minimized)
            mismatches.append({
                "kind": "drift",
                "index": i,
                "hex": minimized.hex(),
                "ascii": minimized.decode("latin1", errors="replace"),
                "lean_impl": impl_l,
                "mojo": drv_l,
            })
            if len(mismatches) >= 5:
                break
        elif spec_l != "-" and impl_l != spec_l:
            minimized = delta_minimize(target, driver_bin, case)
            save_regression(target, minimized)
            mismatches.append({
                "kind": "spec",
                "index": i,
                "hex": minimized.hex(),
                "lean_impl": impl_l,
                "lean_spec": spec_l,
            })
            if len(mismatches) >= 5:
                break

    return {
        "target": target,
        "cases": len(cases),
        "ok": ok_cnt,
        "err": err_cnt,
        "mismatches": mismatches,
        "ms": dt_ms,
    }


def affected_targets(staged: bool, base: str | None) -> list[str]:
    """Return targets whose Mojo files, Lean models, or oracle/drivers changed."""
    if staged:
        cmd = ["git", "diff", "--cached", "--name-only"]
    elif base:
        cmd = ["git", "diff", "--name-only", base]
    else:
        cmd = ["git", "status", "--porcelain"]
    r = subprocess.run(cmd, cwd=REPO, capture_output=True, text=True)
    if r.returncode != 0:
        return list(TARGETS)
    changed: set[str] = set()
    for line in r.stdout.splitlines():
        if not line.strip():
            continue
        p = line[3:].strip().split(" -> ")[-1] if (not staged and not base) else line.strip()
        changed.add(p)
    if not changed:
        return []
    # Shared core / oracle / harness changes affect every target.
    if any(
        p in ("formal/Tempo/Core.lean", "formal/Oracle/Main.lean", "formal/Oracle/Registry.lean")
        or p.startswith("formal/difftest/")
        for p in changed
    ):
        return list(TARGETS)
    out = []
    for name, meta in TARGETS.items():
        lean_path = f"formal/{meta['lean']}"
        if lean_path in changed or any(m in changed for m in meta["mojo"]):
            out.append(name)
    return out


def main():
    ap = argparse.ArgumentParser(description="Differential tester: Lean 4 oracle vs Mojo tempo")
    ap.add_argument("--targets", help="Comma-separated target list (default: all)")
    ap.add_argument("--affected", action="store_true", help="Run only targets affected by changed files")
    ap.add_argument("--staged", action="store_true", help="With --affected: inspect staged index")
    ap.add_argument("--base", help="With --affected: diff against git revision (e.g. HEAD)")
    ap.add_argument("--cases", type=int, default=0, help="Cases per target (0 = target default)")
    ap.add_argument("--seed", type=int, default=20261221, help="PRNG seed")
    ap.add_argument("--quick", action="store_true", help="Run 80 cases per target")
    ap.add_argument("--json", action="store_true", help="Emit JSON report")
    ap.add_argument("--list", action="store_true", help="List available targets")
    args = ap.parse_args()

    if args.list:
        for name in TARGETS:
            print(name)
        return 0

    selected = list(TARGETS)
    if args.targets:
        selected = [t.strip() for t in args.targets.split(",") if t.strip()]
        bad = [t for t in selected if t not in TARGETS]
        if bad:
            raise SystemExit(f"difftest: unknown targets: {bad}")
    elif args.affected:
        selected = affected_targets(staged=args.staged, base=args.base)
        if not selected:
            if args.json:
                print(json.dumps({"seed": args.seed, "results": []}, indent=2))
            else:
                print("difftest: no affected targets")
            return 0

    build_oracle()
    results = []
    any_fail = False
    for t in selected:
        n = args.cases if args.cases > 0 else (80 if args.quick else TARGETS[t]["default_cases"])
        res = run_target(t, n, args.seed)
        results.append(res)
        if res["mismatches"]:
            any_fail = True
        if not args.json:
            status = "PASS" if not res["mismatches"] else "FAIL"
            print(
                f"  [{status}] {t:<20} cases={res['cases']:<4} "
                f"OK={res['ok']:<4} ERR={res['err']:<4} ({res['ms']}ms)"
            )
            for m in res["mismatches"]:
                print(f"         MISMATCH ({m['kind']}): {m}")

    if args.json:
        print(json.dumps({"seed": args.seed, "results": results}, indent=2))
    else:
        total_cases = sum(x["cases"] for x in results)
        total_ok = sum(x["ok"] for x in results)
        total_err = sum(x["err"] for x in results)
        print(
            f"\ndifftest summary: {len(results)} targets, {total_cases} cases "
            f"(OK={total_ok}, ERR={total_err}), "
            f"{'PASS (0 mismatches)' if not any_fail else 'FAIL'}"
        )
    return 1 if any_fail else 0


if __name__ == "__main__":
    raise SystemExit(main())
