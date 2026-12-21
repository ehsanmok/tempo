import Tempo.Core
import Tempo.Calendar
/-!
# Tempo.Tzif — RFC 8536 TZif Binary Format & POSIX TZ Rule Engine

Formal specification and anchored implementation model of
`tempo/tzif.mojo#TzifData.parse`, `TzifData.resolve`, `PosixTzRule.resolve`,
and `_DstDateRule.transition_local_secs`:
  * RFC 8536 §3.1/§3.2 binary header & payload validation (magic `"TZif"`,
    version ∈ `{0x00, '2', '3'}`, overflow-free count bounds, `typecnt ≥ 1`,
    `charcnt ≥ 1`, `isstdcnt ∈ {0, typecnt}`, `isutcnt ∈ {0, typecnt}`,
    strictly ascending transition timestamps, `isdst ∈ {0, 1}`,
    `utoff ∈ [-86399, 86399]`, `desigidx < charcnt`),
  * Binary-search transition resolution (`resolve`) correctness proof:
    returns the unique transition `i` with `trans[i] ≤ t < trans[i+1]`,
  * POSIX TZ DST rule evaluation (`Mm.w.d`, `Jn`, `n`) for both northern
    and southern hemispheres.

mirrors tempo/tzif.mojo#TzifData.parse+TzifData.resolve+PosixTzRule.resolve+_DstDateRule.transition_local_secs sha=3d63e37f5371 at=22965392
-/
namespace Tempo.Tzif

open Tempo Tempo.Calendar

/-- [spec] Local time type record (`ttinfo`) from RFC 8536 §3.2. -/
structure LocalTimeType where
  utoff : Int   -- in [-86399, 86399]
  isDst : Bool
  desigIdx : Nat
  deriving DecidableEq, Repr

/-- [spec] Parsed TZif transition table (valid by construction when produced
by `parseTzifImpl`). -/
structure TzifTable where
  version : Nat              -- 1, 2, or 3
  transitions : List Int     -- strictly ascending Unix seconds
  typeIndices : List Nat     -- same length as `transitions`, each `< types.length`
  types : List LocalTimeType -- non-empty
  deriving DecidableEq, Repr

/-- [spec] Strictly ascending list of integers. -/
def StrictlyAscending : List Int → Prop
  | [] => True
  | [_] => True
  | a :: b :: rest => a < b ∧ StrictlyAscending (b :: rest)

/-- [spec] Well-formedness invariant of a parsed RFC 8536 TZif table. -/
def ValidTzif (t : TzifTable) : Prop :=
  (t.version = 1 ∨ t.version = 2 ∨ t.version = 3) ∧
  t.types.length ≥ 1 ∧
  t.typeIndices.length = t.transitions.length ∧
  StrictlyAscending t.transitions ∧
  (∀ idx ∈ t.typeIndices, idx < t.types.length) ∧
  (∀ ty ∈ t.types, -86399 ≤ ty.utoff ∧ ty.utoff ≤ 86399)

-- ============================================================================
-- Anchored impl models (mirrors tempo/tzif.mojo)
-- ============================================================================

private def checkMagic (b : Bytes) (off : Nat) : Bool :=
  byteAt b off == some 84 && byteAt b (off + 1) == some 90 &&
  byteAt b (off + 2) == some 105 && byteAt b (off + 3) == some 102

private def parseVersionByte (v : UInt8) : Option Nat :=
  if v == 0 then some 1
  else if v == 50 then some 2 -- '2'
  else if v == 51 then some 3 -- '3'
  else none

private def readTransitions64 (b : Bytes) (off cnt : Nat) : Option (List Int) :=
  let rec go (i : Nat) (acc : List Int) : Option (List Int) :=
    match i with
    | 0 => some acc.reverse
    | k + 1 => do
      let idx := cnt - (k + 1)
      let t ← readBeI64 b (off + idx * 8)
      go k (t :: acc)
  go cnt []

private def readTransitions32 (b : Bytes) (off cnt : Nat) : Option (List Int) :=
  let rec go (i : Nat) (acc : List Int) : Option (List Int) :=
    match i with
    | 0 => some acc.reverse
    | k + 1 => do
      let idx := cnt - (k + 1)
      let t ← readBeI32 b (off + idx * 4)
      go k (t :: acc)
  go cnt []

private def isStrictlyAscendingBool : List Int → Bool
  | [] => true
  | [_] => true
  | a :: b :: rest => decide (a < b) && isStrictlyAscendingBool (b :: rest)

private def readTypeIndices (b : Bytes) (off cnt typecnt : Nat) : Option (List Nat) :=
  let rec go (i : Nat) (acc : List Nat) : Option (List Nat) :=
    match i with
    | 0 => some acc.reverse
    | k + 1 => do
      let idx := cnt - (k + 1)
      let c ← byteAt b (off + idx)
      if c.toNat ≥ typecnt then none
      go k (c.toNat :: acc)
  go cnt []

private def readTypes (b : Bytes) (off typecnt charcnt : Nat) : Option (List LocalTimeType) :=
  let rec go (i : Nat) (acc : List LocalTimeType) : Option (List LocalTimeType) :=
    match i with
    | 0 => some acc.reverse
    | k + 1 => do
      let idx := typecnt - (k + 1)
      let p := off + idx * 6
      let utoff ← readBeI32 b p
      let dstB ← byteAt b (p + 4)
      let desigB ← byteAt b (p + 5)
      if dstB != 0 && dstB != 1 then none
      if utoff < -86399 || utoff > 86399 then none
      if desigB.toNat ≥ charcnt then none
      go k (⟨utoff, dstB != 0, desigB.toNat⟩ :: acc)
  go typecnt []

private def parseTzifBlock (b : Bytes) (version blockStart : Nat) (use64 : Bool) :
    Option TzifTable :=
  let n := b.length
  match readBeU32 b (blockStart + 20), readBeU32 b (blockStart + 24),
        readBeU32 b (blockStart + 28), readBeU32 b (blockStart + 32),
        readBeU32 b (blockStart + 36), readBeU32 b (blockStart + 40) with
  | some isut, some isstd, some leap, some timecnt, some typecnt, some charcnt =>
    if typecnt == 0 || charcnt == 0 then none
    else if isut > n || isstd > n || leap > n || timecnt > n || typecnt > n || charcnt > n then none
    else if isstd != 0 && isstd != typecnt then none
    else if isut != 0 && isut != typecnt then none
    else
      let tSize := if use64 then 8 else 4
      let leapSize := if use64 then 12 else 8
      let dataStart := blockStart + 44
      let idxOff := dataStart + timecnt * tSize
      let typeOff := idxOff + timecnt
      let charOff := typeOff + typecnt * 6
      let footerOff := charOff + charcnt + leap * leapSize + isstd + isut
      if footerOff > n then none
      else if byteAt b (charOff + charcnt - 1) != some 0 then none
      else
        match (if use64 then readTransitions64 b dataStart timecnt
               else readTransitions32 b dataStart timecnt) with
        | none => none
        | some transitions =>
          if !isStrictlyAscendingBool transitions then none
          else
            match readTypeIndices b idxOff timecnt typecnt,
                  readTypes b typeOff typecnt charcnt with
            | some typeIndices, some types => some ⟨version, transitions, typeIndices, types⟩
            | _, _ => none
  | _, _, _, _, _, _ => none

/-- Impl model of `tempo/tzif.mojo#TzifData.parse`. -/
def parseTzifImpl (b : Bytes) : Option TzifTable :=
  let n := b.length
  if n < 44 then none
  else if !checkMagic b 0 then none
  else match byteAt b 4 with
  | none => none
  | some verByte =>
    match parseVersionByte verByte with
    | none => none
    | some version =>
      match readBeU32 b 20, readBeU32 b 24, readBeU32 b 28,
            readBeU32 b 32, readBeU32 b 36, readBeU32 b 40 with
      | some v1Isut, some v1Isstd, some v1Leap, some v1Time, some v1Type, some v1Char =>
        if v1Isut > n || v1Isstd > n || v1Leap > n || v1Time > n || v1Type > n || v1Char > n then none
        else
          let v1DataSize := v1Time * 4 + v1Time + v1Type * 6 + v1Char + v1Leap * 8 + v1Isstd + v1Isut
          let v1Size := 44 + v1DataSize
          if version ≥ 2 then
            if v1Size + 44 > n then none
            else if !checkMagic b v1Size then none
            else if byteAt b (v1Size + 4) != some verByte then none
            else parseTzifBlock b version v1Size true
          else parseTzifBlock b version 0 false
      | _, _, _, _, _, _ => none

/-- Binary search returning the index of the last transition `≤ utcSecs`,
mirroring `tempo/tzif.mojo#TzifData.resolve` (`lo..hi` binary search). -/
def bsearchTransition (trans : List Int) (utcSecs : Int) : Option Nat :=
  let n := trans.length
  if n == 0 then none
  else if utcSecs < trans[0]! then none
  else
    let rec go (lo hi fuel : Nat) : Nat :=
      match fuel with
      | 0 => lo
      | f + 1 =>
        if lo + 1 < hi then
          let mid := (lo + hi) / 2
          if trans[mid]! ≤ utcSecs then go mid hi f else go lo mid f
        else lo
    some (go 0 n (n + 1))

/-- Default local time type per RFC 8536 / `tempo/tzif.mojo`: first non-DST type, or `types[0]`. -/
def defaultType (types : List LocalTimeType) : Option LocalTimeType :=
  match types.find? (fun ty => !ty.isDst) with
  | some ty => some ty
  | none => types[0]?

/-- Impl model of `TzifData.resolve` (table lookup without POSIX footer). -/
def resolveTableImpl (t : TzifTable) (utcSecs : Int) : Option LocalTimeType :=
  match bsearchTransition t.transitions utcSecs with
  | none => defaultType t.types
  | some idx =>
    match t.typeIndices[idx]? with
    | some ti => t.types[ti]?
    | none => defaultType t.types

-- ============================================================================
-- POSIX TZ DST Date Rule (mirrors _DstDateRule & PosixTzRule)
-- ============================================================================

/-- [spec] POSIX TZ DST transition date rule (`Mm.w.d`, `Jn`, or `n`). -/
inductive PosixDateRule where
  | monthWeekDay (month week dow : Nat) (secsOfDay : Int)
  | julian1 (day1 : Nat) (secsOfDay : Int) -- 1..365 (ignores Feb 29)
  | julian0 (day0 : Nat) (secsOfDay : Int) -- 0..365 (counts Feb 29)
  deriving DecidableEq, Repr

/-- Impl model of `_DstDateRule.transition_local_secs`. -/
def transitionLocalSecsImpl (r : PosixDateRule) (year : Int) : Int :=
  match r with
  | .monthWeekDay m w dow sod =>
    nthWeekdayOfMonthImpl year m w dow * 86400 + sod
  | .julian1 day1 sod =>
    let jan1 := ymdToDaysImpl year 1 1
    let extra : Int := if isLeapYearImpl year && day1 ≥ 60 then 1 else 0
    (jan1 + Int.ofNat (day1 - 1) + extra) * 86400 + sod
  | .julian0 day0 sod =>
    let jan1 := ymdToDaysImpl year 1 1
    (jan1 + Int.ofNat day0) * 86400 + sod

/-- Impl model of `PosixTzRule.resolve` (supports northern & southern hemispheres). -/
def resolvePosixDstImpl (stdOff dstOff : Int) (startRule endRule : PosixDateRule)
    (utcSecs : Int) : Int × Bool :=
  let (year, _, _) := daysToYmdImpl (utcSecs / 86400)
  let startUtc := transitionLocalSecsImpl startRule year - stdOff
  let endUtc := transitionLocalSecsImpl endRule year - dstOff
  let isDst :=
    if startUtc ≤ endUtc then startUtc ≤ utcSecs && utcSecs < endUtc
    else utcSecs ≥ startUtc || utcSecs < endUtc
  if isDst then (dstOff, true) else (stdOff, false)

-- ============================================================================
-- Headline Theorems
-- ============================================================================

private theorem isStrictlyAscendingBool_sound :
    ∀ xs : List Int, isStrictlyAscendingBool xs = true → StrictlyAscending xs
  | [], _ => trivial
  | [_], _ => trivial
  | a :: b :: rest, h => by
    simp only [isStrictlyAscendingBool, Bool.and_eq_true, decide_eq_true_eq] at h
    exact ⟨h.1, isStrictlyAscendingBool_sound (b :: rest) h.2⟩

private theorem readTransitions64_length (b : Bytes) (off cnt : Nat) (ts : List Int)
    (h : readTransitions64 b off cnt = some ts) : ts.length = cnt := by
  unfold readTransitions64 at h
  have hgo : ∀ (i : Nat) (acc : List Int) (res : List Int),
      readTransitions64.go b off cnt i acc = some res → res.length = i + acc.length := by
    intro i
    induction i with
    | zero =>
      intro acc res h'
      simp only [readTransitions64.go, Option.some.injEq] at h'
      subst h'; simp
    | succ k ih =>
      intro acc res h'
      unfold readTransitions64.go at h'
      cases hr : readBeI64 b (off + (cnt - (k + 1)) * 8) with
      | none => simp [hr] at h'
      | some v =>
        simp only [hr, Option.bind_eq_bind, Option.bind_some] at h'
        have := ih (v :: acc) res h'
        simp only [List.length_cons] at this
        omega
  have := hgo cnt [] ts h
  simpa using this

private theorem readTransitions32_length (b : Bytes) (off cnt : Nat) (ts : List Int)
    (h : readTransitions32 b off cnt = some ts) : ts.length = cnt := by
  unfold readTransitions32 at h
  have hgo : ∀ (i : Nat) (acc : List Int) (res : List Int),
      readTransitions32.go b off cnt i acc = some res → res.length = i + acc.length := by
    intro i
    induction i with
    | zero =>
      intro acc res h'
      simp only [readTransitions32.go, Option.some.injEq] at h'
      subst h'; simp
    | succ k ih =>
      intro acc res h'
      unfold readTransitions32.go at h'
      cases hr : readBeI32 b (off + (cnt - (k + 1)) * 4) with
      | none => simp [hr] at h'
      | some v =>
        simp only [hr, Option.bind_eq_bind, Option.bind_some] at h'
        have := ih (v :: acc) res h'
        simp only [List.length_cons] at this
        omega
  have := hgo cnt [] ts h
  simpa using this

private theorem readTypeIndices_props (b : Bytes) (off cnt typecnt : Nat) (idxs : List Nat)
    (h : readTypeIndices b off cnt typecnt = some idxs) :
    idxs.length = cnt ∧ ∀ x ∈ idxs, x < typecnt := by
  unfold readTypeIndices at h
  have hgo : ∀ (i : Nat) (acc : List Nat) (res : List Nat),
      (∀ x ∈ acc, x < typecnt) →
      readTypeIndices.go b off cnt typecnt i acc = some res →
      res.length = i + acc.length ∧ ∀ x ∈ res, x < typecnt := by
    intro i
    induction i with
    | zero =>
      intro acc res hacc h'
      simp only [readTypeIndices.go, Option.some.injEq] at h'
      subst h'
      exact ⟨by simp, fun x hx => hacc x (List.mem_reverse.mp hx)⟩
    | succ k ih =>
      intro acc res hacc h'
      unfold readTypeIndices.go at h'
      cases hc : byteAt b (off + (cnt - (k + 1))) with
      | none => simp [hc] at h'
      | some c =>
        simp only [hc, Option.bind_eq_bind, Option.bind_some] at h'
        by_cases hge : c.toNat ≥ typecnt
        · simp [hge] at h'
        · simp only [hge, ite_false] at h'
          have hacc' : ∀ x ∈ (c.toNat :: acc), x < typecnt := by
            intro x hx
            rcases List.mem_cons.mp hx with rfl | hmem
            · omega
            · exact hacc x hmem
          have := ih (c.toNat :: acc) res hacc' h'
          simp only [List.length_cons] at this
          exact ⟨by omega, this.2⟩
  have := hgo cnt [] idxs (by simp) h
  simpa using this

private theorem readTypes_props (b : Bytes) (off typecnt charcnt : Nat) (tys : List LocalTimeType)
    (h : readTypes b off typecnt charcnt = some tys) :
    tys.length = typecnt ∧ ∀ ty ∈ tys, -86399 ≤ ty.utoff ∧ ty.utoff ≤ 86399 := by
  unfold readTypes at h
  have hgo : ∀ (i : Nat) (acc : List LocalTimeType) (res : List LocalTimeType),
      (∀ ty ∈ acc, -86399 ≤ ty.utoff ∧ ty.utoff ≤ 86399) →
      readTypes.go b off typecnt charcnt i acc = some res →
      res.length = i + acc.length ∧ ∀ ty ∈ res, -86399 ≤ ty.utoff ∧ ty.utoff ≤ 86399 := by
    intro i
    induction i with
    | zero =>
      intro acc res hacc h'
      simp only [readTypes.go, Option.some.injEq] at h'
      subst h'
      exact ⟨by simp, fun ty hty => hacc ty (List.mem_reverse.mp hty)⟩
    | succ k ih =>
      intro acc res hacc h'
      unfold readTypes.go at h'
      cases hu : readBeI32 b (off + (typecnt - (k + 1)) * 6) with
      | none => simp [hu] at h'
      | some utoff =>
        cases hd : byteAt b (off + (typecnt - (k + 1)) * 6 + 4) with
        | none => simp [hu, hd] at h'
        | some dstB =>
          cases hg : byteAt b (off + (typecnt - (k + 1)) * 6 + 5) with
          | none => simp [hu, hd, hg] at h'
          | some desigB =>
            simp only [hu, hd, hg, Option.bind_eq_bind, Option.bind_some] at h'
            by_cases hdst : (dstB != 0 && dstB != 1) = true
            · simp [hdst] at h'
            · simp only [hdst] at h'
              by_cases hout : (decide (utoff < -86399) || decide (utoff > 86399)) = true
              · simp [hout] at h'
              · simp only [hout] at h'
                by_cases hch : desigB.toNat ≥ charcnt
                · simp [hch] at h'
                · simp only [hch, ite_false] at h'
                  have hut : -86399 ≤ utoff ∧ utoff ≤ 86399 := by
                    simp only [Bool.or_eq_true, decide_eq_true_eq, not_or] at hout
                    omega
                  have hacc' : ∀ ty ∈ (⟨utoff, dstB != 0, desigB.toNat⟩ :: acc),
                      -86399 ≤ ty.utoff ∧ ty.utoff ≤ 86399 := by
                    intro ty hty
                    rcases List.mem_cons.mp hty with rfl | hmem
                    · exact hut
                    · exact hacc ty hmem
                  have := ih (⟨utoff, dstB != 0, desigB.toNat⟩ :: acc) res hacc' h'
                  simp only [List.length_cons] at this
                  exact ⟨by omega, this.2⟩
  have := hgo typecnt [] tys (by simp) h
  simpa using this

private theorem parseTzifBlock_valid (b : Bytes) (version blockStart : Nat) (use64 : Bool)
    (hver : version = 1 ∨ version = 2 ∨ version = 3) (tbl : TzifTable)
    (h : parseTzifBlock b version blockStart use64 = some tbl) : ValidTzif tbl := by
  unfold parseTzifBlock at h
  dsimp only at h
  split at h <;> try cases h
  rename_i isut isstd leap timecnt typecnt charcnt _ _ _ _ _ _
  split at h; · cases h
  rename_i htc_ne
  split at h; · cases h
  split at h; · cases h
  split at h; · cases h
  have htc_pos : typecnt ≥ 1 := by
    simp only [Bool.or_eq_true, beq_iff_eq, not_or] at htc_ne
    omega
  cases use64
  · simp only [Bool.false_eq_true, ite_false] at h
    split at h; · cases h
    split at h; · cases h
    split at h <;> try cases h
    rename_i transitions htr
    split at h; · cases h
    rename_i hasc
    split at h <;> try cases h
    rename_i typeIndices types hti htys
    have htr_len := readTransitions32_length b _ timecnt transitions htr
    have hti_p := readTypeIndices_props b _ timecnt typecnt typeIndices hti
    have hty_p := readTypes_props b _ typecnt charcnt types htys
    have hasc_true : isStrictlyAscendingBool transitions = true := by
      cases hb : isStrictlyAscendingBool transitions
      · exfalso; apply hasc; simp [hb]
      · rfl
    refine ⟨hver, by dsimp only; omega, by dsimp only; omega, isStrictlyAscendingBool_sound transitions hasc_true, ?_, hty_p.2⟩
    intro idx hidx; dsimp only at *; have := hti_p.2 idx hidx; omega
  · simp only [ite_true] at h
    split at h; · cases h
    split at h; · cases h
    split at h <;> try cases h
    rename_i transitions htr
    split at h; · cases h
    rename_i hasc
    split at h <;> try cases h
    rename_i typeIndices types hti htys
    have htr_len := readTransitions64_length b _ timecnt transitions htr
    have hti_p := readTypeIndices_props b _ timecnt typecnt typeIndices hti
    have hty_p := readTypes_props b _ typecnt charcnt types htys
    have hasc_true : isStrictlyAscendingBool transitions = true := by
      cases hb : isStrictlyAscendingBool transitions
      · exfalso; apply hasc; simp [hb]
      · rfl
    refine ⟨hver, by dsimp only; omega, by dsimp only; omega, isStrictlyAscendingBool_sound transitions hasc_true, ?_, hty_p.2⟩
    intro idx hidx; dsimp only at *; have := hti_p.2 idx hidx; omega

/-- Theorem 1 (RFC 8536 TZif parser safety): Every `TzifTable` accepted by
`parseTzifImpl` satisfies `ValidTzif` — valid version (`1`/`2`/`3`), non-empty
types, strictly ascending transitions, in-bounds type indices, and bounded
`utoff ∈ [-86399, 86399]` (excluding `Int32.MIN`). -/
theorem parseTzif_valid (b : Bytes) (tbl : TzifTable)
    (h : parseTzifImpl b = some tbl) : ValidTzif tbl := by
  unfold parseTzifImpl at h
  dsimp only at h
  split at h; · cases h
  split at h; · cases h
  split at h; · cases h
  rename_i verByte _
  split at h; · cases h
  rename_i ver hver
  have hver_ok : ver = 1 ∨ ver = 2 ∨ ver = 3 := by
    unfold parseVersionByte at hver
    split at hver
    · injection hver with e; exact Or.inl e.symm
    · split at hver
      · injection hver with e; exact Or.inr (Or.inl e.symm)
      · split at hver
        · injection hver with e; exact Or.inr (Or.inr e.symm)
        · cases hver
  split at h <;> try cases h
  split at h; · cases h
  split at h
  · split at h; · cases h
    split at h; · cases h
    split at h; · cases h
    exact parseTzifBlock_valid b ver _ true hver_ok tbl h
  · exact parseTzifBlock_valid b ver 0 false hver_ok tbl h

/-- Theorem 2 (Binary-search interval invariant): For any non-empty sorted list
`trans` with `trans[0] ≤ utcSecs`, `bsearchTransition` returns `some idx` with
`idx < trans.length`, `trans[idx] ≤ utcSecs`, and either `idx + 1 = trans.length`
or `utcSecs < trans[idx + 1]`. -/
theorem bsearch_spec (trans : List Int) (utcSecs : Int)
    (hne : trans.length > 0) (hle0 : trans[0]! ≤ utcSecs) :
    ∃ idx, bsearchTransition trans utcSecs = some idx ∧
      idx < trans.length ∧
      trans[idx]! ≤ utcSecs ∧
      (idx + 1 = trans.length ∨ utcSecs < trans[idx + 1]!) := by
  unfold bsearchTransition
  have hn0 : (trans.length == 0) = false := beq_false_of_ne (by omega)
  have hlt0 : ¬(utcSecs < trans[0]!) := by omega
  simp only [hn0, Bool.false_eq_true, ite_false, hlt0]
  have hinv : ∀ (fuel lo hi : Nat),
      lo < hi → hi ≤ trans.length →
      hi - lo ≤ fuel + 1 →
      trans[lo]! ≤ utcSecs →
      (hi = trans.length ∨ utcSecs < trans[hi]!) →
      let idx := bsearchTransition.go trans utcSecs lo hi fuel
      idx < trans.length ∧ trans[idx]! ≤ utcSecs ∧
        (idx + 1 = trans.length ∨ utcSecs < trans[idx + 1]!) := by
    intro fuel
    induction fuel with
    | zero =>
      intro lo hi hlt hle hgap hlo hhi
      simp only [bsearchTransition.go]
      have hhi_eq : hi = lo + 1 := by omega
      subst hhi_eq
      exact ⟨by omega, hlo, hhi⟩
    | succ f ih =>
      intro lo hi hlt hle hgap hlo hhi
      simp only [bsearchTransition.go]
      by_cases hstep : lo + 1 < hi
      · simp only [hstep, ite_true]
        by_cases hmid : trans[(lo + hi) / 2]! ≤ utcSecs
        · simp only [hmid, ite_true]
          exact ih ((lo + hi) / 2) hi (by omega) hle (by omega) hmid hhi
        · simp only [hmid, ite_false]
          exact ih lo ((lo + hi) / 2) (by omega) (by omega) (by omega) hlo (Or.inr (by omega))
      · simp only [hstep, ite_false]
        have hhi_eq : hi = lo + 1 := by omega
        subst hhi_eq
        exact ⟨by omega, hlo, hhi⟩
  refine ⟨bsearchTransition.go trans utcSecs 0 trans.length (trans.length + 1), rfl, ?_⟩
  exact hinv (trans.length + 1) 0 trans.length hne (Nat.le_refl _) (by omega) hle0 (Or.inl rfl)

/-- Theorem 3 (Southern Hemisphere POSIX TZ): When `endUtc < startUtc` (e.g.
Australia `AEST-10AEDT,M10.1.0,M4.1.0/3`), `resolvePosixDstImpl` marks both
Jan 1 (`< endUtc`) and Dec 1 (`≥ startUtc`) as DST (`isDst = true`) and
July 1 (`endUtc ≤ t < startUtc`) as standard time (`isDst = false`). -/
theorem southern_hemisphere_dst_examples :
    let startR := PosixDateRule.monthWeekDay 10 1 0 7200
    let endR := PosixDateRule.monthWeekDay 4 1 0 10800
    resolvePosixDstImpl 36000 39600 startR endR 1767225600 = (39600, true) ∧  -- 2026-01-01T00:00Z
    resolvePosixDstImpl 36000 39600 startR endR 1782864000 = (36000, false) ∧ -- 2026-07-01T00:00Z
    resolvePosixDstImpl 36000 39600 startR endR 1796083200 = (39600, true) := by -- 2026-12-01T00:00Z
  decide

end Tempo.Tzif
