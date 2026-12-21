import Oracle.Codec
import Tempo.Calendar
import Tempo.Duration
import Tempo.Disambiguation
import Tempo.Tzif
import Tempo.Rfc3339
import Tempo.Rfc9557
import Tempo.HttpDate
/-!
# Oracle target registry

Maps each difftest target name to `(implRunner, specRunner)` using the exact
Lean 4 models verified in `Tempo/*.lean`.
-/
namespace Oracle

open Tempo

structure Target where
  name : String
  runImpl : Bytes → String
  runSpec : Option (Bytes → String) := none

def run (t : Target) (b : Bytes) : String :=
  let implOut := t.runImpl b
  let specOut := match t.runSpec with
    | none => "-"
    | some f => f b
  implOut ++ "\t" ++ specOut

-- ── 1. Calendar (Neri-Schneider EAF + weekday + nth_weekday) ────────────────

private def clampInt (x lo hi : Int) : Int :=
  if x < lo then lo else if x > hi then hi else x

private def runCalendarImpl (b : Bytes) : String :=
  match readBeI32 b 0, byteAt b 4, byteAt b 5, byteAt b 6, byteAt b 7 with
  | some yRaw, some mB, some dB, some wB, some dowB =>
    let y := clampInt yRaw (-10000000) 10000000
    let m := mB.toNat
    let d := dB.toNat
    let w := wB.toNat
    let dow := dowB.toNat
    if m < 1 || m > 12 then "ERR"
    else
      let dim := Calendar.daysInMonthImpl y m
      if d < 1 || d > dim then "ERR"
      else
        let days := Calendar.ymdToDaysImpl y m d
        let (ry, rm, rd) := Calendar.daysToYmdImpl days
        let wd := Calendar.weekdayFromDaysImpl days
        let nth :=
          if w ≥ 1 && w ≤ 5 && dow ≤ 6 then
            Calendar.nthWeekdayOfMonthImpl y m w dow
          else 0
        s!"OK:{dim},{days},{ry},{rm},{rd},{wd},{nth}"
  | _, _, _, _, _ => "ERR"

private def runCalendarSpec (b : Bytes) : String :=
  match readBeI32 b 0, byteAt b 4, byteAt b 5, byteAt b 6, byteAt b 7 with
  | some yRaw, some mB, some dB, some wB, some dowB =>
    let y := clampInt yRaw (-10000000) 10000000
    let m := mB.toNat
    let d := dB.toNat
    let w := wB.toNat
    let dow := dowB.toNat
    if m < 1 || m > 12 then "ERR"
    else
      let dim := Calendar.daysInMonthSpec y m
      if d < 1 || d > dim then "ERR"
      else
        let days := Calendar.ymdToDaysSpec y m d
        let wd := Calendar.weekdayFromDaysImpl days
        let nth :=
          if w ≥ 1 && w ≤ 5 && dow ≤ 6 then
            Calendar.nthWeekdayOfMonthImpl y m w dow
          else 0
        s!"OK:{dim},{days},{y},{m},{d},{wd},{nth}"
  | _, _, _, _, _ => "ERR"

-- ── 2. Duration normalization & arithmetic ──────────────────────────────────

private def runDurationImpl (b : Bytes) : String :=
  match readBeI64 b 0, readBeI32 b 8, readBeI64 b 12, readBeI32 b 20 with
  | some asRaw, some anRaw, some bsRaw, some bnRaw =>
    let aS := clampInt asRaw (-1000000000000) 1000000000000
    let bS := clampInt bsRaw (-1000000000000) 1000000000000
    let a := Duration.normalizeImpl aS anRaw
    let bv := Duration.normalizeImpl bS bnRaw
    let sum := Duration.addImpl a bv
    let diff := Duration.subImpl a bv
    let neg := Duration.negImpl a
    let ab := Duration.absImpl a
    let lt := if Duration.ltImpl a bv then 1 else 0
    let sc := Duration.secsImpl a
    let sub := Duration.subsecNanosImpl a
    s!"OK:{a.secs},{a.nsecs},{sum.secs},{sum.nsecs},{diff.secs},{diff.nsecs},{neg.secs},{neg.nsecs},{ab.secs},{ab.nsecs},{lt},{sc},{sub}"
  | _, _, _, _ => "ERR"

private def runDurationSpec (b : Bytes) : String :=
  match readBeI64 b 0, readBeI32 b 8, readBeI64 b 12, readBeI32 b 20 with
  | some asRaw, some anRaw, some bsRaw, some bnRaw =>
    let aS := clampInt asRaw (-1000000000000) 1000000000000
    let bS := clampInt bsRaw (-1000000000000) 1000000000000
    let aN := aS * Duration.NANOS_PER_SEC + anRaw
    let bN := bS * Duration.NANOS_PER_SEC + bnRaw
    let a := Duration.fromNanosSpec aN
    let sum := Duration.fromNanosSpec (aN + bN)
    let diff := Duration.fromNanosSpec (aN - bN)
    let neg := Duration.fromNanosSpec (-aN)
    let ab := Duration.fromNanosSpec (if aN < 0 then -aN else aN)
    let lt := if aN < bN then 1 else 0
    let sc := Int.tdiv aN Duration.NANOS_PER_SEC
    let sub := Int.tmod aN Duration.NANOS_PER_SEC
    s!"OK:{a.secs},{a.nsecs},{sum.secs},{sum.nsecs},{diff.secs},{diff.nsecs},{neg.secs},{neg.nsecs},{ab.secs},{ab.nsecs},{lt},{sc},{sub}"
  | _, _, _, _ => "ERR"

-- ── 3. RFC 3339 parse ───────────────────────────────────────────────────────

private def runRfc3339Parse (b : Bytes) : String :=
  match Rfc3339.parseRfc3339Impl b with
  | none => "ERR"
  | some r => s!"OK:{r.utcSecs},{r.nsecs},{r.offsetSecs}"

-- ── 4. RFC 3339 UTC second formatter ────────────────────────────────────────

private def runRfc3339Format (b : Bytes) : String :=
  match readBeI64 b 0 with
  | none => "ERR"
  | some sRaw =>
    let s := clampInt sRaw (-62167219200) 253402300799
    "OK:" ++ bytesToAsciiString (Rfc3339.formatIso8601UtcSecImpl s)

-- ── 5. RFC 9557 IXDTF parse (fixed/UTC zones + offset reconciliation) ───────

private def parseSignedOffsetZone (z : Bytes) : Option Int :=
  if z.length != 6 then none
  else
    match byteAt z 0, byteAt z 3 with
    | some sign, some 58 =>
      if sign != 43 && sign != 45 then none
      else
        match parseFixedDigits z 1 2, parseFixedDigits z 4 2 with
        | some oh, some om =>
          if oh > 23 || om > 59 then none
          else
            let mag : Int := Int.ofNat (oh * 3600 + om * 60)
            some (if sign == 45 then -mag else mag)
        | _, _ => none
    | _, _ => none

private def resolveBuiltInZone (z : Bytes) : Option Int :=
  if z == asciiBytes "UTC" || z == asciiBytes "Etc/UTC" || z == asciiBytes "GMT" then
    some 0
  else
    parseSignedOffsetZone z

private def runRfc9557Parse (b : Bytes) : String :=
  match Rfc9557.parseRfc9557Impl b with
  | none => "ERR"
  | some ix =>
    match ix.zoneName with
    | none =>
      s!"OK:{ix.utcSecs},{ix.nsecs},{ix.offsetSecs}"
    | some zName =>
      match resolveBuiltInZone zName with
      | none => "ERR"
      | some zOff =>
        if Rfc9557.reconcileOffsetSpec ix zOff then
          s!"OK:{ix.utcSecs},{ix.nsecs},{zOff}"
        else "ERR"

-- ── 6 & 7. RFC 9110 HTTP-date & RFC 5322 email-date parse ───────────────────

private def runHttpDateParse (b : Bytes) : String :=
  match HttpDate.parseHttpOrRfc5322Impl b true with
  | none => "ERR"
  | some r => s!"OK:{r.utcSecs},{r.offsetSecs}"

private def runRfc5322Parse (b : Bytes) : String :=
  match HttpDate.parseHttpOrRfc5322Impl b false with
  | none => "ERR"
  | some r => s!"OK:{r.utcSecs},{r.offsetSecs}"

-- ── 8. RFC 8536 TZif parse + resolve ────────────────────────────────────────

private def runTzifParseResolve (b : Bytes) : String :=
  if b.length < 8 then "ERR"
  else
    match readBeI64 b 0 with
    | none => "ERR"
    | some qUtc =>
      let payload := b.drop 8
      match Tzif.parseTzifImpl payload with
      | none => "ERR"
      | some tbl =>
        match Tzif.resolveTableImpl tbl qUtc with
        | none => "ERR"
        | some tt =>
          s!"OK:{tbl.transitions.length},{tbl.types.length},{tt.utoff}"

-- ── 9. DST civil-to-instant disambiguation ──────────────────────────────────

private def runDisambiguation (b : Bytes) : String :=
  match readBeI64 b 0, readBeI64 b 8, readBeI32 b 16, readBeI32 b 20, byteAt b 24 with
  | some localRaw, some transRaw, some obRaw, some oaRaw, some stratB =>
    let localSecs := clampInt localRaw (-2000000000) 2000000000
    let transUtc := clampInt transRaw (-2000000000) 2000000000
    let offBefore := clampInt obRaw (-50400) 50400
    let offAfter := clampInt oaRaw (-50400) 50400
    let strat : Disambiguation.Strategy :=
      match stratB.toNat % 4 with
      | 0 => .compatible
      | 1 => .earlier
      | 2 => .later
      | _ => .reject
    let offAt (u : Int) : Int := if u < transUtc then offBefore else offAfter
    match Disambiguation.resolveCivilImpl offAt localSecs strat with
    | .ok u o => s!"OK:{u},{o}"
    | .errAmbiguous => "ERR"
    | .errNonexistent => "ERR"
  | _, _, _, _, _ => "ERR"

def targets : List Target := [
  { name := "calendar_ymd", runImpl := runCalendarImpl, runSpec := some runCalendarSpec },
  { name := "duration_arith", runImpl := runDurationImpl, runSpec := some runDurationSpec },
  { name := "rfc3339_parse", runImpl := runRfc3339Parse },
  { name := "rfc3339_format", runImpl := runRfc3339Format },
  { name := "rfc9557_parse", runImpl := runRfc9557Parse },
  { name := "http_date_parse", runImpl := runHttpDateParse },
  { name := "rfc5322_parse", runImpl := runRfc5322Parse },
  { name := "tzif_parse_resolve", runImpl := runTzifParseResolve },
  { name := "disambiguation", runImpl := runDisambiguation }
]

def find? (name : String) : Option Target :=
  targets.find? fun t => t.name == name

end Oracle
