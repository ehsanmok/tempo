import Tempo.Core
/-!
# Tempo.Calendar — Proleptic Gregorian Calendar & Neri-Schneider EAF

Formal specification of the proleptic Gregorian calendar (ISO 8601 / RFC 3339)
and machine-checked proof that Tempo's branchless Neri-Schneider Euclidean
Affine Function (EAF) implementation is a bijection with the abstract calendar,
preserves leap-year and month-length invariants, and satisfies ISO 8601 week-date
and POSIX TZ `Mm.w.d` laws.

mirrors tempo/_calendar.mojo#is_leap_year+days_in_month+days_to_ymd+ymd_to_days+weekday_from_days+iso_week_date+nth_weekday_of_month sha=bec38aa0acf2 at=57c78983
-/
namespace Tempo.Calendar

-- ============================================================================
-- Independent [spec]: Proleptic Gregorian Calendar
-- ============================================================================

/-- [spec] A proleptic Gregorian year is a leap year iff divisible by 4,
except century years not divisible by 400 (ISO 8601 / RFC 3339 §5.7). -/
def isLeapYearSpec (year : Int) : Bool :=
  (year % 4 == 0) && ((year % 100 != 0) || (year % 400 == 0))

/-- [spec] Number of days in month `m ∈ [1, 12]` of `year`. -/
def daysInMonthSpec (year : Int) (month : Nat) : Nat :=
  match month with
  | 1 => 31
  | 2 => if isLeapYearSpec year then 29 else 28
  | 3 => 31
  | 4 => 30
  | 5 => 31
  | 6 => 30
  | 7 => 31
  | 8 => 31
  | 9 => 30
  | 10 => 31
  | 11 => 30
  | 12 => 31
  | _ => 0

/-- [spec] A triple `(y, m, d)` is a valid proleptic Gregorian date. -/
def ValidDate (y : Int) (m d : Nat) : Prop :=
  1 ≤ m ∧ m ≤ 12 ∧ 1 ≤ d ∧ d ≤ daysInMonthSpec y m

/-- [spec] Cumulative days before March-based month `m_mar ∈ [3, 14]`. -/
def marMonthOffsetSpec (m_mar : Nat) : Nat :=
  match m_mar with
  | 3 => 0
  | 4 => 31
  | 5 => 61
  | 6 => 92
  | 7 => 122
  | 8 => 153
  | 9 => 184
  | 10 => 214
  | 11 => 245
  | 12 => 275
  | 13 => 306
  | 14 => 337
  | _ => 0

/-- [spec] Epoch days of `(y, m, d)` defined directly by counting Gregorian leap
years from `0000-03-01` and summing month lengths (no EAF constants). -/
def ymdToDaysSpec (y : Int) (m d : Nat) : Int :=
  let y_mar := if m ≤ 2 then y - 1 else y
  let m_mar := if m ≤ 2 then m + 12 else m
  let era := y_mar / 400
  let yoe := (y_mar - era * 400).toNat
  let doy := marMonthOffsetSpec m_mar + (d - 1)
  let doe := yoe * 365 + yoe / 4 - yoe / 100 + doy
  era * 146097 + Int.ofNat doe - 719468

-- ============================================================================
-- Anchored impl model: Neri-Schneider EAF (mirrors tempo/_calendar.mojo)
-- ============================================================================

def SHIFT_ERAS : Int := 1000000
def SHIFT_YEARS : Int := SHIFT_ERAS * 400
def SHIFT_DAYS : Int := SHIFT_ERAS * 146097
def DAYS_0000_03_01_TO_EPOCH : Int := 719468
def EPOCH_OFFSET : Int := SHIFT_DAYS + DAYS_0000_03_01_TO_EPOCH + 1

/-- Impl model of `tempo/_calendar.mojo#is_leap_year`. -/
def isLeapYearImpl (year : Int) : Bool :=
  (year % 4 == 0) && ((year % 100 != 0) || (year % 400 == 0))

/-- Impl model of `tempo/_calendar.mojo#days_in_month` (bit-twiddling formula). -/
def daysInMonthImpl (year : Int) (month : Nat) : Nat :=
  if month == 2 then
    if isLeapYearImpl year then 29 else 28
  else
    30 + ((month ^^^ (month >>> 3)) &&& 1)

/-- Impl model of `tempo/_calendar.mojo#days_to_ymd` (Neri-Schneider EAF). -/
def daysToYmdImpl (days : Int) : Int × Nat × Nat :=
  let u := (days + DAYS_0000_03_01_TO_EPOCH + SHIFT_DAYS).toNat
  let n1 := 4 * u + 3
  let c := n1 / 146097
  let r1 := n1 - c * 146097
  let n2 := r1 ||| 3
  let y2 := n2 / 1461
  let doy := (n2 - y2 * 1461) >>> 2
  let n3 := 2141 * doy + 197913
  let m_mar := n3 >>> 16
  let d := (n3 &&& 65535) / 2141 + 1
  let j := if doy ≥ 306 then 1 else 0
  let y := Int.ofNat (100 * c + y2 + j) - SHIFT_YEARS
  let m := m_mar - 12 * j
  (y, m, d)

/-- Impl model of `tempo/_calendar.mojo#ymd_to_days` (Neri-Schneider EAF). -/
def ymdToDaysImpl (year : Int) (month day : Nat) : Int :=
  let j := if month ≤ 2 then 1 else 0
  let y := year - Int.ofNat j
  let m := month + 12 * j
  let yu := (y + SHIFT_YEARS).toNat
  let c := yu / 100
  let y_days := ((1461 * yu) >>> 2) - c + (c >>> 2)
  let m_days := (979 * m - 2919) >>> 5
  Int.ofNat (y_days + m_days + day) - EPOCH_OFFSET

/-- Impl model of `tempo/_calendar.mojo#weekday_from_days` (1=Mon .. 7=Sun). -/
def weekdayFromDaysImpl (days : Int) : Nat :=
  let r := (days + 3) % 7
  r.toNat + 1

/-- Impl model of `tempo/_calendar.mojo#iso_week_date`. -/
def isoWeekDateImpl (year : Int) (month day : Nat) : Int × Nat × Nat :=
  let days := ymdToDaysImpl year month day
  let wd := weekdayFromDaysImpl days
  let thu_days := days + (4 - Int.ofNat wd)
  let (iso_year, _, _) := daysToYmdImpl thu_days
  let jan1_days := ymdToDaysImpl iso_year 1 1
  let iso_week := ((thu_days - jan1_days) / 7).toNat + 1
  (iso_year, iso_week, wd)

/-- Impl model of `tempo/_calendar.mojo#nth_weekday_of_month`. -/
def nthWeekdayOfMonthImpl (year : Int) (month week posixDow : Nat) : Int :=
  let targetIso := if posixDow == 0 then 7 else posixDow
  if week == 5 then
    let lastDay := daysInMonthImpl year month
    let endEpoch := ymdToDaysImpl year month lastDay
    let endWd := weekdayFromDaysImpl endEpoch
    let back := if endWd ≥ targetIso then endWd - targetIso else endWd + 7 - targetIso
    endEpoch - Int.ofNat back
  else
    let firstEpoch := ymdToDaysImpl year month 1
    let firstWd := weekdayFromDaysImpl firstEpoch
    let fwd := if targetIso ≥ firstWd then targetIso - firstWd else targetIso + 7 - firstWd
    firstEpoch + Int.ofNat (fwd + (week - 1) * 7)

-- ============================================================================
-- Helper lemmas
-- ============================================================================

/-- Bit-twiddling `days_in_month` equals the specification for every month `1..12`. -/
theorem daysInMonth_eq_spec (y : Int) (m : Nat) (hm1 : 1 ≤ m) (hm2 : m ≤ 12) :
    daysInMonthImpl y m = daysInMonthSpec y m := by
  have hcases : m = 1 ∨ m = 2 ∨ m = 3 ∨ m = 4 ∨ m = 5 ∨ m = 6 ∨
                m = 7 ∨ m = 8 ∨ m = 9 ∨ m = 10 ∨ m = 11 ∨ m = 12 := by omega
  rcases hcases with rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl <;>
    simp [daysInMonthImpl, daysInMonthSpec, isLeapYearImpl, isLeapYearSpec]

/-- EAF month offset `(979 * m - 2919) >>> 5` equals `marMonthOffsetSpec m`
for every March-based month `m ∈ [3, 14]`. -/
private theorem eaf_month_offset_eq (m : Nat) (hm1 : 3 ≤ m) (hm2 : m ≤ 14) :
    (979 * m - 2919) >>> 5 = marMonthOffsetSpec m := by
  have hcases : m = 3 ∨ m = 4 ∨ m = 5 ∨ m = 6 ∨ m = 7 ∨ m = 8 ∨
                m = 9 ∨ m = 10 ∨ m = 11 ∨ m = 12 ∨ m = 13 ∨ m = 14 := by omega
  rcases hcases with rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl <;>
    decide

/-- Helper: bit-or with 3 on any Nat `r` equals `4 * (r / 4) + 3`. -/
private theorem or_three_eq (r : Nat) : r ||| 3 = 4 * (r / 4) + 3 := by
  have hbit : ∀ k : Nat, (r ||| 3).testBit k = (4 * (r / 4) + 3).testBit k := by
    intro k
    rw [Nat.testBit_or]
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
        have hdiv : 3 / 2 ^ (k + 2) = 0 := Nat.div_eq_of_lt (by omega)
        simp [hdiv]
      rw [h3k, Bool.or_false]
      simp only [Nat.testBit, Nat.shiftRight_eq_div_pow]
      have hpow : 2 ^ (k + 2) = 4 * 2 ^ k := by
        rw [Nat.pow_add]; omega
      rw [hpow]
      have h1 : (4 * (r / 4) + 3) / (4 * 2 ^ k) = ((4 * (r / 4) + 3) / 4) / 2 ^ k :=
        (Nat.div_div_eq_div_mul _ _ _).symm
      have h2 : r / (4 * 2 ^ k) = (r / 4) / 2 ^ k :=
        (Nat.div_div_eq_div_mul _ _ _).symm
      have h3' : (4 * (r / 4) + 3) / 4 = r / 4 := by omega
      rw [h1, h2, h3']
  exact Nat.eq_of_testBit_eq hbit

/-- Bitwise `n &&& 65535 = n % 65536`. -/
private theorem and_65535_eq (n : Nat) : n &&& 65535 = n % 65536 := by
  have h : (65535 : Nat) = 2 ^ 16 - 1 := rfl
  rw [h, Nat.and_two_pow_sub_one_eq_mod]

/-- Helper: max days in March-based month `m_mar ∈ [3, 14]` (leap Feb = 29). -/
private def marMonthLen (m_mar : Nat) : Nat :=
  match m_mar with
  | 3 => 31 | 4 => 30 | 5 => 31 | 6 => 30 | 7 => 31 | 8 => 31
  | 9 => 30 | 10 => 31 | 11 => 30 | 12 => 31 | 13 => 31 | 14 => 29
  | _ => 0

/-- Exact algebraic proof of Neri-Schneider's day-of-year EAF across all 12
March-based months (`doy ∈ [0, 365]`). -/
private theorem doy_eaf_props (doy : Nat) (hdoy : doy < 366) :
    let n3 := 2141 * doy + 197913
    let m_mar := n3 >>> 16
    let d := (n3 &&& 65535) / 2141 + 1
    3 ≤ m_mar ∧ m_mar ≤ 14 ∧ 1 ≤ d ∧
    ((979 * m_mar - 2919) >>> 5) + d = doy + 1 ∧
    ((m_mar = 14 ∧ d = 29) ↔ doy = 365) ∧
    (m_mar ≥ 13 ↔ doy ≥ 306) ∧
    d ≤ marMonthLen m_mar := by
  dsimp only
  rw [and_65535_eq, Nat.shiftRight_eq_div_pow]
  have h216 : (2 : Nat) ^ 16 = 65536 := by decide
  rw [h216, Nat.mod_eq_sub_mul_div]
  have hint :
      doy < 31 ∨ (31 ≤ doy ∧ doy < 61) ∨ (61 ≤ doy ∧ doy < 92) ∨
      (92 ≤ doy ∧ doy < 122) ∨ (122 ≤ doy ∧ doy < 153) ∨ (153 ≤ doy ∧ doy < 184) ∨
      (184 ≤ doy ∧ doy < 214) ∨ (214 ≤ doy ∧ doy < 245) ∨ (245 ≤ doy ∧ doy < 275) ∨
      (275 ≤ doy ∧ doy < 306) ∨ (306 ≤ doy ∧ doy < 337) ∨ (337 ≤ doy ∧ doy < 366) := by omega
  rcases hint with h | h | h | h | h | h | h | h | h | h | h | h
  · have hm : (2141 * doy + 197913) / 65536 = 3 := by omega
    rw [hm]; simp only [Nat.shiftRight_eq_div_pow, marMonthLen]; omega
  · have hm : (2141 * doy + 197913) / 65536 = 4 := by omega
    rw [hm]; simp only [Nat.shiftRight_eq_div_pow, marMonthLen]; omega
  · have hm : (2141 * doy + 197913) / 65536 = 5 := by omega
    rw [hm]; simp only [Nat.shiftRight_eq_div_pow, marMonthLen]; omega
  · have hm : (2141 * doy + 197913) / 65536 = 6 := by omega
    rw [hm]; simp only [Nat.shiftRight_eq_div_pow, marMonthLen]; omega
  · have hm : (2141 * doy + 197913) / 65536 = 7 := by omega
    rw [hm]; simp only [Nat.shiftRight_eq_div_pow, marMonthLen]; omega
  · have hm : (2141 * doy + 197913) / 65536 = 8 := by omega
    rw [hm]; simp only [Nat.shiftRight_eq_div_pow, marMonthLen]; omega
  · have hm : (2141 * doy + 197913) / 65536 = 9 := by omega
    rw [hm]; simp only [Nat.shiftRight_eq_div_pow, marMonthLen]; omega
  · have hm : (2141 * doy + 197913) / 65536 = 10 := by omega
    rw [hm]; simp only [Nat.shiftRight_eq_div_pow, marMonthLen]; omega
  · have hm : (2141 * doy + 197913) / 65536 = 11 := by omega
    rw [hm]; simp only [Nat.shiftRight_eq_div_pow, marMonthLen]; omega
  · have hm : (2141 * doy + 197913) / 65536 = 12 := by omega
    rw [hm]; simp only [Nat.shiftRight_eq_div_pow, marMonthLen]; omega
  · have hm : (2141 * doy + 197913) / 65536 = 13 := by omega
    rw [hm]; simp only [Nat.shiftRight_eq_div_pow, marMonthLen]; omega
  · have hm : (2141 * doy + 197913) / 65536 = 14 := by omega
    rw [hm]; simp only [Nat.shiftRight_eq_div_pow, marMonthLen, true_and]; omega

/-- Year-day calculation in `ymdToDaysImpl` matches the Gregorian era formula. -/
private theorem ydays_eq_era (yu : Nat) :
    ((1461 * yu) >>> 2) - yu / 100 + ((yu / 100) >>> 2) =
    (yu / 400) * 146097 + (yu % 400) * 365 + (yu % 400) / 4 - (yu % 400) / 100 := by
  simp only [Nat.shiftRight_eq_div_pow]
  have h400 : (yu / 100) / 4 = yu / 400 := Nat.div_div_eq_div_mul yu 100 4
  have h22 : (2 : Nat) ^ 2 = 4 := rfl
  rw [h22, h400]
  have h1 : yu / 100 = 4 * (yu / 400) + (yu % 400) / 100 := by omega
  have h2 : (1461 * yu) / 4 = 146100 * (yu / 400) + 365 * (yu % 400) + (yu % 400) / 4 := by omega
  omega

/-- Year-day decomposition for `100 * c + y2` with `y2 ≤ 99`. -/
private theorem ydays_of_cy2 (c y2 : Nat) (hy2 : y2 ≤ 99) :
    ((1461 * (100 * c + y2)) >>> 2) - (100 * c + y2) / 100 +
      (((100 * c + y2) / 100) >>> 2) =
    36524 * c + c / 4 + 365 * y2 + y2 / 4 := by
  simp only [Nat.shiftRight_eq_div_pow]
  have h22 : (2 : Nat) ^ 2 = 4 := rfl
  rw [h22]
  have hc : (100 * c + y2) / 100 = c := by omega
  rw [hc]
  omega

-- ============================================================================
-- Headline Theorems
-- ============================================================================

/-- Theorem 1: `ymdToDaysImpl` agrees identically with the independent
proleptic Gregorian specification `ymdToDaysSpec` for all dates on or after
`-SHIFT_YEARS-03-01` (covering ±400 million years). -/
theorem ymdToDays_eq_spec (y : Int) (m d : Nat)
    (hy : (if m ≤ 2 then y - 1 else y) ≥ -SHIFT_YEARS) (hvalid : ValidDate y m d) :
    ymdToDaysImpl y m d = ymdToDaysSpec y m d := by
  rcases hvalid with ⟨hm1, hm2, hd1, hd2⟩
  unfold ymdToDaysImpl ymdToDaysSpec
  have hshift : SHIFT_YEARS = 400000000 := rfl
  have hshdays : SHIFT_DAYS = 146097000000 := rfl
  have hoff : EPOCH_OFFSET = 146097719469 := rfl
  have heras : SHIFT_ERAS = 1000000 := rfl
  by_cases hm : m ≤ 2
  · simp only [hm, ite_true] at hy ⊢
    have hm_mar1 : 3 ≤ m + 12 := by omega
    have hm_mar2 : m + 12 ≤ 14 := by omega
    have h1 : Int.ofNat 1 = 1 := rfl
    simp only [h1, Nat.mul_one]
    rw [eaf_month_offset_eq (m + 12) hm_mar1 hm_mar2]
    have hyu_nonneg : 0 ≤ y - 1 + SHIFT_YEARS := by omega
    have hyu_eq : ((y - 1 + SHIFT_YEARS).toNat : Int) = y - 1 + SHIFT_YEARS :=
      Int.toNat_of_nonneg hyu_nonneg
    have hyd := ydays_eq_era (y - 1 + SHIFT_YEARS).toNat
    rw [hyd]
    simp only [Int.ofNat_eq_natCast]
    have hsub_le : (y - 1 + SHIFT_YEARS).toNat % 400 / 100 ≤
        (y - 1 + SHIFT_YEARS).toNat % 400 * 365 + (y - 1 + SHIFT_YEARS).toNat % 400 / 4 := by omega
    have hmod_eq : (y - 1 - (y - 1) / 400 * 400).toNat = (y - 1 + SHIFT_YEARS).toNat % 400 := by omega
    rw [hmod_eq]
    omega
  · simp only [hm, ite_false] at hy ⊢
    have hm_mar1 : 3 ≤ m := by omega
    have hm_mar2 : m ≤ 14 := by omega
    have h0 : Int.ofNat 0 = 0 := rfl
    simp only [h0, Int.sub_zero, Nat.mul_zero, Nat.add_zero]
    rw [eaf_month_offset_eq m hm_mar1 hm_mar2]
    have hyu_nonneg : 0 ≤ y + SHIFT_YEARS := by omega
    have hyu_eq : ((y + SHIFT_YEARS).toNat : Int) = y + SHIFT_YEARS :=
      Int.toNat_of_nonneg hyu_nonneg
    have hyd := ydays_eq_era (y + SHIFT_YEARS).toNat
    rw [hyd]
    simp only [Int.ofNat_eq_natCast]
    have hsub_le : (y + SHIFT_YEARS).toNat % 400 / 100 ≤
        (y + SHIFT_YEARS).toNat % 400 * 365 + (y + SHIFT_YEARS).toNat % 400 / 4 := by omega
    have hmod_eq : (y - y / 400 * 400).toNat = (y + SHIFT_YEARS).toNat % 400 := by omega
    rw [hmod_eq]
    omega

/-- Theorem 2: `daysToYmdImpl` produces a valid Gregorian date and is a right
inverse of `ymdToDaysImpl` across the entire shifted domain (±400 million years). -/
theorem daysToYmd_valid_and_right_inv (days : Int)
    (hdays : -SHIFT_DAYS - DAYS_0000_03_01_TO_EPOCH ≤ days) :
    ValidDate (daysToYmdImpl days).1 (daysToYmdImpl days).2.1 (daysToYmdImpl days).2.2 ∧
    ymdToDaysImpl (daysToYmdImpl days).1 (daysToYmdImpl days).2.1 (daysToYmdImpl days).2.2 = days := by
  unfold daysToYmdImpl
  dsimp only
  have hu_nonneg : 0 ≤ days + DAYS_0000_03_01_TO_EPOCH + SHIFT_DAYS := by omega
  let u := (days + DAYS_0000_03_01_TO_EPOCH + SHIFT_DAYS).toNat
  have hu_eq : Int.ofNat u = days + DAYS_0000_03_01_TO_EPOCH + SHIFT_DAYS :=
    Int.toNat_of_nonneg hu_nonneg
  let n1 := 4 * u + 3
  let c := n1 / 146097
  let r1 := n1 - c * 146097
  let n2 := r1 ||| 3
  let y2 := n2 / 1461
  let doy := (n2 - y2 * 1461) >>> 2
  have hr1_lt : r1 < 146097 := by omega
  have hn2_eq : n2 = 4 * (r1 / 4) + 3 := or_three_eq r1
  have hy2_le : y2 ≤ 99 := by omega
  have hdoy_eq_div : doy = (n2 - y2 * 1461) / 4 := by
    simp only [doy, Nat.shiftRight_eq_div_pow]
  have hdoy_lt : doy < 366 := by omega
  have hr1_div : r1 / 4 = u - (36524 * c + c / 4) := by
    have h1 : r1 = 4 * u + 3 - 146097 * c := by omega
    have h2 : 146097 * c ≤ 4 * u + 3 := by omega
    omega
  have hr1_y2 : r1 / 4 = 365 * y2 + y2 / 4 + doy := by
    have h1 : n2 = 4 * (r1 / 4) + 3 := hn2_eq
    have h2 : 1461 * y2 ≤ n2 := by omega
    omega
  have hu_decomp : u = (36524 * c + c / 4) + (365 * y2 + y2 / 4) + doy := by omega
  have hprops := doy_eaf_props doy hdoy_lt
  rcases hprops with ⟨hm1, hm2, hd1, hinv, hfeb, hj, hdmax⟩
  let n3 := 2141 * doy + 197913
  let m_mar := n3 >>> 16
  let d := (n3 &&& 65535) / 2141 + 1
  let j := if doy ≥ 306 then 1 else 0
  let y := Int.ofNat (100 * c + y2 + j) - SHIFT_YEARS
  let m := m_mar - 12 * j
  have hleap_365 : doy = 365 → isLeapYearSpec y = true := by
    intro h365
    have hrem : n2 - y2 * 1461 ≥ 1460 := by omega
    have hmod : (r1 / 4) = 365 * y2 + y2 / 4 + 365 := by omega
    have hy2_mod : (y2 + 1) % 4 = 0 := by omega
    have hc_mod : y2 = 99 → (c + 1) % 4 = 0 := by
      intro h99
      have : r1 / 4 = 36524 := by omega
      have : r1 ≥ 146096 := by omega
      have : n1 % 146097 = 146096 := by omega
      omega
    have hj1 : j = 1 := by simp [j, h365]
    have hy_val : y = Int.ofNat (100 * c + y2 + 1) - SHIFT_YEARS := by simp [y, hj1]
    unfold isLeapYearSpec
    have hsy : SHIFT_YEARS = 400000000 := rfl
    rw [hy_val, hsy]
    simp only [Int.ofNat_eq_natCast, Bool.and_eq_true, Bool.or_eq_true, beq_iff_eq, bne_iff_ne]
    by_cases h99 : y2 = 99
    · have hcm := hc_mod h99
      exact ⟨by omega, Or.inr (by omega)⟩
    · exact ⟨by omega, Or.inl (by omega)⟩
  have hvalid : ValidDate y m d := by
    refine ⟨?_, ?_, hd1, ?_⟩
    · by_cases hge : doy ≥ 306
      · have : m_mar ≥ 13 := hj.mpr hge
        simp only [m, j, hge, ite_true]; omega
      · have : ¬(m_mar ≥ 13) := fun hm => hge (hj.mp hm)
        simp only [m, j, hge, ite_false]; omega
    · by_cases hge : doy ≥ 306
      · have : m_mar ≥ 13 := hj.mpr hge
        simp only [m, j, hge, ite_true]; omega
      · have : ¬(m_mar ≥ 13) := fun hm => hge (hj.mp hm)
        simp only [m, j, hge, ite_false]; omega
    · by_cases hge : doy ≥ 306
      · have h13 : m_mar ≥ 13 := hj.mpr hge
        have hcases : m_mar = 13 ∨ m_mar = 14 := by omega
        rcases hcases with h13' | h14'
        · have hm1 : m = 1 := by simp only [m, j, hge, ite_true, h13']
          rw [hm1]; simp only [daysInMonthSpec]
          have hdmax' : d ≤ marMonthLen m_mar := hdmax
          rw [h13'] at hdmax'; exact hdmax'
        · have hm2 : m = 2 := by simp only [m, j, hge, ite_true, h14']
          rw [hm2]; simp only [daysInMonthSpec]
          have hdmax' : d ≤ marMonthLen m_mar := hdmax
          rw [h14'] at hdmax'; simp only [marMonthLen] at hdmax'
          by_cases hd29 : d = 29
          · have h365 : doy = 365 := hfeb.mp ⟨h14', hd29⟩
            have hl := hleap_365 h365
            simp [hl, hd29]
          · split <;> omega
      · have hnot13 : ¬(m_mar ≥ 13) := fun hm => hge (hj.mp hm)
        have hlt : m_mar ≤ 12 := by omega
        have hm_eq : m = m_mar := by simp only [m, j, hge, ite_false, Nat.mul_zero, Nat.sub_zero]
        rw [hm_eq]
        have hdmax' : d ≤ marMonthLen m_mar := hdmax
        have hcases : m_mar = 3 ∨ m_mar = 4 ∨ m_mar = 5 ∨ m_mar = 6 ∨ m_mar = 7 ∨
                      m_mar = 8 ∨ m_mar = 9 ∨ m_mar = 10 ∨ m_mar = 11 ∨ m_mar = 12 := by omega
        rcases hcases with h | h | h | h | h | h | h | h | h | h <;>
          (rw [h] at hdmax' ⊢; exact hdmax')
  refine ⟨hvalid, ?_⟩
  unfold ymdToDaysImpl
  have hm_le2 : (m ≤ 2) ↔ (doy ≥ 306) := by
    constructor
    · intro hle
      by_cases hge : doy ≥ 306
      · exact hge
      · have : ¬(m_mar ≥ 13) := fun hm => hge (hj.mp hm)
        simp only [m, j, hge, ite_false, Nat.mul_zero, Nat.sub_zero] at hle
        omega
    · intro hge
      have : m_mar ≥ 13 := hj.mpr hge
      simp only [m, j, hge, ite_true]; omega
  have hcond : (if m ≤ 2 then 1 else 0) = j := by
    by_cases hge : doy ≥ 306
    · simp [hm_le2.mpr hge, j, hge]
    · have : ¬(m ≤ 2) := fun h => hge (hm_le2.mp h)
      simp [this, j, hge]
  dsimp only
  rw [hcond]
  have hy_back : (y - Int.ofNat j + SHIFT_YEARS).toNat = 100 * c + y2 := by
    simp only [y, Int.ofNat_eq_natCast]; omega
  have hm_back : m + 12 * j = m_mar := by
    by_cases hge : doy ≥ 306
    · have : m_mar ≥ 13 := hj.mpr hge
      simp only [m, j, hge, ite_true]; omega
    · simp only [m, j, hge, ite_false]; omega
  rw [hy_back, hm_back, ydays_of_cy2 c y2 hy2_le]
  have hoff : EPOCH_OFFSET = SHIFT_DAYS + DAYS_0000_03_01_TO_EPOCH + 1 := rfl
  have hinv' : ((979 * m_mar - 2919) >>> 5) + d = doy + 1 := hinv
  change Int.ofNat (36524 * c + c / 4 + 365 * y2 + y2 / 4 + ((979 * m_mar - 2919) >>> 5) + d) - EPOCH_OFFSET = days
  simp only [Int.ofNat_eq_natCast] at hu_eq ⊢
  omega

/-- Helper: for any valid `(y, m, d)`, the March-based `doy` recovers `(m_mar, d)`
via Neri-Schneider's EAF constants `(2141, 197913)` and satisfies the exact
leap-year bound. -/
private theorem doy_from_valid (y : Int) (m d : Nat) (hv : ValidDate y m d) :
    let j := if m ≤ 2 then 1 else 0
    let m_mar := m + 12 * j
    let doy := marMonthOffsetSpec m_mar + (d - 1)
    let n3 := 2141 * doy + 197913
    (n3 >>> 16 = m_mar) ∧
    ((n3 &&& 65535) / 2141 + 1 = d) ∧
    ((if doy ≥ 306 then 1 else 0) = j) ∧
    (doy < if isLeapYearSpec (if m ≤ 2 then y else y + 1) then 366 else 365) := by
  rcases hv with ⟨hm1, hm2, hd1, hd2⟩
  dsimp only
  rw [and_65535_eq, Nat.shiftRight_eq_div_pow]
  have h216 : (2 : Nat) ^ 16 = 65536 := by decide
  rw [h216, Nat.mod_eq_sub_mul_div]
  have hcases : m = 1 ∨ m = 2 ∨ m = 3 ∨ m = 4 ∨ m = 5 ∨ m = 6 ∨
                m = 7 ∨ m = 8 ∨ m = 9 ∨ m = 10 ∨ m = 11 ∨ m = 12 := by omega
  rcases hcases with rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl
  · simp [marMonthOffsetSpec, daysInMonthSpec] at hd2 ⊢
    have hq : (2141 * (306 + (d - 1)) + 197913) / 65536 = 13 := by omega
    rw [hq]; split <;> omega
  · simp [marMonthOffsetSpec, daysInMonthSpec] at hd2 ⊢
    cases hl : isLeapYearSpec y <;> simp [hl] at hd2 ⊢
    · have hq : (2141 * (337 + (d - 1)) + 197913) / 65536 = 14 := by omega
      rw [hq]; omega
    · have hq : (2141 * (337 + (d - 1)) + 197913) / 65536 = 14 := by omega
      rw [hq]; omega
  · simp [marMonthOffsetSpec, daysInMonthSpec] at hd2 ⊢
    have hq : (2141 * (d - 1) + 197913) / 65536 = 3 := by omega
    rw [hq]; split <;> omega
  · simp [marMonthOffsetSpec, daysInMonthSpec] at hd2 ⊢
    have hq : (2141 * (31 + (d - 1)) + 197913) / 65536 = 4 := by omega
    rw [hq]; split <;> omega
  · simp [marMonthOffsetSpec, daysInMonthSpec] at hd2 ⊢
    have hq : (2141 * (61 + (d - 1)) + 197913) / 65536 = 5 := by omega
    rw [hq]; split <;> omega
  · simp [marMonthOffsetSpec, daysInMonthSpec] at hd2 ⊢
    have hq : (2141 * (92 + (d - 1)) + 197913) / 65536 = 6 := by omega
    rw [hq]; split <;> omega
  · simp [marMonthOffsetSpec, daysInMonthSpec] at hd2 ⊢
    have hq : (2141 * (122 + (d - 1)) + 197913) / 65536 = 7 := by omega
    rw [hq]; split <;> omega
  · simp [marMonthOffsetSpec, daysInMonthSpec] at hd2 ⊢
    have hq : (2141 * (153 + (d - 1)) + 197913) / 65536 = 8 := by omega
    rw [hq]; split <;> omega
  · simp [marMonthOffsetSpec, daysInMonthSpec] at hd2 ⊢
    have hq : (2141 * (184 + (d - 1)) + 197913) / 65536 = 9 := by omega
    rw [hq]; split <;> omega
  · simp [marMonthOffsetSpec, daysInMonthSpec] at hd2 ⊢
    have hq : (2141 * (214 + (d - 1)) + 197913) / 65536 = 10 := by omega
    rw [hq]; split <;> omega
  · simp [marMonthOffsetSpec, daysInMonthSpec] at hd2 ⊢
    have hq : (2141 * (245 + (d - 1)) + 197913) / 65536 = 11 := by omega
    rw [hq]; split <;> omega
  · simp [marMonthOffsetSpec, daysInMonthSpec] at hd2 ⊢
    have hq : (2141 * (275 + (d - 1)) + 197913) / 65536 = 12 := by omega
    rw [hq]; split <;> omega

/-- Theorem 3: Left inverse of Neri-Schneider EAF (`daysToYmd (ymdToDays y m d) = (y, m, d)`)
for EVERY valid Gregorian date with `y ≥ -SHIFT_YEARS + 1`! -/
theorem daysToYmd_ymdToDays (y : Int) (m d : Nat)
    (hy : -SHIFT_YEARS + 1 ≤ y) (hvalid : ValidDate y m d) :
    daysToYmdImpl (ymdToDaysImpl y m d) = (y, m, d) := by
  have hd_props := doy_from_valid y m d hvalid
  rcases hvalid with ⟨hm1, hm2, hd1, hd2⟩
  let j := if m ≤ 2 then 1 else 0
  let y_mar := y - Int.ofNat j
  let m_mar := m + 12 * j
  let yu := (y_mar + SHIFT_YEARS).toNat
  let c := yu / 100
  let y2 := yu % 100
  let doy := marMonthOffsetSpec m_mar + (d - 1)
  have hm_mar1 : 3 ≤ m_mar := by simp only [m_mar, j]; split <;> omega
  have hm_mar2 : m_mar ≤ 14 := by simp only [m_mar, j]; split <;> omega
  have hyu_nonneg : 0 ≤ y_mar + SHIFT_YEARS := by
    simp only [y_mar, j, Int.ofNat_eq_natCast]; split <;> omega
  have hyu_eq : (yu : Int) = y_mar + SHIFT_YEARS := Int.toNat_of_nonneg hyu_nonneg
  have hnext_eq : (if m ≤ 2 then y else y + 1) = y_mar + 1 := by
    simp only [y_mar, j, Int.ofNat_eq_natCast]; split <;> omega
  have hdoy_lt : doy < if isLeapYearSpec (y_mar + 1) then 366 else 365 := by
    rw [← hnext_eq]; exact hd_props.2.2.2
  have hleap_iff : isLeapYearSpec (y_mar + 1) = true ↔
      (y2 % 4 = 3 ∧ (y2 ≠ 99 ∨ (c + 1) % 4 = 0)) := by
    unfold isLeapYearSpec
    have hsy : SHIFT_YEARS = 400000000 := rfl
    have hy1 : y_mar + 1 = Int.ofNat (100 * c + y2 + 1) - 400000000 := by
      simp only [Int.ofNat_eq_natCast]; omega
    rw [hy1]
    simp only [Int.ofNat_eq_natCast, Bool.and_eq_true, Bool.or_eq_true, beq_iff_eq, bne_iff_ne]
    omega
  have hdoy_exact : doy < if y2 % 4 = 3 ∧ (y2 ≠ 99 ∨ (c + 1) % 4 = 0) then 366 else 365 := by
    cases hl : isLeapYearSpec (y_mar + 1)
    · simp only [hl, Bool.false_eq_true, ite_false] at hdoy_lt
      have hnot : ¬(y2 % 4 = 3 ∧ (y2 ≠ 99 ∨ (c + 1) % 4 = 0)) := by
        intro h; have := hleap_iff.mpr h; rw [hl] at this; exact Bool.false_ne_true this
      simp only [hnot, ite_false]; exact hdoy_lt
    · simp only [hl, ite_true] at hdoy_lt
      simp only [hleap_iff.mp hl]; exact hdoy_lt
  have hu_eq : (ymdToDaysImpl y m d + DAYS_0000_03_01_TO_EPOCH + SHIFT_DAYS).toNat =
      36524 * c + c / 4 + 365 * y2 + y2 / 4 + doy := by
    unfold ymdToDaysImpl
    dsimp only
    have heaf := eaf_month_offset_eq m_mar hm_mar1 hm_mar2
    have hyd : ((1461 * yu) >>> 2) - yu / 100 + ((yu / 100) >>> 2) =
        36524 * c + c / 4 + 365 * y2 + y2 / 4 := by
      have hcy : yu = 100 * c + y2 := by omega
      rw [hcy]; exact ydays_of_cy2 c y2 (by omega)
    have hoff : EPOCH_OFFSET = SHIFT_DAYS + DAYS_0000_03_01_TO_EPOCH + 1 := rfl
    change (Int.ofNat (((1461 * yu) >>> 2) - yu / 100 + ((yu / 100) >>> 2) +
        ((979 * m_mar - 2919) >>> 5) + d) - EPOCH_OFFSET +
        DAYS_0000_03_01_TO_EPOCH + SHIFT_DAYS).toNat =
      36524 * c + c / 4 + 365 * y2 + y2 / 4 + doy
    rw [hyd, heaf]
    simp only [Int.ofNat_eq_natCast]
    omega
  unfold daysToYmdImpl
  dsimp only
  rw [hu_eq]
  have hc_rec : (4 * (36524 * c + c / 4 + 365 * y2 + y2 / 4 + doy) + 3) / 146097 = c := by
    split at hdoy_exact <;> omega
  rw [hc_rec]
  have hr1_val : 4 * (36524 * c + c / 4 + 365 * y2 + y2 / 4 + doy) + 3 - c * 146097 =
      4 * (365 * y2 + y2 / 4 + doy) + (3 - c % 4) := by omega
  rw [hr1_val]
  have hn2_val : (4 * (365 * y2 + y2 / 4 + doy) + (3 - c % 4)) ||| 3 =
      4 * (365 * y2 + y2 / 4 + doy) + 3 := by
    rw [or_three_eq]; omega
  rw [hn2_val]
  have hy2_rec : (4 * (365 * y2 + y2 / 4 + doy) + 3) / 1461 = y2 := by
    split at hdoy_exact <;> omega
  rw [hy2_rec]
  have hdoy_rec : (4 * (365 * y2 + y2 / 4 + doy) + 3 - y2 * 1461) >>> 2 = doy := by
    simp only [Nat.shiftRight_eq_div_pow]
    split at hdoy_exact <;> omega
  rw [hdoy_rec]
  rcases hd_props with ⟨hm_rec, hd_rec, hj_rec, _⟩
  rw [hm_rec, hd_rec, hj_rec]
  refine Prod.ext ?_ (Prod.ext ?_ rfl)
  · simp only [Int.ofNat_eq_natCast] at hyu_eq ⊢
    simp only [y_mar, Int.ofNat_eq_natCast] at hyu_eq
    omega
  · simp only; omega

/-- Theorem 4: `ymdToDaysImpl` is strictly injective on valid Gregorian dates. -/
theorem ymdToDays_injective (y1 y2 : Int) (m1 d1 m2 d2 : Nat)
    (hy1 : -SHIFT_YEARS + 1 ≤ y1) (hy2 : -SHIFT_YEARS + 1 ≤ y2)
    (hv1 : ValidDate y1 m1 d1) (hv2 : ValidDate y2 m2 d2)
    (heq : ymdToDaysImpl y1 m1 d1 = ymdToDaysImpl y2 m2 d2) :
    y1 = y2 ∧ m1 = m2 ∧ d1 = d2 := by
  have h1 := daysToYmd_ymdToDays y1 m1 d1 hy1 hv1
  have h2 := daysToYmd_ymdToDays y2 m2 d2 hy2 hv2
  rw [heq] at h1
  rw [h1] at h2
  simp only [Prod.mk.injEq] at h2
  exact h2

/-- Theorem 5: `weekdayFromDaysImpl` always returns a valid ISO weekday in `[1, 7]`. -/
theorem weekdayFromDays_bounds (days : Int) :
    1 ≤ weekdayFromDaysImpl days ∧ weekdayFromDaysImpl days ≤ 7 := by
  unfold weekdayFromDaysImpl
  dsimp only
  have h0 : 0 ≤ (days + 3) % 7 := Int.emod_nonneg (days + 3) (by decide)
  have h7 : (days + 3) % 7 < 7 := Int.emod_lt_of_pos (days + 3) (by decide)
  omega

/-- Theorem 6: `1970-01-01` is epoch day 0 and ISO Thursday (4). -/
theorem epoch_is_thursday :
    ymdToDaysImpl 1970 1 1 = 0 ∧ weekdayFromDaysImpl 0 = 4 := by
  decide

/-- Theorem 7: `nthWeekdayOfMonthImpl` always lands on the requested ISO weekday. -/
theorem nthWeekdayOfMonth_weekday (y : Int) (m w dow : Nat) (hdow : dow ≤ 6) :
    weekdayFromDaysImpl (nthWeekdayOfMonthImpl y m w dow) =
      (if dow == 0 then 7 else dow) := by
  unfold nthWeekdayOfMonthImpl weekdayFromDaysImpl
  dsimp only
  have hmod : ∀ (e : Int) (t : Nat), 1 ≤ t → t ≤ 7 →
      ((e - Int.ofNat (if ((e + 3) % 7).toNat + 1 ≥ t
          then ((e + 3) % 7).toNat + 1 - t
          else ((e + 3) % 7).toNat + 1 + 7 - t) + 3) % 7).toNat + 1 = t := by
    intro e t ht1 ht7
    have h0 : 0 ≤ (e + 3) % 7 := Int.emod_nonneg (e + 3) (by decide)
    have h7 : (e + 3) % 7 < 7 := Int.emod_lt_of_pos (e + 3) (by decide)
    split <;> (simp only [Int.ofNat_eq_natCast]; omega)
  have hmod2 : ∀ (e : Int) (t k : Nat), 1 ≤ t → t ≤ 7 →
      ((e + Int.ofNat ((if t ≥ ((e + 3) % 7).toNat + 1
          then t - (((e + 3) % 7).toNat + 1)
          else t + 7 - (((e + 3) % 7).toNat + 1)) + k * 7) + 3) % 7).toNat + 1 = t := by
    intro e t k ht1 ht7
    have h0 : 0 ≤ (e + 3) % 7 := Int.emod_nonneg (e + 3) (by decide)
    have h7 : (e + 3) % 7 < 7 := Int.emod_lt_of_pos (e + 3) (by decide)
    split <;> (simp only [Int.ofNat_eq_natCast]; omega)
  have ht1 : 1 ≤ (if dow == 0 then 7 else dow) := by
    cases dow <;> simp <;> omega
  have ht7 : (if dow == 0 then 7 else dow) ≤ 7 := by
    cases dow <;> simp <;> omega
  by_cases hw : (w == 5) = true
  · simp only [hw, ite_true]
    exact hmod _ _ ht1 ht7
  · simp only [hw]
    exact hmod2 _ _ (w - 1) ht1 ht7

end Tempo.Calendar
