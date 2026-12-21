import Tempo.Core
/-!
# Tempo.Duration — Normalized `(secs, nsecs)` Nanosecond Arithmetic

Formal specification and verification of `tempo/duration.mojo`'s normalized
`(secs: Int, nsecs: Int)` representation where `0 ≤ nsecs < 10^9` and exact
nanosecond value equals `secs * 10^9 + nsecs`.

mirrors tempo/duration.mojo#Duration.__init__@2+Duration.from_nanos+Duration.secs+Duration.subsec_nanos+Duration.nanos+Duration.__add__+Duration.__sub__+Duration.__neg__+Duration.abs sha=5abb94383054 at=69d84cc4
-/
namespace Tempo.Duration

def NANOS_PER_SEC : Int := 1000000000

/-- [spec] Normalized `(secs, nsecs)` pair representing `secs * 10^9 + nsecs` ns. -/
structure Dur where
  secs : Int
  nsecs : Int
  deriving DecidableEq, Repr

/-- [spec] Representation invariant: `0 ≤ nsecs < 1_000_000_000`. -/
def Normalized (d : Dur) : Prop :=
  0 ≤ d.nsecs ∧ d.nsecs < NANOS_PER_SEC

/-- [spec] Exact mathematical value of a `Dur` in integer nanoseconds. -/
def toNanosSpec (d : Dur) : Int :=
  d.secs * NANOS_PER_SEC + d.nsecs

/-- [spec] Construct the unique canonical `Dur` representing `totalNs` nanoseconds. -/
def fromNanosSpec (totalNs : Int) : Dur :=
  ⟨totalNs / NANOS_PER_SEC, totalNs % NANOS_PER_SEC⟩

-- ============================================================================
-- Anchored impl models (mirroring tempo/duration.mojo)
-- ============================================================================

/-- Impl model of `Duration.__init__(secs, nsecs)` normalization. -/
def normalizeImpl (secs nsecs : Int) : Dur :=
  if 0 ≤ nsecs ∧ nsecs < NANOS_PER_SEC then
    ⟨secs, nsecs⟩
  else
    let q := nsecs.tdiv NANOS_PER_SEC
    let r := nsecs - q * NANOS_PER_SEC
    if r < 0 then ⟨secs + q - 1, r + NANOS_PER_SEC⟩
    else ⟨secs + q, r⟩

/-- Impl model of `Duration.from_nanos`. -/
def fromNanosImpl (n : Int) : Dur :=
  let q := n.tdiv NANOS_PER_SEC
  let r := n - q * NANOS_PER_SEC
  if r < 0 then ⟨q - 1, r + NANOS_PER_SEC⟩
  else ⟨q, r⟩

/-- Impl model of `Duration.secs` (truncated toward zero, signed). -/
def secsImpl (d : Dur) : Int :=
  if d.secs < 0 ∧ d.nsecs > 0 then d.secs + 1 else d.secs

/-- Impl model of `Duration.subsec_nanos` (`[-999_999_999, 999_999_999]`). -/
def subsecNanosImpl (d : Dur) : Int :=
  if d.secs < 0 ∧ d.nsecs > 0 then d.nsecs - NANOS_PER_SEC else d.nsecs

/-- Impl model of `Duration.nanos`. -/
def nanosImpl (d : Dur) : Int :=
  d.secs * NANOS_PER_SEC + d.nsecs

/-- Impl model of `Duration.__add__` (branchless nanosecond carry). -/
def addImpl (a b : Dur) : Dur :=
  let ns := a.nsecs + b.nsecs
  let carry := if ns ≥ NANOS_PER_SEC then 1 else 0
  ⟨a.secs + b.secs + carry, ns - carry * NANOS_PER_SEC⟩

/-- Impl model of `Duration.__sub__` (branchless nanosecond borrow). -/
def subImpl (a b : Dur) : Dur :=
  let ns := a.nsecs - b.nsecs
  let borrow := if ns < 0 then 1 else 0
  ⟨a.secs - b.secs - borrow, ns + borrow * NANOS_PER_SEC⟩

/-- Impl model of `Duration.__neg__`. -/
def negImpl (a : Dur) : Dur :=
  if a.nsecs == 0 then ⟨-a.secs, 0⟩
  else ⟨-a.secs - 1, NANOS_PER_SEC - a.nsecs⟩

/-- Impl model of `Duration.abs`. -/
def absImpl (a : Dur) : Dur :=
  if a.secs < 0 then negImpl a else a

/-- Lexicographic order on normalized `Dur` (mirrors `Duration.__lt__`). -/
def ltImpl (a b : Dur) : Bool :=
  a.secs < b.secs || (a.secs == b.secs && a.nsecs < b.nsecs)

-- ============================================================================
-- Headline Theorems
-- ============================================================================

/-- Helper relating `Int.tdiv` remainder to Euclidean bounds. -/
private theorem tdiv_rem_bounds (n : Int) :
    let q := n.tdiv NANOS_PER_SEC
    let r := n - q * NANOS_PER_SEC;
    -NANOS_PER_SEC < r ∧ r < NANOS_PER_SEC := by
  dsimp only
  have h1 : n - n.tdiv NANOS_PER_SEC * NANOS_PER_SEC = n.tmod NANOS_PER_SEC := by
    have hmul := Int.tdiv_mul_add_tmod n NANOS_PER_SEC
    omega
  rw [h1]
  have hnat : (n.tmod NANOS_PER_SEC).natAbs < NANOS_PER_SEC.natAbs := by
    rw [Int.natAbs_tmod]
    exact Nat.mod_lt _ (by decide)
  have hns : NANOS_PER_SEC.natAbs = 1000000000 := rfl
  rw [hns] at hnat
  unfold NANOS_PER_SEC at hnat ⊢
  omega

/-- Theorem 1: `normalizeImpl` ALWAYS produces a normalized `Dur` with the
exact value `secs * 10^9 + nsecs`. -/
theorem normalize_sound (secs nsecs : Int) :
    Normalized (normalizeImpl secs nsecs) ∧
    toNanosSpec (normalizeImpl secs nsecs) = secs * NANOS_PER_SEC + nsecs := by
  unfold normalizeImpl Normalized toNanosSpec
  split
  · rename_i h
    exact ⟨h, rfl⟩
  · have hb := tdiv_rem_bounds nsecs
    dsimp only at hb ⊢
    unfold NANOS_PER_SEC at hb ⊢
    split
    · dsimp only; refine ⟨⟨by omega, by omega⟩, by omega⟩
    · dsimp only; refine ⟨⟨by omega, by omega⟩, by omega⟩

/-- Theorem 2: `fromNanosImpl` equals `fromNanosSpec`, is normalized, and
inverts `toNanosSpec`. -/
theorem fromNanos_eq_spec (n : Int) :
    fromNanosImpl n = fromNanosSpec n ∧
    Normalized (fromNanosImpl n) ∧
    toNanosSpec (fromNanosImpl n) = n := by
  have hb := tdiv_rem_bounds n
  dsimp only at hb
  have hnorm : Normalized (fromNanosImpl n) ∧ toNanosSpec (fromNanosImpl n) = n := by
    unfold fromNanosImpl Normalized toNanosSpec
    dsimp only
    unfold NANOS_PER_SEC at hb ⊢
    split
    · dsimp only; refine ⟨⟨by omega, by omega⟩, by omega⟩
    · dsimp only; refine ⟨⟨by omega, by omega⟩, by omega⟩
  have heq : fromNanosImpl n = fromNanosSpec n := by
    rcases hnorm with ⟨⟨h1, h2⟩, hval⟩
    unfold toNanosSpec at hval
    unfold fromNanosSpec
    cases hd : fromNanosImpl n with
    | mk s ns =>
      simp only [hd] at h1 h2 hval
      have hs : s = n / NANOS_PER_SEC := by
        unfold NANOS_PER_SEC at *; omega
      have hns : ns = n % NANOS_PER_SEC := by
        unfold NANOS_PER_SEC at *; omega
      rw [hs, hns]
  exact ⟨heq, hnorm.1, hnorm.2⟩

/-- Theorem 3: `addImpl` preserves `Normalized` and is a group homomorphism to `ℤ`. -/
theorem add_sound (a b : Dur) (ha : Normalized a) (hb : Normalized b) :
    Normalized (addImpl a b) ∧
    toNanosSpec (addImpl a b) = toNanosSpec a + toNanosSpec b := by
  rcases ha with ⟨ha1, ha2⟩
  rcases hb with ⟨hb1, hb2⟩
  unfold addImpl Normalized toNanosSpec NANOS_PER_SEC at *
  dsimp only
  split <;> omega

/-- Theorem 4: `subImpl` preserves `Normalized` and is an exact subtraction homomorphism. -/
theorem sub_sound (a b : Dur) (ha : Normalized a) (hb : Normalized b) :
    Normalized (subImpl a b) ∧
    toNanosSpec (subImpl a b) = toNanosSpec a - toNanosSpec b := by
  rcases ha with ⟨ha1, ha2⟩
  rcases hb with ⟨hb1, hb2⟩
  unfold subImpl Normalized toNanosSpec NANOS_PER_SEC at *
  dsimp only
  split <;> omega

/-- Theorem 5: `negImpl` preserves `Normalized`, negates exact nanoseconds, and is involutive. -/
theorem neg_sound (a : Dur) (ha : Normalized a) :
    Normalized (negImpl a) ∧
    toNanosSpec (negImpl a) = -toNanosSpec a ∧
    negImpl (negImpl a) = a := by
  rcases ha with ⟨ha1, ha2⟩
  unfold negImpl Normalized toNanosSpec NANOS_PER_SEC at *
  by_cases h0 : a.nsecs = 0
  · simp only [h0, beq_self_eq_true, ite_true]
    refine ⟨by omega, by omega, ?_⟩
    cases a; simp at h0; subst h0; simp
  · have hne : (a.nsecs == 0) = false := beq_false_of_ne h0
    simp only [hne, Bool.false_eq_true, ite_false]
    have hne2 : (1000000000 - a.nsecs == 0) = false := beq_false_of_ne (by omega)
    simp only [hne2, Bool.false_eq_true, ite_false]
    refine ⟨by omega, by omega, ?_⟩
    cases a; simp only [Dur.mk.injEq]; omega

/-- Theorem 6: `absImpl` preserves `Normalized` and computes `|toNanosSpec a|`. -/
theorem abs_sound (a : Dur) (ha : Normalized a) :
    Normalized (absImpl a) ∧
    toNanosSpec (absImpl a) = Int.ofNat (toNanosSpec a).natAbs := by
  have hneg := neg_sound a ha
  rcases ha with ⟨ha1, ha2⟩
  unfold absImpl
  by_cases hlt : a.secs < 0
  · simp only [hlt, ite_true]
    refine ⟨hneg.1, ?_⟩
    rw [hneg.2.1]
    unfold toNanosSpec NANOS_PER_SEC at *
    have hneg_val : a.secs * 1000000000 + a.nsecs ≤ 0 := by omega
    simp only [Int.ofNat_eq_natCast]
    rw [Int.ofNat_natAbs_of_nonpos hneg_val]
  · simp only [hlt, ite_false]
    refine ⟨⟨ha1, ha2⟩, ?_⟩
    unfold toNanosSpec NANOS_PER_SEC at *
    have hpos_val : 0 ≤ a.secs * 1000000000 + a.nsecs := by omega
    simp only [Int.ofNat_eq_natCast]
    rw [Int.ofNat_natAbs_of_nonneg hpos_val]

/-- Theorem 7: Signed truncation identity (`secs * 10^9 + subsec_nanos = nanos`)
and exact sign-matching subsec bounds. -/
theorem secs_subsec_identity (d : Dur) (hd : Normalized d) :
    secsImpl d * NANOS_PER_SEC + subsecNanosImpl d = nanosImpl d ∧
    -NANOS_PER_SEC < subsecNanosImpl d ∧ subsecNanosImpl d < NANOS_PER_SEC ∧
    (toNanosSpec d ≥ 0 → secsImpl d ≥ 0 ∧ subsecNanosImpl d ≥ 0) ∧
    (toNanosSpec d ≤ 0 → secsImpl d ≤ 0 ∧ subsecNanosImpl d ≤ 0) := by
  rcases hd with ⟨h1, h2⟩
  unfold secsImpl subsecNanosImpl nanosImpl toNanosSpec NANOS_PER_SEC at *
  split <;> omega

/-- Theorem 8: Lexicographic `<` on normalized `Dur` coincides identically with `<`
on integer nanoseconds. -/
theorem lt_iff_toNanos_lt (a b : Dur) (ha : Normalized a) (hb : Normalized b) :
    ltImpl a b = true ↔ toNanosSpec a < toNanosSpec b := by
  rcases ha with ⟨ha1, ha2⟩
  rcases hb with ⟨hb1, hb2⟩
  unfold ltImpl toNanosSpec NANOS_PER_SEC at *
  simp only [Bool.or_eq_true, Bool.and_eq_true, decide_eq_true_eq, beq_iff_eq]
  omega

end Tempo.Duration
