import Oruga.Lower
/-! Writes each small handler and its machine, one a line, for the Zig core to repeat. -/
open Oruga
abbrev S := Stmt Unit Unit Unit

def ex : Exit → String
  | .next => "n" | .brk n => s!"b{n}" | .cont n => s!"c{n}" | .ret false => "o" | .ret true => "e"
def exs (xs : List Exit) : String := ".".intercalate (xs.map ex)
def show_ : S → String
  | .skip => "k" | .act _ x xs => s!"a{exs (x :: xs)}," | .wait _ => "w"
  | .seq s t => "s" ++ show_ s ++ show_ t | .ite _ s t => "i" ++ show_ s ++ show_ t
  | .loop s t => "l" ++ show_ s ++ show_ t
  | .scope e d r => (if e then "x" else "d") ++ show_ d ++ show_ r
def instr : Instr Unit Unit Unit → String
  | .goto l => s!"g{l}"
  | .act _ x xs to => "a" ++ ".".intercalate ((x :: xs).map fun x => toString (to x))
  | .branch _ y n => s!"b{y}.{n}"
  | .wait _ n none => s!"w{n}"
  | .wait _ n (some c) => s!"w{n}.{c}"
  | .done _ => "."
def line (s : S) : String := show_ s ++ " " ++ ";".intercalate ((compile s).map instr)

def act (xs : List Exit) : S := match xs with | [] => .skip | x :: xs => .act () x xs
def many : List S := [.skip, .wait (), act [.next], act [.ret true, .next], act [.ret false, .ret true],
  act [.brk 0, .next], act [.cont 0, .brk 1, .next], act [.cont 1]]
def few : List S := [.wait (), act [.ret true, .next], act [.brk 0, .cont 1, .next], act [.ret false, .ret true]]
def ops : List (S → S → S) := [.seq, .ite (), .loop, .scope false, .scope true]

def trees (leaves : List S) : Nat → List S
  | 0 => leaves
  | n + 1 => (List.range (n + 1)).attach.flatMap fun ⟨i, h⟩ =>
      have : i < n + 1 := List.mem_range.mp h
      have : n - i < n + 1 := by omega
      ops.flatMap fun f => (trees leaves i).flatMap fun s => (trees leaves (n - i)).map (f s)

/-- `lake env lean --run Vectors.lean` writes the small set that `lower_vectors.txt` keeps. The argument
`full` gives every handler of up to two joins, with a smaller choice of leaves at three. -/
def main (args : List String) : IO Unit := do
  let sets := if args == ["full"] then [(many, 0), (many, 1), (many, 2), (few, 3)]
    else [(many, 0), (many, 1), (few, 2)]
  let out ← IO.getStdout
  for (leaves, n) in sets do
    for s in trees leaves n do out.putStrLn (line s)
