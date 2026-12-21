/-!
# Tempo.Core

Shared byte-slice, ASCII, and integer utilities used across all Tempo formal
specifications and anchored implementation models.
-/
namespace Tempo

abbrev Bytes := List UInt8

/-- Convert an ASCII `String` to `Bytes` using pure Lean (kernel-reducible, no `@[extern]`). -/
def asciiBytes (s : String) : Bytes :=
  s.toList.map (fun c => UInt8.ofNat c.toNat)

/-- Read a byte at index `i`, returning `none` if out of bounds. -/
def byteAt (b : Bytes) (i : Nat) : Option UInt8 := b[i]?

/-- Parse a single ASCII decimal digit `'0'..'9'`. -/
def digitOf (c : UInt8) : Option Nat :=
  if 48 ≤ c.toNat ∧ c.toNat ≤ 57 then some (c.toNat - 48) else none

/-- True iff `c` is an ASCII decimal digit. -/
def isDigit (c : UInt8) : Bool :=
  48 ≤ c.toNat && c.toNat ≤ 57

/-- Parse an exact `k`-digit unsigned decimal integer starting at `pos`. -/
def parseFixedDigits (b : Bytes) (pos : Nat) : Nat → Option Nat
  | 0 => some 0
  | k + 1 => do
    let d ← digitOf (← byteAt b pos)
    let rest ← parseFixedDigits b (pos + 1) k
    pure (d * (10 ^ k) + rest)

/-- Format a natural number as `k` zero-padded ASCII digits. -/
def formatFixedDigits (val : Nat) : Nat → Bytes
  | 0 => []
  | k + 1 =>
    let d := (val / (10 ^ k)) % 10
    UInt8.ofNat (48 + d) :: formatFixedDigits val k

/-- Convert ASCII letter to lowercase. -/
def toLowerAscii (c : UInt8) : UInt8 :=
  if 65 ≤ c.toNat && c.toNat ≤ 90 then UInt8.ofNat (c.toNat + 32) else c

/-- Case-insensitive match of a 3-byte ASCII token at `pos`. -/
def matchCi3 (b : Bytes) (pos : Nat) (a0 a1 a2 : UInt8) : Bool :=
  match byteAt b pos, byteAt b (pos + 1), byteAt b (pos + 2) with
  | some c0, some c1, some c2 =>
    toLowerAscii c0 == a0 && toLowerAscii c1 == a1 && toLowerAscii c2 == a2
  | _, _, _ => false

/-- Read big-endian unsigned 32-bit integer at `pos`. -/
def readBeU32 (b : Bytes) (pos : Nat) : Option Nat := do
  let b0 ← byteAt b pos
  let b1 ← byteAt b (pos + 1)
  let b2 ← byteAt b (pos + 2)
  let b3 ← byteAt b (pos + 3)
  pure (b0.toNat * 16777216 + b1.toNat * 65536 + b2.toNat * 256 + b3.toNat)

/-- Read big-endian signed 32-bit integer at `pos`. -/
def readBeI32 (b : Bytes) (pos : Nat) : Option Int := do
  let u ← readBeU32 b pos
  if u ≥ 2147483648 then pure (Int.ofNat u - 4294967296) else pure (Int.ofNat u)

/-- Read big-endian signed 64-bit integer at `pos`. -/
def readBeI64 (b : Bytes) (pos : Nat) : Option Int := do
  let hi ← readBeU32 b pos
  let lo ← readBeU32 b (pos + 4)
  let u := hi * 4294967296 + lo
  if u ≥ 9223372036854775808 then pure (Int.ofNat u - 18446744073709551616)
  else pure (Int.ofNat u)

theorem uint8_ofNat_toNat (n : Nat) (h : n < 256) : (UInt8.ofNat n).toNat = n := by
  exact UInt8.toNat_ofNat_of_lt h

/-- Check that `parseFixedDigits` recovers `formatFixedDigits` for 2 digits. -/
theorem parseFixedDigits_format2 (v : Nat) (hv : v < 100) :
    parseFixedDigits (formatFixedDigits v 2) 0 2 = some v := by
  simp only [formatFixedDigits, parseFixedDigits, byteAt, digitOf,
    List.getElem?_cons_zero, List.getElem?_cons_succ, Option.bind_eq_bind,
    Option.bind_some, Option.pure_def, Nat.pow_zero, Nat.pow_one, Nat.div_one]
  rw [uint8_ofNat_toNat _ (by omega), uint8_ofNat_toNat _ (by omega)]
  have hc1 : 48 ≤ 48 + v / 10 % 10 ∧ 48 + v / 10 % 10 ≤ 57 := by omega
  have hc2 : 48 ≤ 48 + v % 10 ∧ 48 + v % 10 ≤ 57 := by omega
  simp only [hc1, hc2, and_self, ite_true, Option.bind_some]
  congr 1
  omega

/-- Check that `parseFixedDigits` recovers `formatFixedDigits` for 4 digits. -/
theorem parseFixedDigits_format4 (v : Nat) (hv : v < 10000) :
    parseFixedDigits (formatFixedDigits v 4) 0 4 = some v := by
  simp only [formatFixedDigits, parseFixedDigits, byteAt, digitOf,
    List.getElem?_cons_zero, List.getElem?_cons_succ, Option.bind_eq_bind,
    Option.bind_some, Option.pure_def, Nat.pow_zero, Nat.pow_one, Nat.div_one]
  rw [uint8_ofNat_toNat _ (by omega), uint8_ofNat_toNat _ (by omega),
      uint8_ofNat_toNat _ (by omega), uint8_ofNat_toNat _ (by omega)]
  have c0 : 48 ≤ 48 + v / 1000 % 10 ∧ 48 + v / 1000 % 10 ≤ 57 := by omega
  have c1 : 48 ≤ 48 + v / 100 % 10 ∧ 48 + v / 100 % 10 ≤ 57 := by omega
  have c2 : 48 ≤ 48 + v / 10 % 10 ∧ 48 + v / 10 % 10 ≤ 57 := by omega
  have c3 : 48 ≤ 48 + v % 10 ∧ 48 + v % 10 ≤ 57 := by omega
  simp only [c0, c1, c2, c3, and_self, ite_true, Option.bind_some]
  congr 1
  omega

end Tempo
