# `tempo/formal`: Lean 4 verification, differential testing, and mutation testing

`formal/` verifies `tempo`'s mathematical kernels and RFC parsers and formatters in Lean 4 (`leanprover/lean4:v4.34.1`), modeled on [`flare/formal`](https://github.com/ehsanmok/flare/tree/main/formal). Formal verification is the source of truth: specs and proofs are written first, and the Mojo implementation is kept aligned to them.

## Verification layers

1. Lean 4 proofs (`formal/Tempo/*.lean`): 34 audited theorems across 7 modules (`Calendar`, `Duration`, `Disambiguation`, `Tzif`, `Rfc3339`, `Rfc9557`, `HttpDate`). `formal/scripts/check.sh` rejects `sorry`, `admit`, user `axiom` declarations, and `native_decide`, runs `lake build`, and checks `#print axioms` on `Tempo/Audit.lean` so only `{propext, Classical.choice, Quot.sound}` appear.
2. Source-hash fidelity anchors (`formal/scripts/anchors.py`, `formal/tiers.toml`): every Lean impl model carries a `mirrors <file>#<fn> sha=<hash> at=<rev>` anchor hashing the normalized Mojo source body. Editing an anchored Mojo function breaks `pixi run formal-anchors` until the Lean model is synced and re-proved.
3. Spec lock and pre-commit drift gate (`formal/spec.lock`, `formal/scripts/spec_guard.py`, `formal/scripts/precommit.sh`): `spec_guard.py --check` fingerprints every theorem/lemma statement and every spec definition (`[spec]`, `*Spec*`, `Prop`-valued def) against `formal/spec.lock`. `formal/scripts/check.sh`, `.pre-commit-config.yaml` (`formal-drift`), and CI enforce it unconditionally. Re-locking via `pixi run formal-spec-lock` is human-only; `.agent/hooks/formal-guard-shell.py` and `.agent/hooks/formal-stop.py` (wired in `.cursor/hooks.json` and `.claude/settings.json`) block agents from modifying `formal/spec.lock` or leaving pinned anchors stale.
4. Differential testing (`formal/Oracle/`, `formal/difftest/`): compiles the verified Lean 4 models into a native `tempo-oracle` binary and runs it side by side against compiled Mojo drivers (`dt_calendar`, `dt_duration`, `dt_codec`, `dt_tzif`, `dt_timezone`) across 9 targets and 3,363 cases (both `OK` and `ERR` outcomes), with automatic binary delta-minimization into `formal/difftest/regressions/` and `--affected [--staged | --base REV]` incremental selection.
5. Mutation testing (`formal/scripts/mutate.py`): injects 25 single-point faults across all 7 verified domains into `tempo/*.mojo`, compiles and runs the differential oracle, and asserts a 100% mutant kill rate (25/25).

## Commands

```bash
pixi run formal-check     # sorry/axiom grep, lake build, #print axioms audit, anchors, spec.lock
pixi run formal-anchors   # check source-hash fidelity anchors only
pixi run formal-status    # anchors + spec.lock summary
pixi run formal-precommit # staged anchors + incremental lake build + fast gates + affected difftest
pixi run formal-difftest  # run Lean tempo-oracle vs compiled Mojo drivers (3,363 cases)
pixi run formal-mutate    # run 25-mutant kill-rate verification (restores files cleanly)
pixi run formal-spec-lock # (human-only) freeze theorem and [spec] signatures in formal/spec.lock
```

See [REPORT.md](REPORT.md) for the theorem inventory, RFC compliance matrix, differential and mutation testing results, and adversarial review findings.
