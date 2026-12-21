import Tempo.Core
import Tempo.Calendar
/-!
# Tempo.Rfc3339 — RFC 3339 §5.6 Date-Time Codec

Independent RFC 3339 §5.6 specification, anchored implementation model of
`tempo/_codec.mojo#parse_rfc3339_checked` + `format_iso8601_buf`, leap-second
§5.6 validity proofs (`sec == 60` valid iff UTC time-of-day is `23:59:60`,
clamped to `59`), and the ISO 8601 / RFC 3339 format-parse round-trip theorem.

mirrors tempo/_codec.mojo#parse_rfc3339_checked+format_iso8601_buf sha=9eae7aa38941 at=57c78983
-/
namespace Tempo.Rfc3339

open Tempo Tempo.Calendar

def SECS_PER_DAY : Int := 86400

/-- [spec] Parsed RFC 3339 timestamp: `(utcSecs, nsecs, offsetSecs)`. -/
structure ParsedRfc3339 where
  utcSecs : Int
  nsecs : Nat
  offsetSecs : Int
  deriving DecidableEq, Repr

/-- [spec] RFC 3339 §5.6 leap-second predicate: `sec = 60` is valid iff the
equivalent UTC time-of-day is `23:59:60` (`(localTod - offset) mod 86400 = 86340`). -/
def ValidLeapSecondSpec (h mi offsetSecs : Int) : Prop :=
  (h * 3600 + mi * 60 - offsetSecs) % 86400 = 86340

/-- [spec] Valid UTC offset seconds per RFC 3339 (`-23:59 .. +23:59`). -/
def ValidOffsetSpec (offH offM : Nat) : Prop :=
  offH ≤ 23 ∧ offM ≤ 59

-- ============================================================================
-- Anchored impl models (mirrors tempo/_codec.mojo)
-- ============================================================================

/-- Parse fractional digits after `.` into nanoseconds `[0, 999_999_999]` plus new cursor. -/
private def parseFracAux (b : Bytes) (pos : Nat) : Nat → Nat → Nat → Nat × Nat × Nat
  | 0, acc, mult => (pos, acc, mult)
  | fuel + 1, acc, mult =>
    match byteAt b pos with
    | some c =>
      match digitOf c with
      | some d =>
        let acc' := if mult > 0 then acc + d * mult else acc
        let mult' := mult / 10
        parseFracAux b (pos + 1) fuel acc' mult'
      | none => (pos, acc, mult)
    | none => (pos, acc, mult)

/-- Impl model of `tempo/_codec.mojo#parse_rfc3339_checked` (`require_tz = true`). -/
def parseRfc3339Impl (b : Bytes) : Option ParsedRfc3339 :=
  let n := b.length
  if n < 20 then none
  else
    match byteAt b 4, byteAt b 7, byteAt b 10, byteAt b 13, byteAt b 16 with
    | some s4, some s7, some s10, some s13, some s16 =>
      if s4 != 45 || s7 != 45 || s13 != 58 || s16 != 58 then none
      else if s10 != 84 && s10 != 116 && s10 != 32 then none
      else
        match parseFixedDigits b 0 4, parseFixedDigits b 5 2, parseFixedDigits b 8 2,
              parseFixedDigits b 11 2, parseFixedDigits b 14 2, parseFixedDigits b 17 2 with
        | some y, some mo, some d, some h, some mi, some sec =>
          if mo < 1 || mo > 12 then none
          else if d < 1 || d > daysInMonthImpl (Int.ofNat y) mo then none
          else if h > 23 || mi > 59 || sec > 60 then none
          else
            let fracOpt : Option (Nat × Nat) :=
              match byteAt b 19 with
              | some 46 =>
                let (p', acc, _) := parseFracAux b 20 (n - 20) 0 100000000
                if p' == 20 then none else some (p', acc)
              | _ => some (19, 0)
            match fracOpt with
            | none => none
            | some (pos, nsecs) =>
              let offOpt : Option Int :=
                match byteAt b pos with
                | none => none
                | some tzByte =>
                  if tzByte == 90 || tzByte == 122 then
                    if pos + 1 != n then none else some 0
                  else if tzByte == 43 || tzByte == 45 then
                    if pos + 6 != n then none
                    else if byteAt b (pos + 3) != some 58 then none
                    else
                      match parseFixedDigits b (pos + 1) 2, parseFixedDigits b (pos + 4) 2 with
                      | some oh, some om =>
                        if oh > 23 || om > 59 then none
                        else
                          let mag : Int := Int.ofNat (oh * 3600 + om * 60)
                          some (if tzByte == 45 then -mag else mag)
                      | _, _ => none
                  else none
              match offOpt with
              | none => none
              | some offsetSecs =>
                let clampedOpt : Option Nat :=
                  if sec == 60 then
                    let utcMod := (Int.ofNat (h * 3600 + mi * 60) - offsetSecs) % 86400
                    if utcMod != 86340 then none else some 59
                  else some sec
                match clampedOpt with
                | none => none
                | some clampedSec =>
                  let days := ymdToDaysImpl (Int.ofNat y) mo d
                  let utcSecs := days * SECS_PER_DAY +
                    Int.ofNat (h * 3600 + mi * 60 + clampedSec) - offsetSecs
                  some ⟨utcSecs, nsecs, offsetSecs⟩
        | _, _, _, _, _, _ => none
    | _, _, _, _, _ => none

/-- Format canonical 20-byte UTC RFC 3339 string `YYYY-MM-DDTHH:MM:SSZ`
(for `nsecs = 0` and year in `[0, 9999]`), mirroring `tempo/_codec.mojo#format_iso8601_buf`. -/
def formatIso8601UtcSecImpl (utcSecs : Int) : Bytes :=
  let days := utcSecs / SECS_PER_DAY
  let rem := (utcSecs % SECS_PER_DAY).toNat
  let (y, mo, d) := daysToYmdImpl days
  let h := rem / 3600
  let rem2 := rem - h * 3600
  let mi := rem2 / 60
  let sec := rem2 - mi * 60
  formatFixedDigits y.toNat 4 ++ [45] ++
  formatFixedDigits mo 2 ++ [45] ++
  formatFixedDigits d 2 ++ [84] ++
  formatFixedDigits h 2 ++ [58] ++
  formatFixedDigits mi 2 ++ [58] ++
  formatFixedDigits sec 2 ++ [90]

-- ============================================================================
-- Headline Theorems
-- ============================================================================

/-- Theorem 1 (Leap-second §5.6 soundness & strict `±HH:MM` offset):
`parseRfc3339Impl` accepts a leap second (`sec = 60`) on `2016-12-31T23:59:60Z`
and `2016-12-31T18:59:60-05:00`, clamping both to `2016-12-31T23:59:59Z`,
rejects non-`23:59` UTC leap seconds (`2016-12-31T12:34:60Z`,
`2016-12-31T23:59:60-05:00`), and rejects colonless ISO 8601 compact offsets
(`+0530`) forbidden by RFC 3339 §5.6 `time-numoffset`. -/
theorem rfc3339_leap_second_examples :
    parseRfc3339Impl (asciiBytes "2016-12-31T23:59:60Z") =
      some ⟨1483228799, 0, 0⟩ ∧
    parseRfc3339Impl (asciiBytes "2016-12-31T18:59:60-05:00") =
      some ⟨1483228799, 0, -18000⟩ ∧
    parseRfc3339Impl (asciiBytes "2016-12-31T12:34:60Z") = none ∧
    parseRfc3339Impl (asciiBytes "2016-12-31T23:59:60-05:00") = none ∧
    parseRfc3339Impl (asciiBytes "2026-07-04T12:34:56+0530") = none := by
  decide

/-- Theorem 2 (Subsecond bound): Any fractional-second accumulation produces
`nsecs < 1_000_000_000`. -/
theorem parseFracAux_bound (b : Bytes) (pos fuel acc mult : Nat)
    (h : acc + 10 * mult ≤ 1000000000) (hpos : mult > 0 ∨ acc < 1000000000) :
    (parseFracAux b pos fuel acc mult).2.1 < 1000000000 := by
  induction fuel generalizing pos acc mult with
  | zero =>
    simp only [parseFracAux]; omega
  | succ f ih =>
    simp only [parseFracAux]
    cases hb : byteAt b pos with
    | none => dsimp only; omega
    | some c =>
      dsimp only
      cases hd : digitOf c with
      | none => dsimp only; omega
      | some d =>
        dsimp only
        have hd9 : d ≤ 9 := by
          unfold digitOf at hd
          split at hd
          · injection hd with heq; omega
          · cases hd
        by_cases hm : mult > 0
        · simp only [hm, ite_true]
          have h1 : acc + d * mult + 10 * (mult / 10) ≤ acc + 10 * mult := by
            have hd_mul : d * mult ≤ 9 * mult := Nat.mul_le_mul_right mult hd9
            have hdiv : 10 * (mult / 10) ≤ mult := by omega
            omega
          have h2 : mult / 10 > 0 ∨ acc + d * mult < 1000000000 := by
            by_cases hm10 : mult ≥ 10
            · exact Or.inl (by omega)
            · right
              have hd_mul : d * mult ≤ 9 * mult := Nat.mul_le_mul_right mult hd9
              omega
          exact ih (pos + 1) (acc + d * mult) (mult / 10) (by omega) h2
        · simp only [hm, ite_false]
          have hm0 : mult = 0 := by omega
          subst hm0
          exact ih (pos + 1) acc 0 (by omega) (Or.inr (by omega))

/-- Helper: `parseFixedDigits` at an offset inside a list concatenation. -/
private theorem parseFixedDigits_append2 (p q : Bytes) (v : Nat) (hv : v < 100) :
    parseFixedDigits (p ++ formatFixedDigits v 2 ++ q) p.length 2 = some v := by
  have hb0 : byteAt (p ++ formatFixedDigits v 2 ++ q) p.length =
      some (UInt8.ofNat (48 + v / 10 % 10)) := by
    simp [byteAt, formatFixedDigits, List.append_assoc]
  have hb1 : byteAt (p ++ formatFixedDigits v 2 ++ q) (p.length + 1) =
      some (UInt8.ofNat (48 + v % 10)) := by
    simp [byteAt, formatFixedDigits, List.append_assoc]
  simp only [parseFixedDigits, hb0, hb1, Option.bind_eq_bind, Option.bind_some,
    Option.pure_def, digitOf, Nat.pow_zero, Nat.pow_one]
  rw [uint8_ofNat_toNat _ (by omega), uint8_ofNat_toNat _ (by omega)]
  have c1 : 48 ≤ 48 + v / 10 % 10 ∧ 48 + v / 10 % 10 ≤ 57 := by omega
  have c2 : 48 ≤ 48 + v % 10 ∧ 48 + v % 10 ≤ 57 := by omega
  simp only [c1, c2, and_self, ite_true, Option.bind_some]
  congr 1; omega

private theorem parseFixedDigits_prefix4 (q : Bytes) (v : Nat) (hv : v < 10000) :
    parseFixedDigits (formatFixedDigits v 4 ++ q) 0 4 = some v := by
  simp only [formatFixedDigits, List.cons_append, List.nil_append, parseFixedDigits,
    byteAt, List.getElem?_cons_zero, List.getElem?_cons_succ, Option.bind_eq_bind,
    Option.bind_some, Option.pure_def, digitOf, Nat.pow_zero, Nat.pow_one, Nat.div_one]
  rw [uint8_ofNat_toNat _ (by omega), uint8_ofNat_toNat _ (by omega),
      uint8_ofNat_toNat _ (by omega), uint8_ofNat_toNat _ (by omega)]
  have c0 : 48 ≤ 48 + v / 1000 % 10 ∧ 48 + v / 1000 % 10 ≤ 57 := by omega
  have c1 : 48 ≤ 48 + v / 100 % 10 ∧ 48 + v / 100 % 10 ≤ 57 := by omega
  have c2 : 48 ≤ 48 + v / 10 % 10 ∧ 48 + v / 10 % 10 ≤ 57 := by omega
  have c3 : 48 ≤ 48 + v % 10 ∧ 48 + v % 10 ≤ 57 := by omega
  simp only [c0, c1, c2, c3, and_self, ite_true, Option.bind_some]
  congr 1; omega

private theorem or_three_eq (r : Nat) : (r ||| 3) = 4 * (r / 4) + 3 := by
  apply Nat.eq_of_testBit_eq
  intro k; rw [Nat.testBit_or]
  match k with
  | 0 => simp [Nat.testBit_zero]; omega
  | 1 =>
    simp only [Nat.testBit, Nat.shiftRight_eq_div_pow]
    have h31 : (1 &&& 3 / 2 ^ 1 != 0) = true := by decide
    have hr1 : (1 &&& (4 * (r / 4) + 3) / 2 ^ 1 != 0) = true := by
      rw [Nat.and_comm, Nat.and_one_is_mod]
      have : (4 * (r / 4) + 3) / 2 ^ 1 % 2 = 1 := by omega
      simp [this]
    rw [h31, hr1, Bool.or_true]
  | k + 2 =>
    have h3k : Nat.testBit 3 (k + 2) = false := by
      simp only [Nat.testBit, Nat.shiftRight_eq_div_pow]
      have h4 : 4 ≤ 2 ^ (k + 2) := by
        calc 4 = 2 ^ 2 := by decide
             _ ≤ 2 ^ (k + 2) := Nat.pow_le_pow_right (by omega) (by omega)
      simp [Nat.div_eq_of_lt (by omega : 3 < 2 ^ (k + 2))]
    rw [h3k, Bool.or_false]
    simp only [Nat.testBit, Nat.shiftRight_eq_div_pow]
    have hpow : 2 ^ (k + 2) = 4 * 2 ^ k := by rw [Nat.pow_add]; omega
    rw [hpow, ← Nat.div_div_eq_div_mul, ← Nat.div_div_eq_div_mul]
    have : (4 * (r / 4) + 3) / 4 = r / 4 := by omega
    rw [this]

private theorem daysToYmd_year_bounds (days : Int)
    (hlo : -719528 ≤ days) (hhi : days ≤ 2932896) :
    0 ≤ (daysToYmdImpl days).1 ∧ (daysToYmdImpl days).1 ≤ 9999 := by
  unfold daysToYmdImpl
  dsimp only
  generalize hu_def : (days + DAYS_0000_03_01_TO_EPOCH + SHIFT_DAYS).toNat = u
  have hu_lo : 146096999940 ≤ u := by
    rw [← hu_def]; unfold SHIFT_DAYS SHIFT_ERAS DAYS_0000_03_01_TO_EPOCH; omega
  have hu_hi : u ≤ 146100652364 := by
    rw [← hu_def]; unfold SHIFT_DAYS SHIFT_ERAS DAYS_0000_03_01_TO_EPOCH; omega
  generalize hn1_def : 4 * u + 3 = n1
  generalize hc_def : n1 / 146097 = c
  generalize hr1_def : n1 - c * 146097 = r1
  rw [or_three_eq r1]
  generalize hn2_def : 4 * (r1 / 4) + 3 = n2
  generalize hy2_def : n2 / 1461 = y2
  have hdoy_div : (n2 - y2 * 1461) >>> 2 = (n2 - y2 * 1461) / 4 := by
    simp only [Nat.shiftRight_eq_div_pow]
  rw [hdoy_div]
  have hsy : SHIFT_YEARS = 400000000 := rfl
  simp only [Int.ofNat_eq_natCast, hsy]
  split <;> omega

/-- Theorem 3 (RFC 3339 Format-Parse Round-Trip): For EVERY Unix second
timestamp whose Gregorian year lies in `[0000, 9999]`, formatting it via
`formatIso8601UtcSecImpl` and parsing back via `parseRfc3339Impl` recovers the
EXACT timestamp `⟨utcSecs, 0, 0⟩`! -/
theorem rfc3339_utc_roundtrip (utcSecs : Int)
    (hlo : -62167219200 ≤ utcSecs) (hhi : utcSecs ≤ 253402300799) :
    parseRfc3339Impl (formatIso8601UtcSecImpl utcSecs) = some ⟨utcSecs, 0, 0⟩ := by
  unfold formatIso8601UtcSecImpl
  dsimp only
  let days := utcSecs / SECS_PER_DAY
  let rem := (utcSecs % SECS_PER_DAY).toNat
  have hrem0 : 0 ≤ utcSecs % SECS_PER_DAY := Int.emod_nonneg utcSecs (by decide)
  have hrem86400 : utcSecs % SECS_PER_DAY < 86400 := Int.emod_lt_of_pos utcSecs (by decide)
  have hrem_lt : rem < 86400 := by omega
  have hdays_lo : -719528 ≤ days := by change -719528 ≤ utcSecs / 86400; omega
  have hdays_hi : days ≤ 2932896 := by change utcSecs / 86400 ≤ 2932896; omega
  have hge : -SHIFT_DAYS - DAYS_0000_03_01_TO_EPOCH ≤ days := by
    unfold SHIFT_DAYS SHIFT_ERAS DAYS_0000_03_01_TO_EPOCH; omega
  have hinv := daysToYmd_valid_and_right_inv days hge
  have hy_b := daysToYmd_year_bounds days hdays_lo hdays_hi
  rcases hpair : daysToYmdImpl days with ⟨y, mo, d⟩
  rw [hpair] at hinv hy_b
  dsimp only at hinv hy_b
  rcases hinv with ⟨⟨hm1, hm2, hd1, hd2⟩, hback⟩
  let h := rem / 3600
  let rem2 := rem - h * 3600
  let mi := rem2 / 60
  let sec := rem2 - mi * 60
  have hy_lt : y.toNat < 10000 := by omega
  have hy_eq : Int.ofNat y.toNat = y := Int.toNat_of_nonneg hy_b.1
  have hmo_lt : mo < 100 := by omega
  have hd_lt : d < 100 := by
    have : daysInMonthSpec y mo ≤ 31 := by
      have hc : mo = 1 ∨ mo = 2 ∨ mo = 3 ∨ mo = 4 ∨ mo = 5 ∨ mo = 6 ∨
                mo = 7 ∨ mo = 8 ∨ mo = 9 ∨ mo = 10 ∨ mo = 11 ∨ mo = 12 := by omega
      rcases hc with rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl <;>
        (simp [daysInMonthSpec]; try split <;> omega)
    omega
  have hh_lt : h < 24 := by omega
  have hmi_lt : mi < 60 := by omega
  have hsec_lt : sec < 60 := by omega
  -- Evaluate parseRfc3339Impl on the 20-byte formatted buffer
  let buf := formatFixedDigits y.toNat 4 ++ [45] ++
    formatFixedDigits mo 2 ++ [45] ++
    formatFixedDigits d 2 ++ [84] ++
    formatFixedDigits h 2 ++ [58] ++
    formatFixedDigits mi 2 ++ [58] ++
    formatFixedDigits sec 2 ++ [90]
  have hlen : buf.length = 20 := by
    simp [buf, formatFixedDigits]
  have hb4 : byteAt buf 4 = some 45 := by simp [buf, byteAt, formatFixedDigits]
  have hb7 : byteAt buf 7 = some 45 := by simp [buf, byteAt, formatFixedDigits]
  have hb10 : byteAt buf 10 = some 84 := by simp [buf, byteAt, formatFixedDigits]
  have hb13 : byteAt buf 13 = some 58 := by simp [buf, byteAt, formatFixedDigits]
  have hb16 : byteAt buf 16 = some 58 := by simp [buf, byteAt, formatFixedDigits]
  have hb19 : byteAt buf 19 = some 90 := by simp [buf, byteAt, formatFixedDigits]
  have hpy : parseFixedDigits buf 0 4 = some y.toNat := by
    have heq : buf = formatFixedDigits y.toNat 4 ++
      ([45] ++ formatFixedDigits mo 2 ++ [45] ++ formatFixedDigits d 2 ++ [84] ++
       formatFixedDigits h 2 ++ [58] ++ formatFixedDigits mi 2 ++ [58] ++
       formatFixedDigits sec 2 ++ [90]) := by simp [buf, List.append_assoc]
    rw [heq]; exact parseFixedDigits_prefix4 _ y.toNat hy_lt
  have hpmo : parseFixedDigits buf 5 2 = some mo := by
    have heq : buf = (formatFixedDigits y.toNat 4 ++ [45]) ++ formatFixedDigits mo 2 ++
      ([45] ++ formatFixedDigits d 2 ++ [84] ++ formatFixedDigits h 2 ++ [58] ++
       formatFixedDigits mi 2 ++ [58] ++ formatFixedDigits sec 2 ++ [90]) := by
      simp [buf, List.append_assoc]
    have hpl : (formatFixedDigits y.toNat 4 ++ [45]).length = 5 := by simp [formatFixedDigits]
    rw [heq, ← hpl]; exact parseFixedDigits_append2 _ _ mo hmo_lt
  have hpd : parseFixedDigits buf 8 2 = some d := by
    have heq : buf = (formatFixedDigits y.toNat 4 ++ [45] ++ formatFixedDigits mo 2 ++ [45]) ++
      formatFixedDigits d 2 ++
      ([84] ++ formatFixedDigits h 2 ++ [58] ++ formatFixedDigits mi 2 ++ [58] ++
       formatFixedDigits sec 2 ++ [90]) := by simp [buf, List.append_assoc]
    have hpl : (formatFixedDigits y.toNat 4 ++ [45] ++ formatFixedDigits mo 2 ++ [45]).length = 8 := by
      simp [formatFixedDigits]
    rw [heq, ← hpl]; exact parseFixedDigits_append2 _ _ d hd_lt
  have hph : parseFixedDigits buf 11 2 = some h := by
    have heq : buf = (formatFixedDigits y.toNat 4 ++ [45] ++ formatFixedDigits mo 2 ++ [45] ++
      formatFixedDigits d 2 ++ [84]) ++ formatFixedDigits h 2 ++
      ([58] ++ formatFixedDigits mi 2 ++ [58] ++ formatFixedDigits sec 2 ++ [90]) := by
      simp [buf, List.append_assoc]
    have hpl : (formatFixedDigits y.toNat 4 ++ [45] ++ formatFixedDigits mo 2 ++ [45] ++
      formatFixedDigits d 2 ++ [84]).length = 11 := by simp [formatFixedDigits]
    rw [heq, ← hpl]; exact parseFixedDigits_append2 _ _ h (by omega)
  have hpmi : parseFixedDigits buf 14 2 = some mi := by
    have heq : buf = (formatFixedDigits y.toNat 4 ++ [45] ++ formatFixedDigits mo 2 ++ [45] ++
      formatFixedDigits d 2 ++ [84] ++ formatFixedDigits h 2 ++ [58]) ++ formatFixedDigits mi 2 ++
      ([58] ++ formatFixedDigits sec 2 ++ [90]) := by simp [buf, List.append_assoc]
    have hpl : (formatFixedDigits y.toNat 4 ++ [45] ++ formatFixedDigits mo 2 ++ [45] ++
      formatFixedDigits d 2 ++ [84] ++ formatFixedDigits h 2 ++ [58]).length = 14 := by
      simp [formatFixedDigits]
    rw [heq, ← hpl]; exact parseFixedDigits_append2 _ _ mi (by omega)
  have hpsec : parseFixedDigits buf 17 2 = some sec := by
    have heq : buf = (formatFixedDigits y.toNat 4 ++ [45] ++ formatFixedDigits mo 2 ++ [45] ++
      formatFixedDigits d 2 ++ [84] ++ formatFixedDigits h 2 ++ [58] ++
      formatFixedDigits mi 2 ++ [58]) ++ formatFixedDigits sec 2 ++ [90] := by
      simp [buf, List.append_assoc]
    have hpl : (formatFixedDigits y.toNat 4 ++ [45] ++ formatFixedDigits mo 2 ++ [45] ++
      formatFixedDigits d 2 ++ [84] ++ formatFixedDigits h 2 ++ [58] ++
      formatFixedDigits mi 2 ++ [58]).length = 17 := by simp [formatFixedDigits]
    rw [heq, ← hpl]; exact parseFixedDigits_append2 _ _ sec (by omega)
  dsimp only
  change parseRfc3339Impl buf = some ⟨utcSecs, 0, 0⟩
  generalize buf = b at hlen hb4 hb7 hb10 hb13 hb16 hb19 hpy hpmo hpd hph hpmi hpsec ⊢
  unfold parseRfc3339Impl
  simp only [hlen, hb4, hb7, hb10, hb13, hb16, hb19, hpy, hpmo, hpd, hph, hpmi, hpsec]
  rw [hy_eq, daysInMonth_eq_spec y mo hm1 hm2]
  have hmo_ok : (mo < 1 || mo > 12) = false := by
    simp only [Bool.or_eq_false_iff, decide_eq_false_iff_not]; omega
  have hd_ok : (d < 1 || d > daysInMonthSpec y mo) = false := by
    simp only [Bool.or_eq_false_iff, decide_eq_false_iff_not]; omega
  have ht_ok : (h > 23 || mi > 59 || sec > 60) = false := by
    simp only [Bool.or_eq_false_iff, decide_eq_false_iff_not]; omega
  have hs60 : (sec == 60) = false := beq_false_of_ne (by omega)
  simp only [hmo_ok, hd_ok, ht_ok, hs60, hback, Bool.false_eq_true, ite_false,
    show (20 : Nat) < 20 ↔ False by decide,
    show ((45 : UInt8) != 45 || (45 : UInt8) != 45 || (58 : UInt8) != 58 || (58 : UInt8) != 58) = false by decide,
    show ((84 : UInt8) != 84 && (84 : UInt8) != 116 && (84 : UInt8) != 32) = false by decide]
  have h90 : (match some (90 : UInt8) with
      | some 46 =>
        let (endPos, ns, _) := parseFracAux b 20 (20 - 20) 0 100000000
        if endPos == 20 then none else some (endPos, ns)
      | _ => some (19, 0)) = some (19, 0) := by rfl
  rw [h90]
  dsimp only
  rw [hb19]
  dsimp only
  simp only [show ((90 : UInt8) == 90 || (90 : UInt8) == 122) = true by decide, ite_true,
    show ((19 : Nat) + 1 != 20) = false by decide, Bool.false_eq_true, ite_false, Int.sub_zero]
  have htod : h * 3600 + mi * 60 + sec = rem := by omega
  rw [htod]
  have hrem_eq : Int.ofNat rem = utcSecs % 86400 := Int.toNat_of_nonneg hrem0
  rw [hrem_eq]
  congr 2
  have hdays_eq : days = utcSecs / 86400 := rfl
  rw [hdays_eq]
  unfold SECS_PER_DAY
  omega

end Tempo.Rfc3339
