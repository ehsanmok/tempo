# Formal Verification, RFC Compliance, & Adversarial Audit Report

This report documents the RFC compliance hardening, Lean 4 formal verification, Lean-vs-Mojo differential testing, mutation testing, and adversarial code audit performed on `tempo`.

---

## 1. RFC Compliance Matrix

| Standard | Scope in `tempo` | Key Guarantees Verified |
|---|---|---|
| **RFC 3339 (§5.6)** | `tempo/_codec.mojo` (`parse_rfc3339_fast`, `parse_rfc3339_checked`, `format_iso8601_buf`) | Strict `YYYY-MM-DD(T\|t\| )HH:MM:SS(.frac)?(Z\|z\|±HH:MM)` (rejecting colonless `±HHMM` in strict RFC 3339 while retaining it for ISO 8601); calendar day bounds incl. Gregorian leap years; fractional nanosecond truncation (`< 10^9`); **§5.6 leap seconds** (`sec == 60` valid *iff* UTC time-of-day is `23:59:60`, clamped to `59`, rejecting `12:34:60Z` and `23:59:60-05:00`); universal format-parse round-trip across years `0000`–`9999`. |
| **RFC 9557 (IXDTF §3.1, §4.3)** | `tempo/timezone.mojo` (`ZonedDateTime.parse_rfc9557`, `format_rfc9557`) | Critical timezone flags (`[!America/New_York]`, `[!+05:30]`); strict 6-byte `±HH:MM` timestamp and bracketed numeric offsets; **§4.3 `Z` / `-00:00` instant projection** vs explicit numeric offset consistency checks; **§3.1 suffix tags** `[(!)key=val]` following ABNF (`key-initial = lcalpha / "_"`, `suffix-values = 1*alphanum *("-" 1*alphanum)`), accepting `[!u-ca=iso8601]`/`[!u-ca=gregory]`, ignoring valid non-critical tags, rejecting unknown critical tags and duplicate/misplaced zone brackets. |
| **RFC 8536 (TZif v1/v2/v3 §3.1–3.3)** | `tempo/tzif.mojo` (`TzifData.parse`, `TzifData.resolve`, `PosixTzRule.parse`) | Strict version byte (`0x00`/`'2'`/`'3'`), v2/v3 second header version match, pre-multiplication overflow guards (`counts <= payload_len`), `typecnt >= 1`, `charcnt >= 1`, **§3.2 NUL-terminated designation array** (`chars[charcnt - 1] == 0x00`), `isstdcnt ∈ {0, typecnt}`, `isutcnt ∈ {0, typecnt}`, strictly ascending transition times, `isdst ∈ {0, 1}`, `utoff ∈ [-86399, 86399]` (excluding `Int32.MIN`), `desig < charcnt`, RFC 8536 §3.3 newline-terminated POSIX TZ footer, O(log N) binary search, and POSIX TZ offset range enforcement (`±86399`). |
| **RFC 9110 (§5.6.7 HTTP-date)** | `tempo/_codec.mojo` (`parse_http_or_rfc2822(..., strict_http=True)`, `format_http_date_buf`) | Supports IMF-fixdate, obsolete RFC 850, and `asctime()`; validates short/full English weekday tokens and mandatory field separators; strict HTTP mode requires literal `GMT`, mandatory seconds, and forbids comments; validates leap seconds (`23:59:60 GMT` only); formatter always emits exact 29-byte IMF-fixdate. |
| **RFC 5322 (§3.3, §4.3 Email Date)** | `tempo/_codec.mojo` (`parse_http_or_rfc2822(..., strict_http=False)`) | Validates optional weekday tokens and mandatory FWS separators; supports `±HHMM` numeric offsets, US `obs-zone` (`UT`/`GMT`/`EST`/`EDT`/`CST`/`CDT`/`MST`/`MDT`/`PST`/`PDT`), single-letter military `obs-zone` (`A`–`I`, `K`–`Z` → `0`, rejecting `'J'`), optional seconds (`HH:MM`), and trailing `(comment)` tokens. |
| **ISO 8601 (Civil & Durations)** | `tempo/_calendar.mojo`, `tempo/duration.mojo` | Proleptic Gregorian Neri-Schneider EAF bijection across ±400M years, ISO 8601 week dates, normalized `(secs, nsecs)` arithmetic, overflow-checked ISO 8601 duration parsing (`P[nW][nD][T[nH][nM][nS]]`). |

---

## 2. Lean 4 Formal Proofs (`formal/Tempo/*.lean`)

Verified under **Lean 4.34.1** (`autoImplicit = false`, `relaxedAutoImplicit = false`) with **zero `sorry`**, **zero `admit`**, **zero `native_decide`**, and **zero custom axioms** (all 34 audited theorems depend solely on standard Lean axioms `{propext, Classical.choice, Quot.sound}`).

| Lean Module | Anchored Mojo Source | Audited Theorems | Headline Properties Proved |
|---|---|---:|---|
| `Tempo/Calendar.lean` | `tempo/_calendar.mojo` | 8 | Universal Neri-Schneider EAF bijection (`daysToYmd_valid_and_right_inv`, `daysToYmd_ymdToDays`, `ymdToDays_injective`) across ±400 million years; `daysInMonth_eq_spec`; ISO weekday bounds & epoch Thursday; `nthWeekdayOfMonth_weekday`. |
| `Tempo/Duration.lean` | `tempo/duration.mojo` | 8 | Normalization invariant `0 ≤ nsecs < 10^9` (`normalize_sound`, `fromNanos_eq_spec`, `add_sound`, `sub_sound`, `neg_sound`, `abs_sound`); exact `secs * 10^9 + subsec_nanos = toNanos` identity; total order isomorphism (`lt_iff_toNanos_lt`). |
| `Tempo/Disambiguation.lean` | `tempo/timezone.mojo` | 4 | Constant-window unique instant recovery (`resolve_constant_window`); DST fall-back fold specification (`resolve_fold_spec` for all 4 strategies); DST spring-forward gap specification (`resolve_gap_spec`); `REJECT` soundness (`reject_returns_exact_match`). |
| `Tempo/Tzif.lean` | `tempo/tzif.mojo` | 3 | Full RFC 8536 parser safety (`parseTzif_valid`: valid version, non-empty types, strictly ascending transitions, in-bounds type indices, `utoff ∈ [-86399, 86399]`); binary-search interval invariant (`bsearch_spec`); Southern Hemisphere POSIX TZ DST inversion (`southern_hemisphere_dst_examples`). |
| `Tempo/Rfc3339.lean` | `tempo/_codec.mojo` | 3 | RFC 3339 §5.6 leap-second conformance (`rfc3339_leap_second_examples`); fractional nanosecond bound `< 10^9` for arbitrary digit lengths (`parseFracAux_bound`); **universal format-parse round-trip** (`rfc3339_utc_roundtrip`) for every Unix second in `0000-01-01T00:00:00Z .. 9999-12-31T23:59:59Z`. |
| `Tempo/Rfc9557.lean` | `tempo/timezone.mojo` | 4 | Critical unknown suffix tag rejection (`critical_unknown_tag_rejected`); valid non-critical suffix tag acceptance (`noncritical_valid_tag_accepted`); IXDTF conformance vectors (`rfc9557_conformance_examples`); §4.3 offset reconciliation iff (`reconcile_offset_iff`). |
| `Tempo/HttpDate.lean` | `tempo/_codec.mojo` | 4 | Strict RFC 9110 vs RFC 5322 conformance (`http_and_rfc5322_conformance`); month-abbreviation round-trip (`parseMonthAbbrev_format`); exact 29-byte IMF-fixdate output length (`formatHttpDate_length`); canonical format-parse round-trip (`formatHttpDate_roundtrip_examples`). |
| **Total** | **7 pinned anchors** | **34** | **0 `sorry`, 0 stray axioms, 7/7 anchors verified** |

---

## 3. Differential Testing (`formal/Oracle/` vs `formal/difftest/`)

Every verified Lean model is compiled into a native executable (`tempo-oracle`) and tested against compiled Mojo production binaries across **9 targets / 3,363 cases**:

| Target | Mojo Driver | Cases | `OK` | `ERR` | Mismatches |
|---|---|---:|---:|---:|---:|
| `calendar_ymd` | `dt_calendar` | 400 | 300 | 100 | 0 |
| `duration_arith` | `dt_duration` | 400 | 400 | 0 | 0 |
| `rfc3339_parse` | `dt_codec` | 401 | 92 | 309 | 0 |
| `rfc3339_format` | `dt_codec` | 300 | 300 | 0 | 0 |
| `rfc9557_parse` | `dt_timezone` | 400 | 91 | 309 | 0 |
| `http_date_parse` | `dt_codec` | 353 | 166 | 187 | 0 |
| `rfc5322_parse` | `dt_codec` | 355 | 186 | 169 | 0 |
| `tzif_parse_resolve` | `dt_tzif` | 354 | 162 | 192 | 0 |
| `disambiguation` | `dt_timezone` | 400 | 377 | 23 | 0 |
| **Total** | **5 drivers** | **3,363** | **2,074** | **1,289** | **0** |

---

## 4. Mutation Testing (`formal/scripts/mutate.py`)

25 subtle, realistic single-point faults across all 7 verified domains were injected into `tempo/*.mojo` and tested against the Lean differential oracle:

- **Result:** **25 / 25 mutants killed (100.0% kill rate)**.
- Domains covered: `Calendar` (`cal_leap_century`, `cal_eaf_magic`, `cal_weekday_shift`), `Duration` (`dur_carry_ge`, `dur_neg_borrow`, `dur_secs_trunc`), `Rfc3339` (`rfc3339_leap_utc_check`, `rfc3339_leap_clamp`, `rfc3339_off_hour_bound`, `rfc3339_reject_compact_offset`), `Rfc9557` (`rfc9557_critical_flag`, `rfc9557_offset_mismatch`, `rfc9557_neg_zero_proj`), `HttpDate` (`http_strict_gmt`, `rfc5322_military_j`, `http_leap_validate`, `http_validate_weekday`, `http_require_day_sep`), `Tzif` (`tzif_strict_ascending`, `tzif_utoff_bound`, `tzif_bsearch_le`, `tzif_chars_nul`), `Disambiguation` (`disambig_fold_later`, `disambig_gap_earlier`, `disambig_reject_fold`).
- **Mutation feedback win:** An initial run caught `disambig_reject_fold` surviving under `--quick` (80 cases) because `gen_disambiguation` ordered `strat` as the outer loop (placing `REJECT` at index 81+). Swapping the generator loop order ensured all 4 strategies are covered within the first 16 cases, raising kill rate from 95.2% to **100.0%**.

---

## 5. Adversarial Audit Findings & FV-First Bugs Caught

Formal-verification-first specification auditing, differential fuzzing, and adversarial code review discovered **10 genuine issues** in `tempo` — all fixed with regression tests:

### FV-First RFC Violations Caught by Lean Specs & Differential Oracle (4)

1. **RFC 3339 §5.6 colonless `±HHMM` accepted in strict RFC 3339 / RFC 9557 (`tempo/_codec.mojo`)**:
   - `parse_rfc3339_fast` accepted 5-byte `±HHMM` (e.g. `2026-07-04T12:34:56+0530`) even under `Timestamp.parse_rfc3339` and `ZonedDateTime.parse_rfc9557`. RFC 3339 §5.6 strictly requires `±HH:MM` (colonless `±HHMM` is ISO 8601 only).
   - **Fix:** Added `allow_compact_offset: Bool = False` to `parse_rfc3339_fast` / `parse_rfc3339_checked`, passing `True` only from `Timestamp.parse_iso8601` / `try_parse_iso8601` / `parse_comptime`.
2. **RFC 9110 §5.6.7 & RFC 5322 §3.3 unvalidated weekday names (`tempo/_codec.mojo`)**:
   - `parse_http_or_rfc2822` ignored the weekday token on IMF-fixdate, asctime, and comma-prefixed paths, silently accepting `"XXX, 06 Nov 1994 08:49:37 GMT"`, `"ZZZ Nov  6 08:49:37 1994"`, and `"Foo, 06 Apr 2026 14:30:00 +0000"`.
   - **Fix:** Proved `validShortWeekdaySpec` / `validWeekdayTokenSpec` in `Tempo/HttpDate.lean` and enforced matching validation in `tempo/_codec.mojo`.
3. **RFC 9110 §5.6.7 & RFC 5322 §3.3 missing field-boundary whitespace (`tempo/_codec.mojo`)** *(surfaced automatically by Lean oracle + delta-minimizing fuzzer)*:
   - `_skip_spaces` skipped zero or more spaces, causing Mojo to accept jammed inputs with zero separators like `"6Nov199408:49:37GMT"` and `"6Apr202610:00+0000"`.
   - **Fix:** Required mandatory whitespace (`SP`/`HTAB`) or RFC 850 `'-'` separators at every date/time/zone token boundary in both `Tempo/HttpDate.lean` and `tempo/_codec.mojo`.
4. **RFC 8536 §3.2 missing NUL termination on TZif designation array (`tempo/tzif.mojo`)**:
   - RFC 8536 §3.2 mandates `chars[charcnt - 1] == 0x00`; `TzifData.parse` accepted non-NUL-terminated designation buffers (also surfaced automatically by random TZif byte mutations).
   - **Fix:** Added trailing NUL check in `Tempo/Tzif.lean` and `tempo/tzif.mojo#TzifData.parse`.

### Implementation Hardening & Differential Bring-Up Fixes (6)

5. **LLVM IR symbol-signature clash on POSIX `open()` (`tempo/_platform.mojo`)** *(caught by `mojo build` on `dt_timezone.mojo`)*:
   - `read_file_bytes` invoked `external_call["open", Int32](ptr, Int32(0))` with 2 arguments, colliding with Mojo stdlib's 3-argument variadic `open` declaration when linking binaries using both `open()` and `tempo.timezone`.
   - **Fix:** Replaced raw `external_call["open"]` with bounded stdlib `with open(String(path), "r") as f: f.read_bytes(4096)`.
6. **Silent `Int128` / `Int64` overflow in `Duration.parse` & `Duration.parse_iso8601` (`tempo/duration.mojo`)**:
   - Digit accumulation (`int_val * 10 + d`), unit multiplication, and `Int64(q)` truncation in `_from_total_nanos` silently wrapped on large inputs (e.g., `"9223372036854775808s"` returned negative `Int64.MIN` instead of raising).
   - **Fix:** Added pre-overflow bounds checks (`_MAX_MAG_NS`) and `_from_total_nanos_checked` verifying `q ∈ [Int64.MIN, Int64.MAX]`.
7. **`Int64.MIN` negation overflow in `Duration.minutes`/`hours`/`days` (`tempo/duration.mojo`)**:
   - `-((-s) // divisor)` overflowed `Int64` when `s == Int64.MIN`.
   - **Fix:** Widened negation and division to `Int128` before narrowing back to `Int64`.
8. **POSIX TZ `Offset` invariant violation & unterminated TZif footer (`tempo/tzif.mojo`)**:
   - `PosixTzRule.parse` allowed `±24:59:59` (`±89999`) and implicit DST `+1h` up to `+25:59:59`, violating `Offset`'s `[-86399, +86399]` invariant; `TzifData.parse` also accepted POSIX footers missing the RFC 8536 §3.3 closing `\n`.
   - **Fix:** Enforced `std_offset, dst_offset ∈ [-86399, 86399]` and required `data[fend] == '\n'` on TZif footers.
9. **Overly permissive RFC 9557 bracketed offset & IANA path validation (`tempo/timezone.mojo`)**:
   - `ZonedDateTime.parse_rfc9557` accepted non-RFC-9557 `[+0530]` and `[+05:30:00]` via `Offset.parse`, and `_validate_iana_name` allowed `\`, leading `.`, `//`, trailing `/`, and control characters.
   - **Fix:** Enforced strict 6-byte `±HH:MM` per RFC 9557 §3.1 and tightened `_validate_iana_name` to `[A-Za-z0-9._+-/]` with strict segment checks.
10. **Lean model over-permissiveness on RFC 9557 suffix values & TZif `default_type_idx` (`formal/Tempo/Rfc9557.lean`, `formal/Tempo/Tzif.lean`)** *(caught by differential testing)*:
    - Delta-minimization surfaced `[k=-]` and `[k=_]` where the initial Lean spec permitted `_` and bare `-` in suffix values. Tightened `validateSuffixTagSpec` to the exact RFC 9557 §3.1 ABNF and aligned `Tzif.defaultType` with `tempo/tzif.mojo`'s first-non-DST rule.

---

## 6. Spec-Lock & Drift Enforcement Architecture

Modeled directly on `flare`, `tempo` treats Lean 4 formal verification as the **source of truth**:

- **`formal/spec.lock` + `formal/scripts/spec_guard.py`**: Fingerprints every theorem/lemma statement and every spec definition (`[spec]`, `*Spec*`, `Prop`-valued def) and fails `formal/scripts/check.sh` unconditionally on drift.
- **Human-only re-locking**: `.agent/hooks/formal-guard-shell.py` (wired in `.cursor/hooks.json` and `.claude/settings.json`) denies coding agents from running `pixi run formal-spec-lock` or `spec_guard.py --lock`, and `.agent/hooks/formal-stop.py` sends agents back if pinned Lean anchors are stale or `formal/spec.lock` was modified.
- **Pre-commit drift gate (`formal/scripts/precommit.sh` + `.pre-commit-config.yaml`)**: On any staged edit under `tempo/` or `formal/`, blocks commits unless pinned anchors are fresh, `lake build` + `check.sh --fast` (`spec_guard.py --check --staged`) pass, and affected differential tests (`difftest/run.py --quick --affected --staged`) report 0 mismatches.
- **CI enforcement (`.github/workflows/ci.yml`)**: Dedicated `formal` job installs Lean 4 via `elan` and runs `pixi run formal-check` + `pixi run formal-difftest`.
