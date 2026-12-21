import Tempo.Core
/-!
# Oracle wire format

One case per line: `target<TAB>hex-input`.
The oracle answers with `impl<TAB>spec`, where each side is `OK:<payload>`,
`ERR`, or `-` when the target has no separate executable spec.
The Mojo drivers under `formal/difftest/drivers/` print the exact same
`OK:<payload>` / `ERR` strings so the runner compares lines verbatim.
-/
namespace Oracle

open Tempo

def hexChar (d : Nat) : Char :=
  if d < 10 then Char.ofNat (48 + d) else Char.ofNat (87 + d)

def toHex (b : Bytes) : String :=
  String.ofList (b.flatMap fun x => [hexChar (x.toNat / 16), hexChar (x.toNat % 16)])

def nibble? (c : Char) : Option Nat :=
  if '0' ≤ c ∧ c ≤ '9' then some (c.toNat - 48)
  else if 'a' ≤ c ∧ c ≤ 'f' then some (c.toNat - 87)
  else if 'A' ≤ c ∧ c ≤ 'F' then some (c.toNat - 55)
  else none

def ofHexList : List Char → Option Bytes
  | [] => some []
  | a :: b :: rest => do
    let hi ← nibble? a
    let lo ← nibble? b
    let tl ← ofHexList rest
    pure (UInt8.ofNat (hi * 16 + lo) :: tl)
  | [_] => none

def ofHex? (s : String) : Option Bytes := ofHexList s.toList

def bytesToAsciiString (b : Bytes) : String :=
  String.ofList (b.map fun x => Char.ofNat x.toNat)

/-- Big-endian unsigned integer of `n` bytes starting at `pos`. -/
def readBeU (b : Bytes) (pos n : Nat) : Option Nat :=
  if pos + n > b.length then none
  else
    let rec go (i acc : Nat) : Nat :=
      match i with
      | 0 => acc
      | k + 1 =>
        let byte := (b[pos + (n - 1 - k)]!).toNat
        go k (acc * 256 + byte)
    some (go n 0)

/-- Big-endian signed 32-bit integer at `pos`. -/
def readBeI32 (b : Bytes) (pos : Nat) : Option Int :=
  match readBeU b pos 4 with
  | none => none
  | some u =>
    if u ≥ 2147483648 then some (Int.ofNat u - 4294967296) else some (Int.ofNat u)

/-- Big-endian signed 64-bit integer at `pos`. -/
def readBeI64 (b : Bytes) (pos : Nat) : Option Int :=
  match readBeU b pos 8 with
  | none => none
  | some u =>
    if u ≥ 9223372036854775808 then some (Int.ofNat u - 18446744073709551616)
    else some (Int.ofNat u)

end Oracle
