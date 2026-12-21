# `tempo/formal` — Lean 4 Verification, Differential Testing, & Mutation Testing

`formal/` verifies `tempo`'s mathematical kernels and RFC parsers/formatters in **Lean 4** (`leanprover/lean4:v4.34.1`), modeled on [`flare/formal`](https://github.com/ehsanmok/flare/tree/main/formal).

## Verification Layers

1. **Zero-`sorry` Lean 4 Proofs (`formal/Tempo/*.lean`)**:
   - **34 audited theorems** across 7 modules (`Calendar`, `Duration`, `Disambiguation`, `Tzif`, `Rfc3339`, `Rfc9557`, `HttpDate`).
   - Enforced by `formal/scripts/check.sh`: zero `sorry`/`admit`, zero user `axiom`, zero `native_decide`, clean `lake build`, and `#print axioms` audit permitting only `{propext, Classical.choice, Quot.sound}`.
2. **Source-Hash Fidelity Anchors (`formal/scripts/anchors.py`, `formal/tiers.toml`)**:
   - Every Lean impl model carries a `mirrors <file>#<fn> sha=<hash> at=<rev>` anchor hashing the normalized Mojo source body.
   - Any change to an anchored Mojo function breaks `pixi run formal-anchors` until the Lean model is synced and re-verified.
3. **Differential Testing (`formal/Oracle/`, `formal/difftest/`)**:
   - Compiles the verified Lean 4 models into a native `tempo-oracle` binary and runs it side-by-side against compiled Mojo drivers (`dt_calendar`, `dt_duration`, `dt_codec`, `dt_tzif`, `dt_timezone`) across **9 targets / 3,350 cases** (both `OK` and `ERR` outcomes) with automatic delta-minimization into `formal/difftest/regressions/`.
4. **Mutation Testing (`formal/scripts/mutate.py`)**:
   - Injects **21 subtle single-point faults** across all 7 verified domains (3 per domain) into `tempo/*.mojo`, compiles and runs the differential oracle, and asserts a **100% mutant kill rate (21/21)**.

## Commands

```bash
pixi run formal-check     # zero-sorry grep, lake build, #print axioms audit, anchor check
pixi run formal-anchors   # check source-hash fidelity anchors only
pixi run formal-difftest  # run Lean tempo-oracle vs compiled Mojo drivers (3,350 cases)
pixi run formal-mutate    # run 21-mutant kill-rate verification (restores files cleanly)
pixi run formal-spec-lock # (human-only) freeze theorem & [spec] signatures in formal/spec.lock
```

See [REPORT.md](REPORT.md) for the full theorem inventory, RFC compliance matrix, differential/mutation testing results, and adversarial review findings.
