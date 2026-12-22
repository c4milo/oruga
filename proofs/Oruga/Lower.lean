/-!
# The translation of a handler that waits into a state machine

`Stmt` is what the generator reads a handler into. `lower` is what it writes. The theorem
`same_behaviour` says that the two do the same: they wait for the same things in the same order
with the same data, and they end the same way, for every answer and every request to stop.
-/
namespace Oruga

/-- A way to leave a statement. `brk n` and `cont n` name the loop by how many loops lie between.
`ret true` returns an error. -/
inductive Exit
  | next | brk (n : Nat) | cont (n : Nat) | ret (err : Bool)
  deriving DecidableEq, Repr

/-- How a handler ended. -/
inductive Outcome
  | finished | returned (err : Bool)
  deriving DecidableEq, Repr

def outcome : Exit → Outcome
  | .ret e => .returned e
  | _ => .finished

/-- A handler. `A` names code copied as written, `C` a condition and `W` a thing to wait for.
An `act` leaves by `x` or by one of `xs`, the exits its text holds.
`scope e d r` is `defer d; r`, or `errdefer d; r` when `e` is set. -/
inductive Stmt (A C W : Type)
  | skip
  | act (a : A) (x : Exit) (xs : List Exit)
  | wait (w : W)
  | seq (s t : Stmt A C W)
  | ite (c : C) (s t : Stmt A C W)
  | loop (body post : Stmt A C W)
  | scope (errOnly : Bool) (d r : Stmt A C W)

/-- What the copied code does to the data `D`. -/
structure Sem (A C W D : Type) where
  act : A → D → Exit × D
  cond : C → D → Bool × D
  /-- Records that the handler was stopped. -/
  stopped : D → D

variable {A C W D : Type}

def Sem.actIn (m : Sem A C W D) (a : A) (x : Exit) (xs : List Exit) (d : D) : Exit × D :=
  let r := m.act a d
  (if r.1 ∈ x :: xs then r.1 else x, r.2)

/-! ## What a handler means -/

inductive Kont (A C W : Type)
  | stop
  | seq (t : Stmt A C W) (k : Kont A C W)
  | body (b p : Stmt A C W) (k : Kont A C W)
  | post (b p : Stmt A C W) (k : Kont A C W)
  | scope (errOnly : Bool) (d : Stmt A C W) (k : Kont A C W)
  /-- A deferred statement runs; then the exit `x` goes on. -/
  | after (x : Exit) (k : Kont A C W)

/-- Whether a deferred statement runs now. Its waits are not cut short. -/
def cleanup : Kont A C W → Bool
  | .stop => false
  | .seq _ k | .body _ _ k | .post _ _ k | .scope _ _ k => cleanup k
  | .after _ _ => true

inductive Focus (A C W : Type)
  | run (s : Stmt A C W)
  | exit (x : Exit)

structure Src (A C W D : Type) where
  f : Focus A C W
  k : Kont A C W
  d : D
  /-- A request to stop has come. -/
  halt : Bool

/-- What a machine does next: a silent step, a wait, or its end. -/
inductive Next (W D S : Type)
  | tau (s : S)
  | waits (w : W) (d : D) (resume : D → Bool → S)
  | ends (o : Outcome) (d : D)
  | stuck

def leaveLoop : Exit → Exit
  | .brk 0 => .next
  | .brk (n + 1) => .brk n
  | .cont (n + 1) => .cont n
  | x => x

def goesOn : Exit → Bool
  | .next | .cont 0 => true
  | _ => false

/-- Whether an exit runs a deferred statement. -/
def runs (errOnly : Bool) (x : Exit) : Bool := !errOnly || x == .ret true

def srcExit (m : Sem A C W D) (x : Exit) (k : Kont A C W) (d : D) (h : Bool) :
    Next W D (Src A C W D) :=
  let _ := m
  match k with
  | .stop => .ends (outcome x) d
  | .seq t k => if x = .next then .tau ⟨.run t, k, d, h⟩ else .tau ⟨.exit x, k, d, h⟩
  | .body b p k =>
    if goesOn x then .tau ⟨.run p, .post b p k, d, h⟩ else .tau ⟨.exit (leaveLoop x), k, d, h⟩
  | .post b p k =>
    if goesOn x then .tau ⟨.run (.loop b p), k, d, h⟩ else .tau ⟨.exit (leaveLoop x), k, d, h⟩
  | .scope e s k =>
    if runs e x then .tau ⟨.run s, .after x k, d, h⟩ else .tau ⟨.exit x, k, d, h⟩
  | .after y k => .tau ⟨.exit y, k, d, h⟩

def srcNext (m : Sem A C W D) (c : Src A C W D) : Next W D (Src A C W D) :=
  match c.f with
  | .exit x => srcExit m x c.k c.d c.halt
  | .run .skip => .tau ⟨.exit .next, c.k, c.d, c.halt⟩
  | .run (.act a x xs) =>
    let r := m.actIn a x xs c.d
    .tau ⟨.exit r.1, c.k, r.2, c.halt⟩
  | .run (.wait w) =>
    if c.halt && !cleanup c.k then .tau ⟨.exit (.ret true), c.k, m.stopped c.d, c.halt⟩
    else .waits w c.d fun d stop =>
      if (c.halt || stop) && !cleanup c.k then ⟨.exit (.ret true), c.k, m.stopped d, true⟩
      else ⟨.exit .next, c.k, d, c.halt || stop⟩
  | .run (.seq s t) => .tau ⟨.run s, .seq t c.k, c.d, c.halt⟩
  | .run (.ite q s t) =>
    let r := m.cond q c.d
    .tau ⟨.run (if r.1 then s else t), c.k, r.2, c.halt⟩
  | .run (.loop b p) => .tau ⟨.run b, .body b p c.k, c.d, c.halt⟩
  | .run (.scope e s r) => .tau ⟨.run r, .scope e s c.k, c.d, c.halt⟩

/-! ## The state machine -/

abbrev Label := Nat

/-- One arm of the generated switch. -/
inductive Instr (A C W : Type)
  | goto (l : Label)
  | act (a : A) (x : Exit) (xs : List Exit) (to : Exit → Label)
  | branch (c : C) (yes no : Label)
  /-- `cut` is where a stop goes, or none in a deferred statement. -/
  | wait (w : W) (next : Label) (cut : Option Label)
  | done (o : Outcome)

structure Mach (D : Type) where
  pc : Label
  d : D
  halt : Bool

def machNext (m : Sem A C W D) (code : List (Instr A C W)) (c : Mach D) : Next W D (Mach D) :=
  match code[c.pc]? with
  | none => .stuck
  | some (.goto l) => .tau ⟨l, c.d, c.halt⟩
  | some (.act a x xs to) =>
    let r := m.actIn a x xs c.d
    .tau ⟨to r.1, r.2, c.halt⟩
  | some (.branch q yes no) =>
    let r := m.cond q c.d
    .tau ⟨if r.1 then yes else no, r.2, c.halt⟩
  | some (.wait w next none) => .waits w c.d fun d stop => ⟨next, d, c.halt || stop⟩
  | some (.wait w next (some cut)) =>
    if c.halt then .tau ⟨cut, m.stopped c.d, c.halt⟩
    else .waits w c.d fun d stop =>
      if stop then ⟨cut, m.stopped d, true⟩ else ⟨next, d, false⟩
  | some (.done o) => .ends o c.d

/-! ## The translation -/

/-- Appends `ys` without what `xs` holds. -/
def union (xs ys : List Exit) : List Exit := xs ++ ys.filter (· ∉ xs)

/-- The exits a statement can take. `cl` says that it runs inside a deferred statement. -/
def exits (cl : Bool) : Stmt A C W → List Exit
  | .skip => [.next]
  | .act _ x xs => union [x] xs
  | .wait _ => if cl then [.next] else [.next, .ret true]
  | .seq s t => union ((exits cl s).filter (· ≠ .next)) (exits cl t)
  | .ite _ s t => union (exits cl s) (exits cl t)
  | .loop b p => union [] (((union (exits cl b) (exits cl p)).filter (!goesOn ·)).map leaveLoop)
  | .scope _ _ r => exits cl r

/-- The exits of `r` that run its deferred statement, each with a copy of its own. -/
def copies (cl e : Bool) (r : Stmt A C W) : List Exit := (exits cl r).filter (runs e)

/-- How many arms a statement takes. -/
def size (cl : Bool) : Stmt A C W → Nat
  | .skip | .act .. | .wait _ => 1
  | .seq s t => size cl s + size cl t
  | .ite _ s t => 1 + size cl s + size cl t
  | .loop b p => size cl b + size cl p
  | .scope e d r => size cl r + (copies cl e r).length * size true d

def inLoop (env : Exit → Label) (on : Label) (x : Exit) : Label :=
  if goesOn x then on else env (leaveLoop x)

/-- The arms of a statement, the first at `at_`. `env` gives the arm that each exit goes to. -/
def lower (cl : Bool) (env : Exit → Label) (at_ : Label) : Stmt A C W → List (Instr A C W)
  | .skip => [.goto (env .next)]
  | .act a x xs => [.act a x xs env]
  | .wait w => [.wait w (env .next) (if cl then none else some (env (.ret true)))]
  | .seq s t =>
    let mid := at_ + size cl s
    lower cl (fun x => if x = .next then mid else env x) at_ s ++ lower cl env mid t
  | .ite c s t =>
    let no := at_ + 1 + size cl s
    .branch c (at_ + 1) no :: (lower cl env (at_ + 1) s ++ lower cl env no t)
  | .loop b p =>
    let mid := at_ + size cl b
    lower cl (inLoop env mid) at_ b ++ lower cl (inLoop env at_) mid p
  | .scope e d r =>
    let xs := copies cl e r
    let first := at_ + size cl r
    lower cl (fun x => if runs e x then first + xs.idxOf x * size true d else env x) at_ r ++
      (xs.mapIdx fun i x => lower true (fun _ => env x) (first + i * size true d) d).flatten

/-- The whole machine: three arms that end it, then the handler, which starts at arm 3. -/
def compile (s : Stmt A C W) : List (Instr A C W) :=
  .done .finished :: .done (.returned false) :: .done (.returned true) ::
    lower false (fun | .ret false => 1 | .ret true => 2 | _ => 0) 3 s

def start (d : D) : Mach D := ⟨3, d, false⟩
def begin_ (s : Stmt A C W) (d : D) : Src A C W D := ⟨.run s, .stop, d, false⟩

end Oruga
