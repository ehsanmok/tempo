import Tempo.Core
import Tempo.Rfc3339
/-!
# Tempo.Rfc9557 — RFC 9557 IXDTF Suffix Bracket & Offset Projection

Formal specification and anchored implementation model of
`tempo/timezone.mojo#ZonedDateTime.parse_rfc9557` covering:
  * RFC 9557 §3.1 bracketed timezone annotations (`[America/New_York]`,
    `[!America/New_York]`, `[+05:30]`),
  * RFC 9557 §4.3 `Z`/`z` and `-00:00` instant-to-zone projection vs explicit
    numeric offset consistency validation,
  * RFC 9557 §3.1 trailing suffix tags (`[u-ca=iso8601]`, `[u-ca=gregory]`,
    ignoring unknown non-critical `[k=v]`, rejecting unknown critical `[!k=v]`,
    rejecting duplicate/misplaced timezone brackets).

mirrors tempo/timezone.mojo#ZonedDateTime.parse_rfc9557 sha=be7eae127e75 at=69d84cc4
-/
namespace Tempo.Rfc9557

open Tempo Tempo.Rfc3339

/-- [spec] Parsed IXDTF envelope before IANA zone lookup. -/
structure ParsedIxdtf where
  utcSecs : Int
  nsecs : Nat
  offsetSecs : Int
  isUtcProjection : Bool   -- true when offset token was 'Z'/'z' or '-00:00' (§4.3)
  zoneName : Option Bytes  -- none if no [tz] bracket was present
  deriving DecidableEq, Repr

/-- [spec] ASCII lowercase or `_` check for RFC 9557 §3.1 `key-initial`. -/
def isValidKeyInitial (c : UInt8) : Bool :=
  (97 ≤ c.toNat && c.toNat ≤ 122) || c == 95

/-- [spec] ASCII lowercase / digit / `_` / `-` check for RFC 9557 §3.1 `key-char`. -/
def isValidKeyChar (c : UInt8) : Bool :=
  (97 ≤ c.toNat && c.toNat ≤ 122) || (48 ≤ c.toNat && c.toNat ≤ 57) ||
  c == 95 || c == 45

/-- [spec] ASCII alphanumeric check for RFC 9557 §3.1 `suffix-value`. -/
def isAsciiAlnum (c : UInt8) : Bool :=
  (97 ≤ c.toNat && c.toNat ≤ 122) || (65 ≤ c.toNat && c.toNat ≤ 90) ||
  (48 ≤ c.toNat && c.toNat ≤ 57)

/-- [spec] RFC 9557 §3.1 `suffix-key = key-initial *(lcalpha / DIGIT / "_" / "-")`. -/
def isValidSuffixKey (key : Bytes) : Bool :=
  match key with
  | [] => false
  | k0 :: rest => isValidKeyInitial k0 && rest.all isValidKeyChar

/-- [spec] RFC 9557 §3.1 `suffix-values = 1*alphanum *("-" 1*alphanum)`. -/
def isValidSuffixValue (val : Bytes) : Bool :=
  let rec go (prevDash : Bool) : Bytes → Bool
    | [] => !prevDash
    | c :: rest =>
      if isAsciiAlnum c then go false rest
      else if c == 45 && !prevDash then go true rest
      else false
  go true val

/-- [spec] Check whether a suffix tag key/val pair is accepted under RFC 9557 §3.1. -/
def validateSuffixTagSpec (critical : Bool) (key val : Bytes) : Bool :=
  if !isValidSuffixKey key || !isValidSuffixValue val then false
  else if !critical then true
  else
    -- Only calendar `u-ca` with `iso8601` or `gregory` is recognized as critical.
    key == asciiBytes "u-ca" &&
    (val == asciiBytes "iso8601" || val == asciiBytes "gregory")

/-- [spec] True iff the offset portion of an RFC 3339 prefix is `'Z'`, `'z'`,
or `"-00:00"` (RFC 9557 §4.3: unknown local offset -> project instant into zone). -/
def isUtcProjectionPrefix (prefixBytes : Bytes) : Bool :=
  let n := prefixBytes.length
  if n == 0 then false
  else
    let last := prefixBytes[n - 1]!
    if last == 90 || last == 122 then true
    else if n ≥ 6 then
      prefixBytes.drop (n - 6) == asciiBytes "-00:00"
    else false

-- ============================================================================
-- Anchored impl model (mirrors tempo/timezone.mojo#ZonedDateTime.parse_rfc9557)
-- ============================================================================

private def findByte (b : Bytes) (target : UInt8) (start : Nat) : Option Nat :=
  let rec go (i : Nat) (xs : Bytes) : Option Nat :=
    match xs with
    | [] => none
    | c :: rest => if c == target then some i else go (i + 1) rest
  go start (b.drop start)

private def splitOnEq (xs : Bytes) : Option (Bytes × Bytes) :=
  match findByte xs 61 0 with -- '='
  | none => none
  | some eq => some (xs.take eq, xs.drop (eq + 1))

private def parseBracketsAux (b : Bytes) (pos : Nat) (fuel : Nat) (first : Bool)
    (zoneAcc : Option Bytes) : Option (Option Bytes) :=
  if pos ≥ b.length then some zoneAcc
  else match fuel with
  | 0 => none
  | fuel' + 1 =>
    if byteAt b pos != some 91 then none -- must start with '['
    else match findByte b 93 (pos + 1) with -- ']'
    | none => none
    | some closeIdx =>
      let content := (b.drop (pos + 1)).take (closeIdx - (pos + 1))
      if content.isEmpty then none
      else
        let (critical, body) :=
          if content[0]! == 33 then (true, content.drop 1) else (false, content)
        if body.isEmpty then none
        else match splitOnEq body with
        | some (k, v) =>
          if validateSuffixTagSpec critical k v then
            parseBracketsAux b (closeIdx + 1) fuel' false zoneAcc
          else none
        | none =>
          -- Timezone annotation must appear FIRST (no duplicate or misplaced zone bracket)
          if !first then none
          else parseBracketsAux b (closeIdx + 1) fuel' false (some body)

/-- Impl model of `ZonedDateTime.parse_rfc9557` envelope parsing. -/
def parseRfc9557Impl (b : Bytes) : Option ParsedIxdtf := do
  match findByte b 91 0 with -- '['
  | none =>
    let r ← parseRfc3339Impl b
    some ⟨r.utcSecs, r.nsecs, r.offsetSecs, isUtcProjectionPrefix b, none⟩
  | some openIdx =>
    let pfx := b.take openIdx
    let r ← parseRfc3339Impl pfx
    let zoneOpt ← parseBracketsAux b openIdx (b.length + 1) true none
    some ⟨r.utcSecs, r.nsecs, r.offsetSecs, isUtcProjectionPrefix pfx, zoneOpt⟩

/-- [spec] Offset reconciliation rule after resolving the IANA zone at `utcSecs`:
if `isUtcProjection` is true (`Z` or `-00:00`), any zone offset is accepted
(projecting the instant); otherwise the resolved offset must equal `offsetSecs`. -/
def reconcileOffsetSpec (ix : ParsedIxdtf) (resolvedOffset : Int) : Bool :=
  ix.isUtcProjection || ix.offsetSecs == resolvedOffset

-- ============================================================================
-- Headline Theorems
-- ============================================================================

/-- Theorem 1 (RFC 9557 §3.1 critical-tag safety): Any unknown critical suffix
tag (`[!key=val]` with `key ≠ "u-ca"` or unsupported calendar) is rejected. -/
theorem critical_unknown_tag_rejected (k v : Bytes)
    (h : k ≠ asciiBytes "u-ca") :
    validateSuffixTagSpec true k v = false := by
  unfold validateSuffixTagSpec
  have hne : (k == asciiBytes "u-ca") = false := beq_false_of_ne h
  split
  · rfl
  · simp [hne]

/-- Theorem 2 (RFC 9557 §3.1 non-critical extensibility): Any syntactically
valid non-critical suffix tag `[k=v]` is accepted and ignored cleanly. -/
theorem noncritical_valid_tag_accepted (k v : Bytes)
    (hk : isValidSuffixKey k = true) (hv : isValidSuffixValue v = true) :
    validateSuffixTagSpec false k v = true := by
  unfold validateSuffixTagSpec
  simp [hk, hv]

/-- Theorem 3 (RFC 9557 §4.3 `Z`/`-00:00` projection & explicit offset conflict):
Verifies canonical IXDTF cases including critical timezone flags, `Z`/`-00:00`
projection, critical recognized/unrecognized tags, and duplicate zone rejection. -/
theorem rfc9557_conformance_examples :
    (parseRfc9557Impl (asciiBytes "2026-07-15T12:00:00Z[America/New_York]")).map
      (fun x => (x.isUtcProjection, x.zoneName)) =
      some (true, some (asciiBytes "America/New_York")) ∧
    (parseRfc9557Impl (asciiBytes "2026-07-15T12:00:00-00:00[!America/New_York][u-ca=iso8601][foo=bar]")).map
      (fun x => (x.isUtcProjection, x.zoneName)) =
      some (true, some (asciiBytes "America/New_York")) ∧
    (parseRfc9557Impl (asciiBytes "2026-07-15T08:00:00-04:00[!America/New_York][!u-ca=iso8601]")).map
      (fun x => (x.isUtcProjection, x.offsetSecs)) =
      some (false, -14400) ∧
    parseRfc9557Impl (asciiBytes "2026-07-15T08:00:00-04:00[America/New_York][!u-ca=hebrew]") = none ∧
    parseRfc9557Impl (asciiBytes "2026-07-15T08:00:00-04:00[America/New_York][!x-custom=1]") = none ∧
    parseRfc9557Impl (asciiBytes "2026-07-15T08:00:00-04:00[UTC][America/New_York]") = none := by
  decide

/-- Theorem 4 (Offset reconciliation): Under explicit numeric offset
(`isUtcProjection = false`), `reconcileOffsetSpec` holds iff the parsed offset
equals the zone's resolved offset; under `Z`/`-00:00`, it always holds. -/
theorem reconcile_offset_iff (ix : ParsedIxdtf) (off : Int) :
    reconcileOffsetSpec ix off = true ↔
      ix.isUtcProjection = true ∨ ix.offsetSecs = off := by
  unfold reconcileOffsetSpec
  simp [Bool.or_eq_true, beq_iff_eq]

end Tempo.Rfc9557
