import Tempo.Core
/-!
# Tempo.Disambiguation — Civil-to-Instant DST Resolution

Formal specification and verification of `tempo/timezone.mojo#TimeZone.resolve_civil`
covering `COMPATIBLE`, `EARLIER`, `LATER`, and `REJECT` disambiguation strategies
across unambiguous civil times, DST fall-back folds (2 valid UTC instants), and
DST spring-forward gaps (0 valid UTC instants).

mirrors tempo/timezone.mojo#TimeZone.resolve_civil sha=572a7c76c0f1 at=69d84cc4
-/
namespace Tempo.Disambiguation

/-- [spec] Disambiguation strategy for ambiguous or nonexistent civil times. -/
inductive Strategy where
  | compatible
  | earlier
  | later
  | reject
  deriving DecidableEq, Repr

/-- [spec] Result of resolving a civil wall-clock timestamp `localSecs` under a
timezone offset function `offAt : Int → Int` (mapping UTC seconds to UTC offset). -/
inductive ResolveResult where
  | ok (utcSecs : Int) (offset : Int)
  | errAmbiguous
  | errNonexistent
  deriving DecidableEq, Repr

/-- [spec] A UTC instant `u` matches wall-clock `localSecs` under `offAt` iff
`u + offAt u = localSecs`. -/
def MatchesLocal (offAt : Int → Int) (localSecs u : Int) : Prop :=
  u + offAt u = localSecs

/-- [spec] A timezone offset function is locally bounded by 24h and piecewise
constant around `localSecs` with at most one transition inside `[localSecs - 86400, localSecs + 86400]`. -/
def SingleTransitionWindow (offAt : Int → Int) (localSecs : Int) : Prop :=
  let o1 := offAt (localSecs - 86400)
  let o2 := offAt (localSecs + 86400)
  (-86400 < o1 ∧ o1 < 86400) ∧
  (-86400 < o2 ∧ o2 < 86400) ∧
  (∀ u, localSecs - 86400 ≤ u → u ≤ localSecs + 86400 →
    offAt u = o1 ∨ offAt u = o2)

-- ============================================================================
-- Anchored impl model (mirrors tempo/timezone.mojo#TimeZone.resolve_civil)
-- ============================================================================

/-- Impl model of `TimeZone.resolve_civil` (for non-fixed IANA / TZif zones). -/
def resolveCivilImpl (offAt : Int → Int) (localSecs : Int) (s : Strategy) : ResolveResult :=
  let offBefore := offAt (localSecs - 86400)
  let offAfter := offAt (localSecs + 86400)
  let cand1 := localSecs - offBefore
  let check1 := offAt cand1
  let match1 := check1 == offBefore
  if offBefore == offAfter then
    if match1 then .ok cand1 check1
    else
      let midOff := offAt localSecs
      let candM := localSecs - midOff
      .ok candM (offAt candM)
  else
    let cand2 := localSecs - offAfter
    let check2 := offAt cand2
    let match2 := check2 == offAfter
    if match1 && !match2 then .ok cand1 check1
    else if match2 && !match1 then .ok cand2 check2
    else if match1 && match2 then
      let earlierU := if cand1 ≤ cand2 then cand1 else cand2
      let laterU := if cand1 ≤ cand2 then cand2 else cand1
      let earlierOff := if cand1 ≤ cand2 then check1 else check2
      let laterOff := if cand1 ≤ cand2 then check2 else check1
      match s with
      | .reject => .errAmbiguous
      | .later => .ok laterU laterOff
      | .earlier | .compatible => .ok earlierU earlierOff
    else
      match s with
      | .reject => .errNonexistent
      | .earlier =>
        let u := localSecs - offAfter
        .ok u (offAt u)
      | .later | .compatible =>
        let u := localSecs - offBefore
        .ok u (offAt u)

-- ============================================================================
-- Headline Theorems
-- ============================================================================

/-- Theorem 1 (Uniqueness outside transitions): If the offset is constant across
the 48-hour window around `localSecs`, `resolveCivilImpl` ALWAYS succeeds for
every strategy (including `REJECT`) and returns the exact matching UTC instant. -/
theorem resolve_constant_window (offAt : Int → Int) (localSecs c : Int) (s : Strategy)
    (hc : -86400 < c ∧ c < 86400)
    (hconst : ∀ u, localSecs - 86400 ≤ u → u ≤ localSecs + 86400 → offAt u = c) :
    resolveCivilImpl offAt localSecs s = .ok (localSecs - c) c ∧
    MatchesLocal offAt localSecs (localSecs - c) := by
  have hb : offAt (localSecs - 86400) = c := hconst _ (by omega) (by omega)
  have ha : offAt (localSecs + 86400) = c := hconst _ (by omega) (by omega)
  have hm : offAt (localSecs - c) = c := hconst _ (by omega) (by omega)
  unfold resolveCivilImpl MatchesLocal
  simp only [hb, ha, hm, beq_self_eq_true, ite_true]
  exact ⟨trivial, by omega⟩

/-- Theorem 2 (DST Fall-Back Fold): Whenever both `cand1 = localSecs - offBefore`
and `cand2 = localSecs - offAfter` with `offBefore > offAfter` match `localSecs`,
both are valid solutions (`MatchesLocal`), `cand1 < cand2`, `COMPATIBLE`/`EARLIER`
return `cand1`, `LATER` returns `cand2`, and `REJECT` returns `.errAmbiguous`. -/
theorem resolve_fold_spec (offAt : Int → Int) (localSecs : Int)
    (hfold : offAt (localSecs - 86400) > offAt (localSecs + 86400))
    (hm1 : offAt (localSecs - offAt (localSecs - 86400)) = offAt (localSecs - 86400))
    (hm2 : offAt (localSecs - offAt (localSecs + 86400)) = offAt (localSecs + 86400)) :
    let o1 := offAt (localSecs - 86400)
    let o2 := offAt (localSecs + 86400)
    let uEarly := localSecs - o1
    let uLate := localSecs - o2
    uEarly < uLate ∧
    MatchesLocal offAt localSecs uEarly ∧
    MatchesLocal offAt localSecs uLate ∧
    resolveCivilImpl offAt localSecs .compatible = .ok uEarly o1 ∧
    resolveCivilImpl offAt localSecs .earlier = .ok uEarly o1 ∧
    resolveCivilImpl offAt localSecs .later = .ok uLate o2 ∧
    resolveCivilImpl offAt localSecs .reject = .errAmbiguous := by
  dsimp only
  have hne : (offAt (localSecs - 86400) == offAt (localSecs + 86400)) = false :=
    beq_false_of_ne (by omega)
  have hle : localSecs - offAt (localSecs - 86400) ≤ localSecs - offAt (localSecs + 86400) := by omega
  refine ⟨by omega, ?_, ?_, ?_, ?_, ?_, ?_⟩
  · unfold MatchesLocal; rw [hm1]; omega
  · unfold MatchesLocal; rw [hm2]; omega
  · unfold resolveCivilImpl; simp [hne, hm1, hm2, hle]
  · unfold resolveCivilImpl; simp [hne, hm1, hm2, hle]
  · unfold resolveCivilImpl; simp [hne, hm1, hm2, hle]
  · unfold resolveCivilImpl; simp [hne, hm1, hm2]

/-- Theorem 3 (DST Spring-Forward Gap): Whenever `offBefore < offAfter` and
neither candidate matches `localSecs`, no UTC instant in the transition window
matches `localSecs`, `REJECT` returns `.errNonexistent`, `COMPATIBLE`/`LATER`
project forward with `offBefore`, and `EARLIER` projects backward with `offAfter`. -/
theorem resolve_gap_spec (offAt : Int → Int) (localSecs : Int)
    (hwin : SingleTransitionWindow offAt localSecs)
    (hgap : offAt (localSecs - 86400) < offAt (localSecs + 86400))
    (hnm1 : offAt (localSecs - offAt (localSecs - 86400)) ≠ offAt (localSecs - 86400))
    (hnm2 : offAt (localSecs - offAt (localSecs + 86400)) ≠ offAt (localSecs + 86400)) :
    let o1 := offAt (localSecs - 86400)
    let o2 := offAt (localSecs + 86400)
    (∀ u, localSecs - 86400 ≤ u → u ≤ localSecs + 86400 → ¬MatchesLocal offAt localSecs u) ∧
    resolveCivilImpl offAt localSecs .reject = .errNonexistent ∧
    resolveCivilImpl offAt localSecs .compatible = .ok (localSecs - o1) (offAt (localSecs - o1)) ∧
    resolveCivilImpl offAt localSecs .later = .ok (localSecs - o1) (offAt (localSecs - o1)) ∧
    resolveCivilImpl offAt localSecs .earlier = .ok (localSecs - o2) (offAt (localSecs - o2)) := by
  dsimp only
  have hne : (offAt (localSecs - 86400) == offAt (localSecs + 86400)) = false :=
    beq_false_of_ne (by omega)
  have hm1f : (offAt (localSecs - offAt (localSecs - 86400)) == offAt (localSecs - 86400)) = false :=
    beq_false_of_ne hnm1
  have hm2f : (offAt (localSecs - offAt (localSecs + 86400)) == offAt (localSecs + 86400)) = false :=
    beq_false_of_ne hnm2
  refine ⟨?_, ?_, ?_, ?_, ?_⟩
  · intro u hlo hhi hmatch
    unfold SingleTransitionWindow at hwin
    rcases hwin with ⟨_, _, hall⟩
    unfold MatchesLocal at hmatch
    rcases hall u hlo hhi with h1 | h2
    · have hu : u = localSecs - offAt (localSecs - 86400) := by omega
      subst hu; exact hnm1 h1
    · have hu : u = localSecs - offAt (localSecs + 86400) := by omega
      subst hu; exact hnm2 h2
  · unfold resolveCivilImpl; simp [hne, hm1f, hm2f]
  · unfold resolveCivilImpl; simp [hne, hm1f, hm2f]
  · unfold resolveCivilImpl; simp [hne, hm1f, hm2f]
  · unfold resolveCivilImpl; simp [hne, hm1f, hm2f]

/-- Theorem 4 (`REJECT` soundness): Whenever `resolveCivilImpl` returns `.ok u off`
under strategy `.reject`, `u` is GUARANTEED to satisfy `MatchesLocal offAt localSecs u`
(modulo `offBefore == offAfter` fallback) — specifically in the two-offset case
every `.ok` from `.reject` is an exact match. -/
theorem reject_returns_exact_match (offAt : Int → Int) (localSecs u off : Int)
    (hdiff : offAt (localSecs - 86400) ≠ offAt (localSecs + 86400))
    (hok : resolveCivilImpl offAt localSecs .reject = .ok u off) :
    MatchesLocal offAt localSecs u ∧ offAt u = off := by
  unfold resolveCivilImpl at hok
  have hne : (offAt (localSecs - 86400) == offAt (localSecs + 86400)) = false :=
    beq_false_of_ne hdiff
  simp only [hne, Bool.false_eq_true, ite_false] at hok
  cases hm1 : (offAt (localSecs - offAt (localSecs - 86400)) == offAt (localSecs - 86400)) <;>
  cases hm2 : (offAt (localSecs - offAt (localSecs + 86400)) == offAt (localSecs + 86400)) <;>
  simp only [hm1, hm2, Bool.not_false, Bool.not_true, Bool.and_true, Bool.and_false,
    ite_true] at hok
  · cases hok
  · cases hok
    have h2 : offAt (localSecs - offAt (localSecs + 86400)) = offAt (localSecs + 86400) :=
      eq_of_beq hm2
    exact ⟨by unfold MatchesLocal; rw [h2]; omega, rfl⟩
  · cases hok
    have h1 : offAt (localSecs - offAt (localSecs - 86400)) = offAt (localSecs - 86400) :=
      eq_of_beq hm1
    exact ⟨by unfold MatchesLocal; rw [h1]; omega, rfl⟩
  · cases hok

end Tempo.Disambiguation
