#!/usr/bin/env bash
# Soundness gate for the Lean 4 development under formal/.
#  1. no `sorry` / `admit` anywhere in Tempo/
#  2. no user `axiom` declarations
#  3. no `native_decide` (it trusts the compiler)
#  4. `lake build` succeeds with zero errors
#  5. `#print axioms` for every theorem listed in Tempo/Audit.lean; only
#     propext, Quot.sound, and Classical.choice are permitted
#  6. source-hash fidelity anchors are all fresh (`anchors.py check --fail-on pinned`)
#  7. theorem statements and `[spec]` definitions match `spec.lock`
set -u
cd "$(dirname "$0")/.."
export PATH="$HOME/.elan/bin:$PATH"
fail=0
fast=0
[ "${1:-}" = "--fast" ] && fast=1

if python3 scripts/code_grep.py '\b(sorry|admit)\b'; then
  echo "FAIL: sorry/admit found"; fail=1
fi
if python3 scripts/code_grep.py '^\s*((private|protected|noncomputable|unsafe)\s+)*axiom\s'; then
  echo "FAIL: user axiom declared"; fail=1
fi
if python3 scripts/code_grep.py '\bnative_decide\b'; then
  echo "FAIL: native_decide found"; fail=1
fi

if [ $fast -eq 1 ]; then
  python3 scripts/anchors.py check --fail-on pinned || { echo "FAIL: anchors"; fail=1; }
  python3 scripts/spec_guard.py --check ${SPEC_GUARD_ARGS:-} || { echo "FAIL: spec.lock"; fail=1; }
  [ $fail -eq 0 ] && echo "formal-check --fast: OK"
  exit $fail
fi

lake build || { echo "FAIL: lake build"; exit 1; }
out=""; rc=0
for a in Tempo/Audit.lean; do
  [ -e "$a" ] || continue
  o="$(lake env lean "$a" 2>&1)" || { rc=1; echo "$o"; echo "FAIL: $a did not elaborate"; }
  out="$out
$o"
done
mkdir -p .lake
echo "$out" > .lake/axioms.txt
if [ $rc -ne 0 ]; then fail=1; fi
if echo "$out" | grep -q 'sorryAx'; then echo "FAIL: sorryAx in audited theorem"; fail=1; fi
stray=$(echo "$out" | tr '\n' ' ' | grep -o 'depends on axioms: \[[^]]*\]' \
  | sed 's/.*\[//; s/\]//' | tr ',' '\n' | tr -d ' ' | sort -u \
  | grep -v -x -e propext -e Quot.sound -e Classical.choice || true)
if [ -n "$stray" ]; then echo "FAIL: unexpected axioms: $stray"; fail=1; fi
n_thm=$(grep -c '^#print axioms' Tempo/Audit.lean 2>/dev/null || echo 0)
echo "audited theorems: $n_thm; details in formal/.lake/axioms.txt"
python3 scripts/anchors.py check --fail-on pinned || { echo "FAIL: anchors"; fail=1; }
if [ -f spec.lock ]; then
  python3 scripts/spec_guard.py --check || { echo "FAIL: spec.lock"; fail=1; }
fi
[ $fail -eq 0 ] && echo "formal-check: OK"
exit $fail
