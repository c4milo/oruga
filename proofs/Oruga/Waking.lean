import Oruga.Rules
/-!
# What the runtime adds to the machine

The first part shows that the poll arm the generator prints does what `Instr.wait` says. The second
is colibri's side: the slot of a request, the handle a program keeps, and the wake call.
-/
namespace Oruga

/-! ## The poll arm -/

inductive Went (V : Type)
  | parked | cut | next (v : V)
  deriving Repr

/-- The printed arm: `cuts` when a stop may end the wait, `polled` once the pending work started,
and `leaf` what it answers. -/
def arm {V : Type} (cuts halt polled : Bool) (leaf : Option V) : Went V :=
  if cuts && halt && !polled then .cut
  else match leaf with
    | none => .parked
    | some v => if cuts && halt then .cut else .next v

/-- Later polls: whether a stop came before each, and what the pending work answered. -/
def later {V : Type} (cuts halt : Bool) : List (Bool × Option V) → Went V × Bool
  | [] => (.parked, halt)
  | (stop, leaf) :: rest =>
    match arm cuts (halt || stop) true leaf with
    | .parked => later cuts (halt || stop) rest
    | w => (w, halt || stop)

/-- A stop that came before the wait ends it before the pending work starts. -/
theorem arm_before {V : Type} (leaf : Option V) : arm true true false leaf = .cut := rfl

/-- However many polls find no answer, the wait ends as `Instr.wait` does: with the answer, or cut
if a stop came by then. The pending work has answered by that time in both cases. -/
theorem later_ends {V : Type} (cuts : Bool) (v : V) (stop : Bool) (rest) :
    ∀ (idle : List Bool) (halt : Bool),
      later cuts halt (idle.map (·, none) ++ (stop, some v) :: rest) =
        let h := halt || idle.any id || stop
        (if cuts && h then .cut else .next v, h) := by
  intro idle
  induction idle with
  | nil => intro halt; cases cuts <;> cases halt <;> cases stop <;> simp [later, arm]
  | cons b t ih =>
    intro halt
    have := ih (halt || b)
    cases cuts <;> cases halt <;> cases b <;> simp_all [later, arm]

/-! ## Waking a request -/

/-- One slot of colibri. `gen` changes each time the slot opens. -/
structure Slot where
  gen : Nat
  used : Bool
  /-- The handler gave the thread back and waits. -/
  parked : Bool
  /-- A wake waits for the loop. -/
  queued : Bool

/-- Pending work: the handle it wakes, and whether it has its answer. -/
structure Work where
  handle : Nat
  answered : Bool

structure World where
  slot : Slot
  /-- The work that the request in the slot waits for. -/
  mine : Work
  /-- Work of requests that ended before their answer came. -/
  stale : List Nat

def wake (s : Slot) (handle : Nat) : Slot :=
  if s.used && s.gen == handle then { s with queued := true } else s

inductive Step : World → World → Prop
  /-- The handler polls work without an answer, and parks. -/
  | park {w g} : w.slot.used = true → g = w.slot.gen →
      Step w { w with slot := { w.slot with parked := true }, mine := ⟨g, false⟩ }
  /-- The work gets its answer and wakes the request. -/
  | answer {w} : w.mine.answered = false →
      Step w { w with slot := wake w.slot w.mine.handle, mine := { w.mine with answered := true } }
  /-- Work of a request that ended answers late. -/
  | late {w h} : h ∈ w.stale → Step w { w with slot := wake w.slot h, stale := w.stale.erase h }
  /-- The loop takes the wake and polls the handler, which goes on or parks again. -/
  | poll {w} : w.slot.queued = true →
      Step w { w with slot := { w.slot with queued := false, parked := !w.mine.answered } }
  /-- The request ends, with its work perhaps still open. -/
  | close {w} : w.slot.used = true →
      Step w { w with
        slot := ⟨w.slot.gen, false, false, false⟩
        stale := if w.mine.answered then w.stale else w.mine.handle :: w.stale
        mine := ⟨w.slot.gen, true⟩ }
  /-- The slot takes a new request. -/
  | open_ {w} : w.slot.used = false →
      Step w { w with slot := ⟨w.slot.gen + 1, true, false, false⟩, mine := ⟨w.slot.gen + 1, true⟩ }

structure Inv (w : World) : Prop where
  mine : w.mine.handle = w.slot.gen
  /-- A parked handler with an answer has a wake on its way. -/
  noLoss : w.slot.used = true → w.slot.parked = true → w.mine.answered = true → w.slot.queued = true
  past : ∀ h ∈ w.stale, h < w.slot.gen ∨ (h = w.slot.gen ∧ w.slot.used = false)
  idle : w.slot.used = false → w.mine.answered = true

theorem inv_step {w w'} (I : Inv w) (S : Step w w') : Inv w' := by
  obtain ⟨m, n, p, i⟩ := I
  cases S with
  | park u g => exact ⟨g, by simp, fun h hh => p h hh, by simp [u]⟩
  | answer a =>
    refine ⟨?_, ?_, ?_, by simp⟩
    · simp only [wake]; split <;> exact m
    · intro u _ _
      have used : w.slot.used = true := by
        cases h : w.slot.used
        · simp [i h] at a
        · rfl
      simp [wake, m, used]
    · intro h hh
      have := p h hh
      simp only [wake]; split <;> exact this
  | @late h mem =>
    have q := p h mem
    have same : wake w.slot h = w.slot := by
      simp only [wake]
      split
      · rename_i c; simp at c; rcases q with q | q
        · omega
        · simp [q.2] at c
      · rfl
    rw [same]
    exact ⟨m, n, fun x hx => p x (List.mem_of_mem_erase hx), i⟩
  | poll q => exact ⟨m, fun u k a => by simp_all, p, i⟩
  | close u =>
    refine ⟨rfl, by simp, ?_, by simp⟩
    intro h hh
    simp only at hh ⊢
    split at hh
    · have := p h hh; grind
    · rcases List.mem_cons.mp hh with rfl | hh
      · exact Or.inr ⟨m, by trivial⟩
      · have := p h hh; grind
  | open_ u =>
    refine ⟨rfl, by simp, ?_, by simp⟩
    intro h hh
    have := p h hh
    simp only; omega

inductive Reach : World → Prop
  | init : Reach ⟨⟨0, false, false, false⟩, ⟨0, true⟩, []⟩
  | step {w w'} : Reach w → Step w w' → Reach w'

theorem inv_reach {w} (R : Reach w) : Inv w := by
  induction R with
  | init => exact ⟨rfl, by simp, by simp, by simp⟩
  | step _ s ih => exact inv_step ih s

/-- No wake is lost: a parked handler whose work has its answer has a wake on its way. -/
theorem no_lost_wake {w} (R : Reach w) (u : w.slot.used = true) (k : w.slot.parked = true)
    (a : w.mine.answered = true) : w.slot.queued = true := (inv_reach R).noLoss u k a

/-- Late work of a request that ended never touches the request that has the slot now. -/
theorem late_wake_is_ignored {w h} (R : Reach w) (m : h ∈ w.stale) : wake w.slot h = w.slot := by
  rcases (inv_reach R).past h m with q | q
  · simp only [wake]; split
    · rename_i c; simp at c; omega
    · rfl
  · simp [wake, q.2]

end Oruga
#print axioms Oruga.later_ends
#print axioms Oruga.no_lost_wake
#print axioms Oruga.late_wake_is_ignored
