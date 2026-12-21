---
title: Formal Verification
section: Guides
order: 3
summary: How tempo uses Lean 4 specifications as the source of truth, backed by source-hash anchors, spec.lock, differential testing, and mutation testing.
---

# Formal verification

Date and time libraries fail in subtle corners: century leap-year arithmetic, RFC 3339 leap seconds at `23:59:60 UTC`, ambiguous DST folds, missing spring-forward hours, and malformed TZif binary files from disk or untrusted bundles. Unit tests check examples, while formal proofs check universal properties across the entire input domain.

`tempo` ships a Lean 4 verification suite under `formal/` (Lean `4.34.1`, `autoImplicit = false`, `relaxedAutoImplicit = false`) modeled on [`flare/formal`](https://github.com/ehsanmok/flare/tree/main/formal). Formal verification is the source of truth: the RFC specification and Lean proof come first, and the Mojo implementation is kept in lockstep with them.

## Verification layers

`tempo` combines five checks so that neither proofs nor production code can drift silently:

1. Machine-checked Lean 4 proofs (`formal/Tempo/*.lean`): 34 audited theorems across 7 modules (`Calendar`, `Duration`, `Disambiguation`, `Tzif`, `Rfc3339`, `Rfc9557`, `HttpDate`). `formal/scripts/check.sh` forbids `sorry`, `admit`, user `axiom` declarations, and `native_decide`, then runs `#print axioms` on `Tempo/Audit.lean` and permits only Lean's three standard axioms (`propext`, `Classical.choice`, `Quot.sound`).
2. Source-hash fidelity anchors (`formal/scripts/anchors.py`, `formal/tiers.toml`): every Lean implementation model carries an anchor comment of the form `mirrors tempo/<file>.mojo#<symbols> sha=<12-hex> at=<rev>`. The hash fingerprints the normalized Mojo function bodies. Editing an anchored Mojo function immediately marks its Lean model stale until the model is updated and re-proved.
3. Spec lock (`formal/spec.lock`, `formal/scripts/spec_guard.py`): implementation models may follow Mojo refactors, while theorem statements and spec definitions (`[spec]`, `*Spec*`, `Prop`-valued defs) are frozen in `formal/spec.lock`. `formal/scripts/check.sh` checks `spec.lock` unconditionally. Re-locking via `pixi run formal-spec-lock` is reserved for human sign-off; `.agent/hooks/formal-guard-shell.py` (wired in `.cursor/hooks.json` and `.claude/settings.json`) blocks coding agents from running it, and `.agent/hooks/formal-stop.py` sends agents back if pinned anchors are stale or `formal/spec.lock` was modified.
4. Lean-vs-Mojo differential oracle (`formal/Oracle/`, `formal/difftest/`): Lean proofs alone cannot detect a transliteration mismatch between a Lean model and Mojo code. `tempo` compiles all verified Lean models into a native `tempo-oracle` executable and runs it against 5 compiled Mojo production drivers (`dt_calendar`, `dt_duration`, `dt_codec`, `dt_tzif`, `dt_timezone`) across 9 targets and 3,363 structured and fuzzed inputs. Both `OK` outputs and `ERR` rejections must match byte for byte. Any divergence is automatically delta-minimized and saved under `formal/difftest/regressions/`.
5. Mutation testing (`formal/scripts/mutate.py`): 25 single-point faults spanning all 7 domains are injected one at a time into `tempo/*.mojo`, compiled into the corresponding driver, and run against `tempo-oracle`. All 25/25 mutants are killed (100% kill rate), proving the differential oracle catches real regressions in production Mojo code.

## The FV-first workflow

When changing behavior in a verified module:

1. Check which Lean models mirror the lines you plan to touch:
   ```bash
   python3 formal/scripts/anchors.py who-models tempo/_codec.mojo:225
   ```
2. Check or update the specification and proofs in `formal/Tempo/*.lean` first, and verify `lake build` passes in `formal/`.
3. Update the Mojo implementation under `tempo/` to match the verified Lean model.
4. Run `python3 formal/difftest/run.py --affected --base HEAD` to verify 0 mismatches between `tempo-oracle` and compiled Mojo.
5. Refresh the stale source-hash anchors with `python3 formal/scripts/anchors.py refresh --stale` and run `pixi run formal-check`.
6. If a theorem statement or `[spec]` definition changed intentionally, review the diff as a human and run `pixi run formal-spec-lock`.

The `formal-drift` pre-commit hook (`formal/scripts/precommit.sh`, configured in `.pre-commit-config.yaml`) enforces steps 1 through 5 automatically on any staged edit under `tempo/` or `formal/`, and the `formal` job in `.github/workflows/ci.yml` runs `pixi run formal-check` and `pixi run formal-difftest` on every push and pull request.

## What is proved

| Lean module | Anchored Mojo file | Theorems | Verified properties |
|---|---|---:|---|
| `Tempo/Calendar.lean` | `tempo/_calendar.mojo` | 8 | Universal Neri-Schneider EAF bijection (`daysToYmd_valid_and_right_inv`, `daysToYmd_ymdToDays`, `ymdToDays_injective`) across ±400 million years; `daysInMonth_eq_spec`; ISO weekday bounds and 1970-01-01 Thursday; `nthWeekdayOfMonth_weekday`. |
| `Tempo/Duration.lean` | `tempo/duration.mojo` | 8 | Normalization invariant `0 <= nsecs < 10^9` preserved by `normalize`, `fromNanos`, `add`, `sub`, `neg`, and `abs`; exact `secs * 10^9 + subsec_nanos = toNanos` truncation identity; total order isomorphism (`lt_iff_toNanos_lt`). |
| `Tempo/Disambiguation.lean` | `tempo/timezone.mojo` | 4 | Unique recovery on constant-offset windows (`resolve_constant_window`); exact fold semantics for all 4 strategies (`resolve_fold_spec`); exact gap semantics for all 4 strategies (`resolve_gap_spec`); `REJECT` soundness (`reject_returns_exact_match`). |
| `Tempo/Tzif.lean` | `tempo/tzif.mojo` | 3 | Full RFC 8536 parser safety (`parseTzif_valid`: version `1`/`2`/`3`, non-empty types, NUL-terminated designation array, strictly ascending transitions, in-bounds type indices, `utoff` in `[-86399, 86399]` excluding `Int32.MIN`); binary-search interval invariant (`bsearch_spec`); southern-hemisphere POSIX TZ DST inversion. |
| `Tempo/Rfc3339.lean` | `tempo/_codec.mojo` | 3 | RFC 3339 section 5.6 leap-second validation and strict `±HH:MM` offsets (`rfc3339_leap_second_examples`); fractional nanosecond bound `< 10^9` for arbitrary digit lengths (`parseFracAux_bound`); universal UTC format-parse round-trip (`rfc3339_utc_roundtrip`) across years `0000` through `9999`. |
| `Tempo/Rfc9557.lean` | `tempo/timezone.mojo` | 4 | Unknown critical `[!key=val]` rejection (`critical_unknown_tag_rejected`); valid non-critical tag acceptance (`noncritical_valid_tag_accepted`); IXDTF conformance vectors; section 4.3 `Z` and `-00:00` offset reconciliation (`reconcile_offset_iff`). |
| `Tempo/HttpDate.lean` | `tempo/_codec.mojo` | 4 | Strict RFC 9110 section 5.6.7 vs. RFC 5322 section 3.3/4.3 conformance (weekday validation, mandatory field separators, military `obs-zone` rejecting `'J'`); month-abbreviation round-trip; exact 29-byte IMF-fixdate length and format-parse round-trip. |

## Real bugs caught before release

Writing the Lean specs independently from the RFCs and fuzzing Mojo against `tempo-oracle` surfaced 10 real bugs in `tempo`, all fixed with regression tests:

1. Strict RFC 3339 and RFC 9557 accepted colonless `±HHMM` offsets (such as `2026-07-04T12:34:56+0530`), violating RFC 3339 section 5.6. Colonless offsets are now restricted to `Timestamp.parse_iso8601`, `try_parse_iso8601`, and `parse_comptime`.
2. `parse_http_or_rfc2822` never validated weekday names on IMF-fixdate, asctime, or comma-prefixed inputs, accepting `"XXX, 06 Nov 1994 08:49:37 GMT"` and `"ZZZ Nov  6 08:49:37 1994"`.
3. `_skip_spaces` skipped zero or more spaces between tokens in `parse_http_or_rfc2822`, so Mojo accepted jammed dates with no separators like `"6Nov199408:49:37GMT"` and `"6Apr202610:00+0000"`. The delta-minimizing differential fuzzer caught this automatically.
4. `TzifData.parse` omitted the RFC 8536 section 3.2 requirement that `chars[charcnt - 1] == 0x00` (NUL-terminated designation buffer).
5. `read_file_bytes` in `tempo/_platform.mojo` called raw `external_call["open", Int32]` with 2 arguments, colliding with Mojo stdlib's 3-argument variadic `open` symbol when linking compiled drivers.
6. `Duration.parse` and `Duration.parse_iso8601` could silently wrap `Int128` accumulation and `Int64` narrowing on oversized strings like `"9223372036854775808s"`.
7. `Duration.minutes`, `hours`, and `days` overflowed `Int64` on `-((-s) // divisor)` when `s == Int64.MIN`.
8. `PosixTzRule.parse` allowed offsets up to `±25:59:59`, violating `Offset`'s `±23:59:59` invariant, and `TzifData.parse` accepted POSIX footers missing their closing newline.
9. `ZonedDateTime.parse_rfc9557` accepted non-standard bracketed offsets `[+0530]` and `[+05:30:00]`, and `_validate_iana_name` allowed backslashes, leading dots, double slashes, and control characters.
10. Differential delta-minimization caught `[k=-]` and `[k=_]` in the initial Lean `validateSuffixTagSpec`, tightening it to the exact RFC 9557 section 3.1 ABNF.

## Running the verification suite

Requires [elan](https://github.com/leanprover/elan) (matching the toolchain in `formal/lean-toolchain`) and `pixi`:

```bash
pixi run formal-check     # sorry/axiom grep, lake build, #print axioms, anchors, spec.lock
pixi run formal-anchors   # check source-hash fidelity anchors
pixi run formal-status    # anchors + spec.lock summary
pixi run formal-difftest  # 9 targets, 3,363 cases against native Lean tempo-oracle
pixi run formal-mutate    # 25 mutants across all 7 domains (restores source files cleanly)
pixi run formal-precommit # exact gate run by the formal-drift pre-commit hook
```

For the full RFC compliance matrix, per-target case counts, and mutant table, see [formal/REPORT.md](https://github.com/ehsanmok/tempo/blob/main/formal/REPORT.md).
