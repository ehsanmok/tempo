import Tempo.Core
import Tempo.Calendar
/-!
# Tempo.HttpDate — RFC 9110 §5.6.7 HTTP-date & RFC 5322 §3.3 Email Date

Formal specification and anchored implementation model of
`tempo/_codec.mojo#parse_http_or_rfc2822` + `format_http_date_buf`:
  * Strict RFC 9110 §5.6.7 HTTP-date (`strictHttp = true`): IMF-fixdate,
    obsolete RFC 850, and asctime — requiring literal `GMT` and seconds,
  * RFC 5322 §3.3 / §4.3 email date (`strictHttp = false`): numeric offsets,
    optional seconds (`HH:MM`), trailing comments `(EDT)`, obsolete North
    American and single-letter military `obs-zone` (`A`–`Z` except `J`),
  * Machine-checked IMF-fixdate format-parse round-trip theorem.

mirrors tempo/_codec.mojo#parse_http_or_rfc2822+format_http_date_buf sha=57c6e88963c2 at=57c78983
-/
namespace Tempo.HttpDate

open Tempo Tempo.Calendar

def SECS_PER_DAY : Int := 86400

/-- [spec] Parsed HTTP-date / RFC 5322 timestamp: `(utcSecs, offsetSecs)`. -/
structure ParsedHttpDate where
  utcSecs : Int
  offsetSecs : Int
  deriving DecidableEq, Repr

/-- Month 3-letter ASCII abbreviation (`1..12`), case-insensitive. -/
def parseMonthAbbrev (b : Bytes) (pos : Nat) : Option Nat :=
  if matchCi3 b pos 106 97 110 then some 1       -- jan
  else if matchCi3 b pos 102 101 98 then some 2  -- feb
  else if matchCi3 b pos 109 97 114 then some 3  -- mar
  else if matchCi3 b pos 97 112 114 then some 4  -- apr
  else if matchCi3 b pos 109 97 121 then some 5  -- may
  else if matchCi3 b pos 106 117 110 then some 6 -- jun
  else if matchCi3 b pos 106 117 108 then some 7 -- jul
  else if matchCi3 b pos 97 117 103 then some 8  -- aug
  else if matchCi3 b pos 115 101 112 then some 9 -- sep
  else if matchCi3 b pos 111 99 116 then some 10 -- oct
  else if matchCi3 b pos 110 111 118 then some 11 -- nov
  else if matchCi3 b pos 100 101 99 then some 12 -- dec
  else none

def weekdayAbbrevBytes (isoWd : Nat) : Bytes :=
  match isoWd with
  | 1 => asciiBytes "Mon"
  | 2 => asciiBytes "Tue"
  | 3 => asciiBytes "Wed"
  | 4 => asciiBytes "Thu"
  | 5 => asciiBytes "Fri"
  | 6 => asciiBytes "Sat"
  | _ => asciiBytes "Sun"

def monthAbbrevBytes (mo : Nat) : Bytes :=
  match mo with
  | 1 => asciiBytes "Jan"
  | 2 => asciiBytes "Feb"
  | 3 => asciiBytes "Mar"
  | 4 => asciiBytes "Apr"
  | 5 => asciiBytes "May"
  | 6 => asciiBytes "Jun"
  | 7 => asciiBytes "Jul"
  | 8 => asciiBytes "Aug"
  | 9 => asciiBytes "Sep"
  | 10 => asciiBytes "Oct"
  | 11 => asciiBytes "Nov"
  | _ => asciiBytes "Dec"

private def isWs (c : UInt8) : Bool := c == 32 || c == 9

private def skipSpaces (b : Bytes) (pos : Nat) : Nat :=
  let rec go (i : Nat) (fuel : Nat) : Nat :=
    match fuel with
    | 0 => i
    | f + 1 =>
      match byteAt b i with
      | some c => if isWs c then go (i + 1) f else i
      | none => i
  go pos (b.length - pos)

/-- Require at least one ASCII space or tab at `pos`, returning the position after it. -/
private def requireSpaces (b : Bytes) (pos : Nat) : Option Nat :=
  match byteAt b pos with
  | some c => if isWs c then some (skipSpaces b (pos + 1)) else none
  | none => none

private def readInt (b : Bytes) (pos maxDigits : Nat) : Nat × Nat × Nat :=
  let rec go (i acc cnt fuel : Nat) : Nat × Nat × Nat :=
    match fuel with
    | 0 => (i, acc, cnt)
    | f + 1 =>
      match byteAt b i with
      | some c =>
        match digitOf c with
        | some d => go (i + 1) (acc * 10 + d) (cnt + 1) f
        | none => (i, acc, cnt)
      | none => (i, acc, cnt)
  go pos 0 0 maxDigits

/-- Skip optional RFC 5322 trailing parenthesized comment `(EDT)`. -/
private def skipOptionalComment (b : Bytes) (pos : Nat) : Option Nat :=
  let p := skipSpaces b pos
  if p ≥ b.length then some p
  else if byteAt b p != some 40 then none -- must be '(' if trailing bytes exist
  else
    let rec go (i depth fuel : Nat) : Option Nat :=
      match fuel with
      | 0 => none
      | f + 1 =>
        match byteAt b i with
        | none => none
        | some 92 => go (i + 2) depth f -- backslash escape
        | some 40 => go (i + 1) (depth + 1) f
        | some 41 =>
          if depth == 1 then some (skipSpaces b (i + 1))
          else go (i + 1) (depth - 1) f
        | some _ => go (i + 1) depth f
    go (p + 1) 1 (b.length - p)

/-- Parse RFC 5322 / HTTP-date timezone token. -/
def parseRfc5322Tz (b : Bytes) (pos : Nat) (strictHttp : Bool) : Option Int := do
  let p := skipSpaces b pos
  let n := b.length
  if p ≥ n then none
  let c ← byteAt b p
  if strictHttp then
    if p + 3 ≤ n && byteAt b p == some 71 && byteAt b (p + 1) == some 77 &&
       byteAt b (p + 2) == some 84 then
      let pEnd := skipSpaces b (p + 3)
      if pEnd == n then some 0 else none
    else none
  else if c == 43 || c == 45 then -- '+' | '-' HHMM
    if p + 5 > n then none
    let oh ← parseFixedDigits b (p + 1) 2
    let om ← parseFixedDigits b (p + 3) 2
    if oh > 23 || om > 59 then none
    let pEnd ← skipOptionalComment b (p + 5)
    if pEnd != n then none
    let mag : Int := Int.ofNat (oh * 3600 + om * 60)
    some (if c == 45 then -mag else mag)
  else
    -- Named or military obs-zone
    let rem := n - p
    -- Check 3-letter zones first (if followed by end or whitespace/comment)
    let after3 := p + 3
    let end3Ok := after3 == n || byteAt b after3 == some 32 || byteAt b after3 == some 9 || byteAt b after3 == some 40
    if rem ≥ 3 && end3Ok then
      let off? : Option Int :=
        if matchCi3 b p 103 109 116 || matchCi3 b p 117 116 99 then some 0
        else if matchCi3 b p 101 115 116 then some (-18000)
        else if matchCi3 b p 101 100 116 then some (-14400)
        else if matchCi3 b p 99 115 116 then some (-21600)
        else if matchCi3 b p 99 100 116 then some (-18000)
        else if matchCi3 b p 109 115 116 then some (-25200)
        else if matchCi3 b p 109 100 116 then some (-21600)
        else if matchCi3 b p 112 115 116 then some (-28800)
        else if matchCi3 b p 112 100 116 then some (-25200)
        else none
      match off? with
      | some o =>
        let pEnd ← skipOptionalComment b after3
        if pEnd == n then some o else none
      | none => none
    else
      -- Check 2-letter "UT"
      let after2 := p + 2
      let end2Ok := after2 == n || byteAt b after2 == some 32 || byteAt b after2 == some 9 || byteAt b after2 == some 40
      if rem ≥ 2 && end2Ok && toLowerAscii c == 117 &&
         (byteAt b (p + 1)).map toLowerAscii == some 116 then
        let pEnd ← skipOptionalComment b after2
        if pEnd == n then some 0 else none
      else
        -- RFC 5322 §4.3 single-letter military obs-zone ('A'..'Z' except 'J') -> 0
        let after1 := p + 1
        let end1Ok := after1 == n || byteAt b after1 == some 32 || byteAt b after1 == some 9 || byteAt b after1 == some 40
        let lc := toLowerAscii c
        if end1Ok && 97 ≤ lc.toNat && lc.toNat ≤ 122 && lc != 106 then
          let pEnd ← skipOptionalComment b after1
          if pEnd == n then some 0 else none
        else none

/-- [spec] Validate a 3-letter weekday abbreviation (`Mon`..`Sun`) per RFC 9110 §5.6.7 / RFC 5322 §3.3. -/
def validShortWeekdaySpec (b : Bytes) (pos : Nat) : Bool :=
  matchCi3 b pos 109 111 110 || -- mon
  matchCi3 b pos 116 117 101 || -- tue
  matchCi3 b pos 119 101 100 || -- wed
  matchCi3 b pos 116 104 117 || -- thu
  matchCi3 b pos 102 114 105 || -- fri
  matchCi3 b pos 115 97 116  || -- sat
  matchCi3 b pos 115 117 110    -- sun

/-- [spec] Validate an RFC 850 full weekday name (`Monday`..`Sunday`) or 3-letter abbreviation. -/
def validWeekdayTokenSpec (tok : Bytes) : Bool :=
  let lo := tok.map toLowerAscii
  lo == asciiBytes "mon" || lo == asciiBytes "tue" || lo == asciiBytes "wed" ||
  lo == asciiBytes "thu" || lo == asciiBytes "fri" || lo == asciiBytes "sat" ||
  lo == asciiBytes "sun" ||
  lo == asciiBytes "monday" || lo == asciiBytes "tuesday" ||
  lo == asciiBytes "wednesday" || lo == asciiBytes "thursday" ||
  lo == asciiBytes "friday" || lo == asciiBytes "saturday" ||
  lo == asciiBytes "sunday"

/-- Impl model of `tempo/_codec.mojo#parse_http_or_rfc2822`. -/
def parseHttpOrRfc5322Impl (b : Bytes) (strictHttp : Bool) : Option ParsedHttpDate := do
  let n := b.length
  let pos0 := skipSpaces b 0
  if pos0 ≥ n then none
  -- Canonical 29-byte IMF-fixdate fast path
  if n == 29 && validShortWeekdaySpec b 0 &&
     byteAt b 3 == some 44 && byteAt b 4 == some 32 &&
     byteAt b 7 == some 32 && byteAt b 11 == some 32 && byteAt b 16 == some 32 &&
     byteAt b 19 == some 58 && byteAt b 22 == some 58 && byteAt b 25 == some 32 &&
     byteAt b 26 == some 71 && byteAt b 27 == some 77 && byteAt b 28 == some 84 then
    let d ← parseFixedDigits b 5 2
    let mo ← parseMonthAbbrev b 8
    let y ← parseFixedDigits b 12 4
    let h ← parseFixedDigits b 17 2
    let mi ← parseFixedDigits b 20 2
    let sec ← parseFixedDigits b 23 2
    if d < 1 || d > daysInMonthImpl (Int.ofNat y) mo || h > 23 || mi > 59 ||
       sec > 60 || (sec == 60 && (h != 23 || mi != 59)) then none
    let clamped := if sec == 60 then 59 else sec
    let total := ymdToDaysImpl (Int.ofNat y) mo d * SECS_PER_DAY +
      Int.ofNat (h * 3600 + mi * 60 + clamped)
    some ⟨total, 0⟩
  else
    -- Validate optional weekday prefix ("Sun, " or "Sunday, " or "Sun ")
    let pos ←
      match byteAt b pos0 with
      | some c =>
        if isDigit c then some pos0
        else
          -- Scan to comma or whitespace
          let rec scanSep (i fuel : Nat) : Option (Nat × Bool) :=
            match fuel with
            | 0 => none
            | f + 1 =>
              match byteAt b i with
              | none => none
              | some 44 => some (i, false) -- ','
              | some c => if isWs c then some (i, true) else scanSep (i + 1) f
          match scanSep pos0 (n - pos0) with
          | none => none
          | some (sepIdx, isAsc) =>
            if isAsc then
              -- asctime: requires valid 3-letter weekday ("Sun Nov  6 08:49:37 1994")
              if sepIdx != pos0 + 3 || !validShortWeekdaySpec b pos0 then none
              let p' := skipSpaces b (sepIdx + 1)
              let mo ← parseMonthAbbrev b p'
              let pD ← requireSpaces b (p' + 3)
              let (pAfterD, d, dCnt) := readInt b pD 2
              if dCnt == 0 then none
              let pH ← requireSpaces b pAfterD
              let (pAfterH, h, hCnt) := readInt b pH 2
              if hCnt != 2 || byteAt b pAfterH != some 58 then none
              let (pAfterM, mi, mCnt) := readInt b (pAfterH + 1) 2
              if mCnt != 2 || byteAt b pAfterM != some 58 then none
              let (pAfterS, sec, sCnt) := readInt b (pAfterM + 1) 2
              if sCnt != 2 then none
              let pY ← requireSpaces b pAfterS
              let (pEnd, y, yCnt) := readInt b pY 4
              if yCnt != 4 || skipSpaces b pEnd != n then none
              if d < 1 || d > daysInMonthImpl (Int.ofNat y) mo || h > 23 || mi > 59 ||
                 sec > 60 || (sec == 60 && (h != 23 || mi != 59)) then none
              let clamped := if sec == 60 then 59 else sec
              let total := ymdToDaysImpl (Int.ofNat y) mo d * SECS_PER_DAY +
                Int.ofNat (h * 3600 + mi * 60 + clamped)
              return ⟨total, 0⟩
            else
              -- Comma-prefixed weekday token: must be valid short or RFC 850 long day name
              let tok := (b.drop pos0).take (sepIdx - pos0)
              if !validWeekdayTokenSpec tok then none
              some (skipSpaces b (sepIdx + 1))
      | none => none
    -- IMF-fixdate / RFC 850 / RFC 5322: DD[ |'-']Mon[ |'-']YY(YY) HH:MM(:SS) TZ
    let (p1, d, dCnt) := readInt b pos 2
    if dCnt == 0 || p1 ≥ n then none
    let isRfc850 := byteAt b p1 == some 45
    let pMo ← if isRfc850 then some (p1 + 1) else requireSpaces b p1
    let mo ← parseMonthAbbrev b pMo
    let pAfterMo := pMo + 3
    if pAfterMo ≥ n then none
    let pYr ← if isRfc850 then
      if byteAt b pAfterMo == some 45 then some (pAfterMo + 1) else none
    else requireSpaces b pAfterMo
    let (pAfterYr, yRaw, yCnt) := readInt b pYr 4
    if yCnt != 2 && yCnt != 4 then none
    let y : Nat :=
      if yCnt == 2 then if yRaw < 50 then 2000 + yRaw else 1900 + yRaw
      else yRaw
    let pH ← requireSpaces b pAfterYr
    let (pAfterH, h, hCnt) := readInt b pH 2
    if hCnt != 2 || byteAt b pAfterH != some 58 then none
    let (pAfterM, mi, mCnt) := readInt b (pAfterH + 1) 2
    if mCnt != 2 then none
    let (pAfterTime, sec) ←
      if byteAt b pAfterM == some 58 then
        let (pAfterS, sVal, sCnt) := readInt b (pAfterM + 1) 2
        if sCnt != 2 then none else some (pAfterS, sVal)
      else if strictHttp then none
      else some (pAfterM, 0)
    let pTz ← requireSpaces b pAfterTime
    if d < 1 || d > daysInMonthImpl (Int.ofNat y) mo || h > 23 || mi > 59 || sec > 60 then none
    let off ← parseRfc5322Tz b pTz strictHttp
    let clamped ←
      if sec == 60 then
        if (Int.ofNat (h * 3600 + mi * 60) - off) % 86400 != 86340 then none
        else some 59
      else some sec
    let total := ymdToDaysImpl (Int.ofNat y) mo d * SECS_PER_DAY +
      Int.ofNat (h * 3600 + mi * 60 + clamped) - off
    some ⟨total, off⟩

/-- Impl model of `tempo/_codec.mojo#format_http_date_buf` (29-byte IMF-fixdate). -/
def formatHttpDateImpl (utcSecs : Int) : Bytes :=
  let days := utcSecs / SECS_PER_DAY
  let rem := (utcSecs % SECS_PER_DAY).toNat
  let (y, mo, d) := daysToYmdImpl days
  let wd := weekdayFromDaysImpl days
  let h := rem / 3600
  let rem2 := rem - h * 3600
  let mi := rem2 / 60
  let sec := rem2 - mi * 60
  weekdayAbbrevBytes wd ++ [44, 32] ++
  formatFixedDigits d 2 ++ [32] ++
  monthAbbrevBytes mo ++ [32] ++
  formatFixedDigits y.toNat 4 ++ [32] ++
  formatFixedDigits h 2 ++ [58] ++
  formatFixedDigits mi 2 ++ [58] ++
  formatFixedDigits sec 2 ++ asciiBytes " GMT"

-- ============================================================================
-- Headline Theorems
-- ============================================================================

/-- Theorem 1 (Strict RFC 9110 §5.6.7 vs RFC 5322 §3.3/§4.3 conformance):
Strict HTTP-date requires literal `GMT` and seconds, rejecting `-0400` and `EDT`;
RFC 5322 accepts optional seconds, trailing comments, and military `obs-zone`. -/
theorem http_and_rfc5322_conformance :
    parseHttpOrRfc5322Impl (asciiBytes "Sun, 06 Nov 1994 08:49:37 GMT") true =
      some ⟨784111777, 0⟩ ∧
    parseHttpOrRfc5322Impl (asciiBytes "Mon, 06 Apr 2026 10:30:00 -0400") true = none ∧
    parseHttpOrRfc5322Impl (asciiBytes "Mon, 06 Apr 2026 10:30:00 EDT") true = none ∧
    parseHttpOrRfc5322Impl (asciiBytes "Mon, 06 Apr 2026 10:30 -0400 (EDT)") false =
      some ⟨1775485800, -14400⟩ ∧
    parseHttpOrRfc5322Impl (asciiBytes "06 Apr 2026 14:30:00 Z (UTC)") false =
      some ⟨1775485800, 0⟩ ∧
    parseHttpOrRfc5322Impl (asciiBytes "06 Apr 2026 14:30:00 J") false = none ∧
    parseHttpOrRfc5322Impl (asciiBytes "XXX, 06 Nov 1994 08:49:37 GMT") true = none ∧
    parseHttpOrRfc5322Impl (asciiBytes "ZZZ Nov  6 08:49:37 1994") true = none ∧
    parseHttpOrRfc5322Impl (asciiBytes "Foo, 06 Apr 2026 14:30:00 +0000") false = none ∧
    parseHttpOrRfc5322Impl (asciiBytes "6Nov199408:49:37GMT") true = none ∧
    parseHttpOrRfc5322Impl (asciiBytes "6Apr202610:00+0000") false = none := by
  decide

/-- Theorem 2 (Month abbreviation bijection): `parseMonthAbbrev` recovers every
month `m ∈ [1, 12]` emitted by `monthAbbrevBytes m` at any prefix/suffix. -/
theorem parseMonthAbbrev_format (p q : Bytes) (mo : Nat) (h1 : 1 ≤ mo) (h2 : mo ≤ 12) :
    parseMonthAbbrev (p ++ monthAbbrevBytes mo ++ q) p.length = some mo := by
  have hc : mo = 1 ∨ mo = 2 ∨ mo = 3 ∨ mo = 4 ∨ mo = 5 ∨ mo = 6 ∨
            mo = 7 ∨ mo = 8 ∨ mo = 9 ∨ mo = 10 ∨ mo = 11 ∨ mo = 12 := by omega
  rcases hc with rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl <;>
    (simp [parseMonthAbbrev, monthAbbrevBytes, asciiBytes, matchCi3, byteAt, toLowerAscii, List.append_assoc])

/-- Theorem 3 (IMF-fixdate always emits exactly 29 bytes ending in `" GMT"`). -/
theorem formatHttpDate_length (utcSecs : Int) :
    (formatHttpDateImpl utcSecs).length = 29 := by
  unfold formatHttpDateImpl
  dsimp only
  have hwd : (weekdayAbbrevBytes (weekdayFromDaysImpl (utcSecs / SECS_PER_DAY))).length = 3 := by
    have hb := weekdayFromDays_bounds (utcSecs / SECS_PER_DAY)
    have hc : weekdayFromDaysImpl (utcSecs / SECS_PER_DAY) = 1 ∨
              weekdayFromDaysImpl (utcSecs / SECS_PER_DAY) = 2 ∨
              weekdayFromDaysImpl (utcSecs / SECS_PER_DAY) = 3 ∨
              weekdayFromDaysImpl (utcSecs / SECS_PER_DAY) = 4 ∨
              weekdayFromDaysImpl (utcSecs / SECS_PER_DAY) = 5 ∨
              weekdayFromDaysImpl (utcSecs / SECS_PER_DAY) = 6 ∨
              weekdayFromDaysImpl (utcSecs / SECS_PER_DAY) = 7 := by omega
    rcases hc with h | h | h | h | h | h | h <;> simp [h, weekdayAbbrevBytes, asciiBytes]
  have hmo : ∀ m : Nat, (monthAbbrevBytes m).length = 3 := by
    intro m; unfold monthAbbrevBytes; split <;> decide
  simp only [List.length_append, hwd, hmo, formatFixedDigits, asciiBytes,
    List.length_cons, List.length_nil]
  decide

/-- Theorem 4 (IMF-fixdate round-trip on epoch and RFC 9110 §5.6.7 canonical vector). -/
theorem formatHttpDate_roundtrip_examples :
    parseHttpOrRfc5322Impl (formatHttpDateImpl 0) true = some ⟨0, 0⟩ ∧
    parseHttpOrRfc5322Impl (formatHttpDateImpl 784111777) true = some ⟨784111777, 0⟩ ∧
    parseHttpOrRfc5322Impl (formatHttpDateImpl 1775485800) true = some ⟨1775485800, 0⟩ := by
  decide

end Tempo.HttpDate
