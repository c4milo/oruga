import Oruga.All
/-!
# How `all` ends

A call that has not ended waits for something outside of `all`, or for the promise of a call of the same `all`.
When no call waits for something outside, either each call has ended, or none can ever go on again. `all` gives
`error.Deadlock` for the second case. These proofs do not cover how `all` finds that case.
-/
namespace Oruga.All
variable {L V : Type}

/-- The promise that a call waits for at a place, or none when it waits for something else. -/
abbrev WaitsFor (L : Type) := L → Option Nat

/-- A call that waits for a promise goes on when, and only when, the promise has its result. -/
structure Obeys (poll : Poll L V) (on : WaitsFor L) : Prop where
  stays : ∀ i l j r, on l = some j → r j = none → poll i l r = (l, none)
  goes_on : ∀ i l j r, on l = some j → r j ≠ none → poll i l r ≠ (l, none)

/-- Call `i` waits for something that no call of this `all` gives. -/
def Outside (on : WaitsFor L) (is : List Nat) (s : State L V) (i : Nat) : Prop :=
  s.res i = none ∧ ∀ j ∈ is, on (s.loc i) ≠ some j

def Ended (is : List Nat) (s : State L V) : Prop := ∀ i ∈ is, s.res i ≠ none

/-- Some call has not ended, and each such call waits for the promise of a call that has not ended, maybe its own. -/
def Deadlock (on : WaitsFor L) (is : List Nat) (s : State L V) : Prop :=
  ¬ Ended is s ∧ ∀ i ∈ is, s.res i = none → ∃ j ∈ is, on (s.loc i) = some j ∧ s.res j = none

theorem pollOne_stuck {poll : Poll L V} {on} (o : Obeys poll on) {is} {s : State L V}
    (d : Deadlock on is s) {i} (m : i ∈ is) : pollOne poll i s = (s, false) := by
  unfold pollOne
  split
  · rfl
  · rename_i e
    have ⟨j, _, w, n⟩ := d.2 i m e
    rw [o.stays i _ j _ w n]
    have : set s.loc i (s.loc i) = s.loc := by
      funext k; by_cases c : k = i <;> simp [set, c]
    simp [this]

theorem pass_stuck {poll : Poll L V} {on} (o : Obeys poll on) {is} {s : State L V}
    (d : Deadlock on is s) : ∀ js, (∀ j ∈ js, j ∈ is) → pass poll js s = (s, false)
  | [], _ => rfl
  | j :: js, h => by
    simp [pass, pollOne_stuck o d (h j (by simp)), pass_stuck o d js fun k m => h k (by simp [m])]

/-- A deadlock never ends by itself: no number of polls changes anything. No call waits for something outside,
so no answer can change anything either. -/
theorem deadlock_is_real {poll : Poll L V} {on} (o : Obeys poll on) {is} {s : State L V}
    (d : Deadlock on is s) (n) : run poll is n s = s ∧ ∀ i ∈ is, ¬ Outside on is s i := by
  refine ⟨?_, fun i m ⟨e, w⟩ => ?_⟩
  · cases n with
    | zero => rfl
    | succ n => simp [run, pass_stuck o d is fun _ h => h]
  · have ⟨j, k, c, _⟩ := d.2 i m e
    exact w j k c

/-- After a poll of `all`, each call has ended, or there is a deadlock, or a call waits for something outside. -/
theorem ended_or_deadlock_or_outside {poll : Poll L V} {on} (o : Obeys poll on) (idem : Idempotent poll)
    (is : List Nat) (s : State L V) :
    let t := run poll is (is.length + 1) s
    Ended is t ∨ Deadlock on is t ∨ ∃ i ∈ is, Outside on is t i := by
  intro t
  by_cases e : Ended is t
  · exact .inl e
  by_cases w : ∃ i ∈ is, Outside on is t i
  · exact .inr (.inr w)
  refine .inr (.inl ⟨e, fun i m n => ?_⟩)
  apply Classical.byContradiction
  intro c
  refine w ⟨i, m, n, fun j k h => c ⟨j, k, h, ?_⟩⟩
  apply Classical.byContradiction
  intro r
  exact o.goes_on i _ j _ h r (passes_are_enough idem is s i m n)

/-- `left` counts the answers from outside that a call can still take at a place. A poll never makes it larger. -/
def Bounded (poll : Poll L V) (left : L → Nat) : Prop :=
  ∀ i l r, left (poll i l r).1 ≤ left l

/-- One answer from outside, for call `i`, and the poll of `all` after it. -/
inductive Answer (poll : Poll L V) (on : WaitsFor L) (left : L → Nat) (is : List Nat) : State L V → State L V → Prop
  | mk {s i l} : i ∈ is → Outside on is s i → left l < left (s.loc i) →
      Answer poll on left is s (run poll is (is.length + 1) ⟨set s.loc i l, s.res⟩)

inductive Answers (poll : Poll L V) (on : WaitsFor L) (left : L → Nat) (is : List Nat) : Nat → State L V → State L V → Prop
  | none {s} : Answers poll on left is 0 s s
  | more {n s t u} : Answer poll on left is s t → Answers poll on left is n t u → Answers poll on left is (n + 1) s u

def total (left : L → Nat) (is : List Nat) (s : State L V) : Nat := (is.map fun i => left (s.loc i)).sum

theorem total_le {left : L → Nat} {is : List Nat} {s t : State L V} (h : ∀ i, left (t.loc i) ≤ left (s.loc i)) :
    total left is t ≤ total left is s := by
  induction is with
  | nil => simp [total]
  | cons i is ih => simp only [total, List.map_cons, List.sum_cons] at ih ⊢; have := h i; omega

theorem total_lt {left : L → Nat} {is : List Nat} {s t : State L V} (h : ∀ i, left (t.loc i) ≤ left (s.loc i))
    {i} (m : i ∈ is) (l : left (t.loc i) < left (s.loc i)) : total left is t < total left is s := by
  induction is with
  | nil => cases m
  | cons k is ih =>
    have le : total left is t ≤ total left is s := total_le h
    simp only [total, List.map_cons, List.sum_cons] at le ih ⊢
    rcases List.mem_cons.mp m with rfl | m
    · omega
    · have := ih m; have := h k; omega

theorem pollOne_left {poll : Poll L V} {left} (b : Bounded poll left) (i) (s : State L V) (k) :
    left ((pollOne poll i s).1.loc k) ≤ left (s.loc k) := by
  unfold pollOne
  split
  · simp
  · have := b i (s.loc i) s.res
    split <;> rename_i p <;> rw [p] at this <;> by_cases c : k = i <;> simp_all [set]

theorem pass_left {poll : Poll L V} {left} (b : Bounded poll left) : ∀ is (s : State L V) k,
    left ((pass poll is s).1.loc k) ≤ left (s.loc k)
  | [], _, _ => Nat.le_refl _
  | i :: is, s, k => Nat.le_trans (pass_left b is _ k) (pollOne_left b i s k)

theorem run_left {poll : Poll L V} {left} (b : Bounded poll left) (is) : ∀ n (s : State L V) k,
    left ((run poll is n s).loc k) ≤ left (s.loc k)
  | 0, _, _ => Nat.le_refl _
  | n + 1, s, k => by
    simp only [run]
    split
    · exact Nat.le_trans (run_left b is n _ k) (pass_left b is s k)
    · exact pass_left b is s k

theorem answer_lt {poll : Poll L V} {on left} (b : Bounded poll left) {is} {s t : State L V}
    (a : Answer poll on left is s t) : total left is t < total left is s := by
  cases a with
  | @mk i l m _ lt =>
    have less : total left is ⟨set s.loc i l, s.res⟩ < total left is s := by
      refine total_lt (fun k => ?_) m (by simpa [set] using lt)
      by_cases c : k = i
      · subst c; simp [set]; omega
      · simp [set, c]
    have := total_le (is := is) (run_left b is (is.length + 1) ⟨set s.loc i l, s.res⟩)
    omega

/-- `all` takes no more answers than its calls can take together. This holds from each state. -/
theorem answers_are_bounded {poll : Poll L V} {on left} (b : Bounded poll left) {is n} {s t : State L V}
    (a : Answers poll on left is n s t) : n ≤ total left is s := by
  induction a with
  | none => exact Nat.zero_le _
  | more a _ ih => have := answer_lt b a; omega

/-- The answers can arrive in any order. When no call waits for something outside any more, each call has ended, or
there is a deadlock. -/
theorem ends_or_deadlock {poll : Poll L V} {on} {left : L → Nat} (o : Obeys poll on) (idem : Idempotent poll)
    {is n} {s t : State L V} (a : Answers poll on left is n (run poll is (is.length + 1) s) t)
    (w : ∀ i ∈ is, ¬ Outside on is t i) : Ended is t ∨ Deadlock on is t := by
  generalize h : run poll is (is.length + 1) s = u at a
  induction a generalizing s with
  | none =>
    subst h
    rcases ended_or_deadlock_or_outside o idem is s with e | d | ⟨i, k, x⟩
    · exact .inl e
    · exact .inr d
    · exact absurd x (w i k)
  | more b _ ih => cases b with | mk _ _ _ => exact ih w rfl

end Oruga.All
#print axioms Oruga.All.deadlock_is_real
#print axioms Oruga.All.ended_or_deadlock_or_outside
#print axioms Oruga.All.answers_are_bounded
#print axioms Oruga.All.ends_or_deadlock
