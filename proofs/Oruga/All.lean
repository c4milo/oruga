/-!
# How `all` polls its calls

`all` polls each call that has no result yet, and does so again as long as a poll gave a result. A
call can wait for the result of another one, also of one that comes later in the list. The proofs show
that no such call is left behind, and that a result never changes.
-/
namespace Oruga.All
variable {L V : Type}

/-- Where each call is, and the result that its promise keeps. -/
structure State (L V : Type) where
  loc : Nat → L
  res : Nat → Option V

/-- What a poll of call `i` does. It sees where the call is and each result, and gives the place where
the call waits next, with a result when the call ends. -/
abbrev Poll (L V : Type) := Nat → L → (Nat → Option V) → L × Option V

def set {T : Type} (f : Nat → T) (i : Nat) (x : T) : Nat → T := fun j => if j = i then x else f j

/-- Polls call `i` if it has no result, and says whether this poll gave one. -/
def pollOne (poll : Poll L V) (i : Nat) (s : State L V) : State L V × Bool :=
  match s.res i with
  | some _ => (s, false)
  | none =>
    match poll i (s.loc i) s.res with
    | (l, none) => (⟨set s.loc i l, s.res⟩, false)
    | (l, some v) => (⟨set s.loc i l, set s.res i (some v)⟩, true)

/-- Polls the calls in order, and says whether one of them ended in this pass. -/
def pass (poll : Poll L V) : List Nat → State L V → State L V × Bool
  | [], s => (s, false)
  | i :: is, s =>
    let one := pollOne poll i s
    let rest := pass poll is one.1
    (rest.1, one.2 || rest.2)

/-- `wait_poll` of `all`, with at most `n` passes. -/
def run (poll : Poll L V) (is : List Nat) : Nat → State L V → State L V
  | 0, s => s
  | n + 1, s => let p := pass poll is s; if p.2 then run poll is n p.1 else p.1

/-- A poll of call `i` would change nothing. -/
def Blocked (poll : Poll L V) (s : State L V) (i : Nat) : Prop :=
  s.res i = none → poll i (s.loc i) s.res = (s.loc i, none)

/-- A second poll with the same results does nothing, as `await` asks of each thing to wait for. -/
def Idempotent (poll : Poll L V) : Prop :=
  ∀ i l r l', poll i l r = (l', none) → poll i l' r = (l', none)

theorem pollOne_kept {poll : Poll L V} {i j v} {s : State L V} (h : s.res j = some v) :
    (pollOne poll i s).1.res j = some v := by
  unfold pollOne
  split
  · exact h
  · rename_i e
    split
    · exact h
    · have : j ≠ i := by rintro rfl; simp [e] at h
      simp [set, this, h]

theorem pass_kept {poll : Poll L V} {j v} (is) : ∀ {s : State L V}, s.res j = some v →
    (pass poll is s).1.res j = some v := by
  induction is with
  | nil => exact id
  | cons i is ih => exact fun h => ih (pollOne_kept h)

/-- A promise that has a result keeps it. -/
theorem result_never_changes {poll : Poll L V} {is j v} (n) : ∀ {s : State L V}, s.res j = some v →
    (run poll is n s).res j = some v := by
  induction n with
  | zero => exact id
  | succ n ih =>
    intro s h
    simp only [run]
    split
    · exact ih (pass_kept is h)
    · exact pass_kept is h

theorem pollOne_quiet {poll : Poll L V} (idem : Idempotent poll) {i} {s : State L V}
    (q : (pollOne poll i s).2 = false) :
    Blocked poll (pollOne poll i s).1 i ∧
      ∀ j, Blocked poll s j → Blocked poll (pollOne poll i s).1 j := by
  unfold pollOne at q ⊢
  split at q
  · rename_i v e
    simp only
    exact ⟨fun h => by simp [e] at h, fun _ h => h⟩
  · rename_i e
    split at q
    · rename_i l p
      simp only
      have here : Blocked poll ⟨set s.loc i l, s.res⟩ i := fun _ => by simpa [set] using idem _ _ _ _ p
      refine ⟨here, fun j h => ?_⟩
      by_cases c : j = i
      · exact c ▸ here
      · intro r; simpa [set, c] using h r
    · cases q

theorem pass_quiet {poll : Poll L V} (idem : Idempotent poll) (is) : ∀ {s : State L V},
    (pass poll is s).2 = false →
      (∀ j ∈ is, Blocked poll (pass poll is s).1 j) ∧ ∀ j, Blocked poll s j → Blocked poll (pass poll is s).1 j := by
  induction is with
  | nil => exact fun _ => ⟨by simp, fun _ h => h⟩
  | cons i is ih =>
    intro s q
    simp only [pass, Bool.or_eq_false_iff] at q ⊢
    have ⟨one, others⟩ := pollOne_quiet idem q.1
    have ⟨rest, after⟩ := ih q.2
    refine ⟨fun j m => ?_, fun j h => after j (others j h)⟩
    rcases List.mem_cons.mp m with rfl | m
    · exact after _ one
    · exact rest j m

/-- How many calls have no result. -/
def waiting (is : List Nat) (s : State L V) : Nat := is.countP fun i => (s.res i).isNone

theorem waiting_le {is : List Nat} {s t : State L V} (h : ∀ j v, s.res j = some v → t.res j = some v) :
    waiting is t ≤ waiting is s := by
  apply List.countP_mono_left
  intro j _ n
  cases e : s.res j with
  | none => rfl
  | some v => simp [h j v e] at n

theorem waiting_lt {is : List Nat} {s t : State L V} {i} (m : i ∈ is) (a : s.res i = none)
    (b : (t.res i).isSome) (h : ∀ j v, s.res j = some v → t.res j = some v) :
    waiting is t < waiting is s := by
  induction is with
  | nil => cases m
  | cons k is ih =>
    have le : waiting is t ≤ waiting is s := waiting_le h
    simp only [waiting, List.countP_cons] at le ih ⊢
    rcases List.mem_cons.mp m with rfl | m
    · cases c : t.res i <;> simp_all <;> omega
    · have lt := ih m
      cases c : s.res k with
      | none => cases d : t.res k <;> simp <;> omega
      | some v => simp [h k v c]; omega

theorem pass_ends_one {poll : Poll L V} (is) : ∀ {s : State L V}, (pass poll is s).2 = true →
    ∃ i ∈ is, s.res i = none ∧ ((pass poll is s).1.res i).isSome := by
  induction is with
  | nil => intro s q; cases q
  | cons i is ih =>
    intro s q
    simp only [pass, Bool.or_eq_true] at q ⊢
    rcases q with q | q
    · refine ⟨i, by simp, ?_⟩
      have ⟨v, a, b⟩ : ∃ v, s.res i = none ∧ (pollOne poll i s).1.res i = some v := by
        unfold pollOne at q ⊢
        split at q
        · cases q
        · rename_i e
          split at q
          · cases q
          · rename_i l v p; exact ⟨v, e, by simp [set]⟩
      exact ⟨a, by simp [pass_kept is b]⟩
    · have ⟨j, m, a, b⟩ := ih q
      refine ⟨j, by simp [m], ?_, b⟩
      cases e : s.res j with
      | none => rfl
      | some v => simp [pollOne_kept e] at a

/-- After `wait_poll` of `all`, no call without a result could go on: a poll of it would do nothing. The
number of passes must be greater than the number of calls that wait. -/
theorem no_call_can_go_on {poll : Poll L V} (idem : Idempotent poll) {is : List Nat} (n) :
    ∀ {s : State L V}, waiting is s < n → ∀ i ∈ is, Blocked poll (run poll is n s) i := by
  induction n with
  | zero => intro s h; omega
  | succ n ih =>
    intro s h
    simp only [run]
    split
    · rename_i q
      have ⟨i, m, a, b⟩ := pass_ends_one is q
      have := waiting_lt (t := (pass poll is s).1) m a b fun _ _ => pass_kept is
      exact ih (by omega)
    · rename_i q
      exact (pass_quiet idem is (by simpa using q)).1

/-- One pass more than the number of calls is always enough. -/
theorem passes_are_enough {poll : Poll L V} (idem : Idempotent poll) (is : List Nat) (s : State L V) :
    ∀ i ∈ is, Blocked poll (run poll is (is.length + 1) s) i :=
  no_call_can_go_on idem _ (Nat.lt_succ_of_le List.countP_le_length)

end Oruga.All
#print axioms Oruga.All.passes_are_enough
#print axioms Oruga.All.result_never_changes
