#!/usr/bin/env python3
"""Mutation testing harness for tempo's formally verified kernels & RFC codecs.

Injects 25 targeted, realistic, subtle single-point faults across all 7 verified
domains, runs the corresponding Lean-vs-Mojo differential
test target (`formal/difftest/run.py --targets <target> --quick`), and verifies
a 100% mutant kill rate (every mutant MUST cause a difftest failure).

Every mutated Mojo file is restored unconditionally in a `try/finally` block, and
any regression vectors emitted while killing mutants are cleaned up.

Usage:
    python3 formal/scripts/mutate.py            # run all 21 mutants
    python3 formal/scripts/mutate.py --json     # JSON summary
    python3 formal/scripts/mutate.py --only cal_leap_century,tzif_bsearch_le
"""

import argparse
import json
import subprocess
import sys
import time
from dataclasses import dataclass
from pathlib import Path

HERE = Path(__file__).resolve().parent
FORMAL = HERE.parent
REPO = FORMAL.parent
REGRESS = FORMAL / "difftest" / "regressions"


@dataclass(frozen=True)
class Mutant:
    id: str
    domain: str
    file: str
    old: str
    new: str
    target: str
    description: str


MUTANTS: list[Mutant] = [
    # ── 1. Calendar (Neri-Schneider EAF) ────────────────────────────────────
    Mutant(
        id="cal_leap_century",
        domain="Calendar",
        file="tempo/_calendar.mojo",
        old="return (year % 4 == 0) and ((year % 100 != 0) or (year % 400 == 0))",
        new="return (year % 4 == 0) and ((year % 100 != 1) or (year % 400 == 0))",
        target="calendar_ymd",
        description="Break Gregorian century non-leap rule (1900)",
    ),
    Mutant(
        id="cal_eaf_magic",
        domain="Calendar",
        file="tempo/_calendar.mojo",
        old="    var n1 = 4 * u + 3",
        new="    var n1 = 4 * u + 2",
        target="calendar_ymd",
        description="Off-by-one in Neri-Schneider EAF century numerator",
    ),
    Mutant(
        id="cal_weekday_shift",
        domain="Calendar",
        file="tempo/_calendar.mojo",
        old="        return Int(UInt64(days + (_SHIFT_DAYS + 3)) % 7) + 1",
        new="        return Int(UInt64(days + (_SHIFT_DAYS + 4)) % 7) + 1",
        target="calendar_ymd",
        description="Shift ISO weekday epoch alignment by 1 day",
    ),
    # ── 2. Duration normalization & arithmetic ──────────────────────────────
    Mutant(
        id="dur_carry_ge",
        domain="Duration",
        file="tempo/duration.mojo",
        old="        var carry = Int32(ns >= _NANOS_PER_SEC)",
        new="        var carry = Int32(ns > _NANOS_PER_SEC)",
        target="duration_arith",
        description="Miss exact 1_000_000_000 ns carry in Duration.__add__",
    ),
    Mutant(
        id="dur_neg_borrow",
        domain="Duration",
        file="tempo/duration.mojo",
        old="            -self._secs - 1, _NANOS_PER_SEC - self._nsecs",
        new="            -self._secs, _NANOS_PER_SEC - self._nsecs",
        target="duration_arith",
        description="Drop -1 second borrow in Duration.__neg__ when nsecs > 0",
    ),
    Mutant(
        id="dur_secs_trunc",
        domain="Duration",
        file="tempo/duration.mojo",
        old="        if self._secs < 0 and self._nsecs > 0:\n            return self._secs + 1",
        new="        if self._secs < 0 and self._nsecs > 1:\n            return self._secs + 1",
        target="duration_arith",
        description="Break negative sub-second truncation at 1 ns in Duration.secs",
    ),
    # ── 3. RFC 3339 date-time & leap seconds ────────────────────────────────
    Mutant(
        id="rfc3339_leap_utc_check",
        domain="Rfc3339",
        file="tempo/_codec.mojo",
        old="        var utc_mod = utc_tod - (utc_tod // _SECS_PER_DAY) * _SECS_PER_DAY\n        if utc_mod != 86340:\n            return (0, 0, 0, False)",
        new="        var utc_mod = utc_tod - (utc_tod // _SECS_PER_DAY) * _SECS_PER_DAY\n        if utc_mod != 86341:\n            return (0, 0, 0, False)",
        target="rfc3339_parse",
        description="Break RFC 3339 §5.6 UTC 23:59:60 leap-second check",
    ),
    Mutant(
        id="rfc3339_leap_clamp",
        domain="Rfc3339",
        file="tempo/_codec.mojo",
        old="        if utc_mod != 86340:\n            return (0, 0, 0, False)\n        sec = 59",
        new="        if utc_mod != 86340:\n            return (0, 0, 0, False)\n        sec = 58",
        target="rfc3339_parse",
        description="Clamp valid RFC 3339 leap second to 58 instead of 59",
    ),
    Mutant(
        id="rfc3339_off_hour_bound",
        domain="Rfc3339",
        file="tempo/_codec.mojo",
        old="            if oh > 23 or om > 59:",
        new="            if oh > 24 or om > 59:",
        target="rfc3339_parse",
        description="Accept invalid +24:00 timezone offset in RFC 3339",
    ),
    Mutant(
        id="rfc3339_reject_compact_offset",
        domain="Rfc3339",
        file="tempo/_codec.mojo",
        old="            elif allow_compact_offset and rem == 5:  # ISO 8601 ±HHMM",
        new="            elif rem == 5:  # ISO 8601 ±HHMM",
        target="rfc3339_parse",
        description="Accept colonless ±HHMM in strict RFC 3339 §5.6",
    ),
    # ── 4. RFC 9557 IXDTF critical flags & offset reconciliation ────────────
    Mutant(
        id="rfc9557_critical_flag",
        domain="Rfc9557",
        file="tempo/timezone.mojo",
        old="                if critical:\n                    var key_str = StringSpan(",
        new="                if False and critical:\n                    var key_str = StringSpan(",
        target="rfc9557_parse",
        description="Silently ignore unknown critical [!key=val] RFC 9557 tags",
    ),
    Mutant(
        id="rfc9557_offset_mismatch",
        domain="Rfc9557",
        file="tempo/timezone.mojo",
        old="        if has_tz and must_match_offset and info.offset != parsed_off:",
        new="        if False and has_tz and must_match_offset and info.offset != parsed_off:",
        target="rfc9557_parse",
        description="Skip RFC 9557 §4.3 explicit offset vs timezone mismatch check",
    ),
    Mutant(
        id="rfc9557_neg_zero_proj",
        domain="Rfc9557",
        file="tempo/timezone.mojo",
        old="        var must_match_offset = not (is_utc_designator or is_neg_zero)",
        new="        var must_match_offset = not is_utc_designator",
        target="rfc9557_parse",
        description="Break RFC 9557 §4.3 -00:00 unknown-local-offset projection",
    ),
    # ── 5. RFC 9110 HTTP-date & RFC 5322 email-date ─────────────────────────
    Mutant(
        id="http_strict_gmt",
        domain="HttpDate",
        file="tempo/_codec.mojo",
        old="    elif strict_http:\n        raise Error(\"tempo: HTTP-date requires seconds: \" + String(s))",
        new="    elif False and strict_http:\n        raise Error(\"tempo: HTTP-date requires seconds: \" + String(s))",
        target="http_date_parse",
        description="Accept missing seconds in strict RFC 9110 HTTP-date",
    ),
    Mutant(
        id="rfc5322_military_j",
        domain="HttpDate",
        file="tempo/_codec.mojo",
        old="        if lo >= 97 and lo <= 122 and lo != 106:  # 'a'..'z' except 'j'",
        new="        if lo >= 97 and lo <= 122 and lo != 107:  # 'a'..'z' except 'j'",
        target="rfc5322_parse",
        description="Accept forbidden military zone 'J' in RFC 5322 §4.3",
    ),
    Mutant(
        id="http_leap_validate",
        domain="HttpDate",
        file="tempo/_codec.mojo",
        old="        if utc_mod != 86340:\n            raise Error(\"tempo: invalid leap second in RFC 5322 / HTTP-date\")",
        new="        if utc_mod != 86341:\n            raise Error(\"tempo: invalid leap second in RFC 5322 / HTTP-date\")",
        target="rfc5322_parse",
        description="Break leap-second UTC 23:59:60 validation in RFC 5322/HTTP",
    ),
    Mutant(
        id="http_validate_weekday",
        domain="HttpDate",
        file="tempo/_codec.mojo",
        old="    if (\n        n == 29\n        and _is_short_weekday(b, 0)",
        new="    if (\n        n == 29\n        and True",
        target="http_date_parse",
        description="Skip weekday validation on IMF-fixdate fast path (RFC 9110 §5.6.7)",
    ),
    Mutant(
        id="http_require_day_sep",
        domain="HttpDate",
        file="tempo/_codec.mojo",
        old="    elif not _require_spaces(b, pos):\n        raise Error(\n            \"tempo: expected separator after day in RFC 5322 / HTTP-date: \"",
        new="    elif False and not _require_spaces(b, pos):\n        raise Error(\n            \"tempo: expected separator after day in RFC 5322 / HTTP-date: \"",
        target="rfc5322_parse",
        description="Allow missing FWS separator between day and month (RFC 5322 §3.3)",
    ),
    # ── 6. RFC 8536 TZif parser & binary search ─────────────────────────────
    Mutant(
        id="tzif_strict_ascending",
        domain="Tzif",
        file="tempo/tzif.mojo",
        old="            if i > 0 and t <= prev_t:",
        new="            if i > 0 and t < prev_t:",
        target="tzif_parse_resolve",
        description="Allow duplicate transition timestamps in RFC 8536 TZif",
    ),
    Mutant(
        id="tzif_utoff_bound",
        domain="Tzif",
        file="tempo/tzif.mojo",
        old="            if utoff < -86399 or utoff > 86399:",
        new="            if utoff < -86400 or utoff > 86400:",
        target="tzif_parse_resolve",
        description="Allow out-of-range ±86400 utoff in TZif ttinfo",
    ),
    Mutant(
        id="tzif_bsearch_le",
        domain="Tzif",
        file="tempo/tzif.mojo",
        old="            if self.transitions[mid] <= utc_secs:",
        new="            if self.transitions[mid] < utc_secs:",
        target="tzif_parse_resolve",
        description="Off-by-one (< vs <=) at exact transition timestamp in TZif bsearch",
    ),
    Mutant(
        id="tzif_chars_nul",
        domain="Tzif",
        file="tempo/tzif.mojo",
        old="        if data[chars_off + charcnt - 1] != 0:",
        new="        if False and data[chars_off + charcnt - 1] != 0:",
        target="tzif_parse_resolve",
        description="Skip RFC 8536 §3.2 trailing NUL check on TZif designation array",
    ),
    # ── 7. DST civil-to-instant disambiguation ──────────────────────────────
    Mutant(
        id="disambig_fold_later",
        domain="Disambiguation",
        file="tempo/timezone.mojo",
        old="            if disambig == Disambiguation.LATER:\n                return (\n                    Timestamp._from_normalized(later_u, nsecs),",
        new="            if disambig == Disambiguation.EARLIER:\n                return (\n                    Timestamp._from_normalized(later_u, nsecs),",
        target="disambiguation",
        description="Swap EARLIER/LATER on DST fall-back folds",
    ),
    Mutant(
        id="disambig_gap_earlier",
        domain="Disambiguation",
        file="tempo/timezone.mojo",
        old="        if disambig == Disambiguation.EARLIER:\n            var u = local_secs - off_after",
        new="        if disambig == Disambiguation.LATER:\n            var u = local_secs - off_after",
        target="disambiguation",
        description="Swap EARLIER/LATER on DST spring-forward gaps",
    ),
    Mutant(
        id="disambig_reject_fold",
        domain="Disambiguation",
        file="tempo/timezone.mojo",
        old="            if disambig == Disambiguation.REJECT:\n                raise Error(\n                    \"tempo: ambiguous local time \"",
        new="            if False and disambig == Disambiguation.REJECT:\n                raise Error(\n                    \"tempo: ambiguous local time \"",
        target="disambiguation",
        description="Fail to reject ambiguous DST fold under Disambiguation.REJECT",
    ),
]


def run_mutant(m: Mutant) -> dict:
    path = REPO / m.file
    original = path.read_text()
    occurrences = original.count(m.old)
    if occurrences != 1:
        raise RuntimeError(
            f"mutant {m.id}: expected 1 occurrence in {m.file}, found {occurrences}"
        )

    reg_file = REGRESS / f"{m.target}.txt"
    reg_before = reg_file.read_text() if reg_file.exists() else None

    t0 = time.monotonic()
    mutated = original.replace(m.old, m.new, 1)
    try:
        path.write_text(mutated)
        r = subprocess.run(
            [
                sys.executable,
                str(FORMAL / "difftest" / "run.py"),
                "--targets",
                m.target,
                "--quick",
            ],
            cwd=REPO,
            capture_output=True,
            text=True,
        )
        killed = r.returncode != 0
    finally:
        path.write_text(original)
        if reg_before is None:
            if reg_file.exists():
                reg_file.unlink()
        else:
            reg_file.write_text(reg_before)

    dt_ms = int((time.monotonic() - t0) * 1000)
    return {
        "id": m.id,
        "domain": m.domain,
        "target": m.target,
        "killed": killed,
        "ms": dt_ms,
        "description": m.description,
    }


def main() -> int:
    ap = argparse.ArgumentParser(description="Mutation testing harness for tempo")
    ap.add_argument("--only", help="Comma-separated mutant IDs to run")
    ap.add_argument("--json", action="store_true", help="Emit JSON output")
    args = ap.parse_args()

    selected = MUTANTS
    if args.only:
        want = {x.strip() for x in args.only.split(",") if x.strip()}
        selected = [m for m in MUTANTS if m.id in want]
        if not selected:
            raise SystemExit(f"mutate: no matching mutants for {want}")

    results = []
    for m in selected:
        res = run_mutant(m)
        results.append(res)
        if not args.json:
            tag = "KILLED" if res["killed"] else "SURVIVED"
            print(
                f"  [{tag:<8}] {res['id']:<26} ({res['domain']:<14} -> {res['target']:<18}) "
                f"{res['ms']:>4}ms  {res['description']}"
            )

    killed_n = sum(1 for x in results if x["killed"])
    total_n = len(results)
    rate = (100.0 * killed_n / total_n) if total_n else 0.0
    if args.json:
        print(
            json.dumps(
                {
                    "killed": killed_n,
                    "total": total_n,
                    "kill_rate_pct": rate,
                    "results": results,
                },
                indent=2,
            )
        )
    else:
        print(
            f"\nmutation summary: {killed_n}/{total_n} mutants killed ({rate:.1f}%)"
        )
    return 0 if killed_n == total_n else 1


if __name__ == "__main__":
    raise SystemExit(main())
