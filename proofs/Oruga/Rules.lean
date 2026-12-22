import Oruga.Proof
/-! # Rules that every handler keeps -/
namespace Oruga
variable {A C W D : Type}

/-- The deferred statements that `k` still holds. -/
def pending : Kont A C W → Nat
  | .stop => 0
  | .seq _ k | .body _ _ k | .post _ _ k | .after _ k => pending k
  | .scope e _ k => (if e then 0 else 1) + pending k

/-- How many `defer`s this step meets. -/
def meets (c : Src A C W D) : Nat :=
  match c.f with
  | .run (.scope false _ _) => 1
  | _ => 0

/-- How many deferred statements this step starts. -/
def starts (c : Src A C W D) : Nat :=
  match c.f, c.k with
  | .exit _, .scope false _ _ => 1
  | _, _ => 0

/-- A run of the handler, with the `defer`s it met and the deferred statements it started. -/
inductive Path (m : Sem A C W D) : Src A C W D → Nat → Nat → Src A C W D → Prop
  | refl {s} : Path m s 0 0 s
  | tau {s a b t u} : Path m s a b t → srcNext m t = .tau u → Path m s (a + meets t) (b + starts t) u
  | wait {s a b t w d r x y} : Path m s a b t → srcNext m t = .waits w d r → Path m s a b (r x y)

theorem tau_pending {m : Sem A C W D} {t u} (h : srcNext m t = .tau u) :
    pending t.k + meets t = pending u.k + starts t := by
  obtain ⟨f, k, d, h'⟩ := t
  cases f with
  | run s =>
    cases s with
    | scope e a b => simp only [srcNext] at h; cases h; cases e <;> simp [pending, meets, starts, Nat.add_comm]
    | wait w =>
      simp only [srcNext] at h
      split at h
      · cases h; simp [meets, starts]
      · cases h
    | _ => simp only [srcNext] at h; cases h; simp [pending, meets, starts]
  | exit x =>
    simp only [srcNext] at h
    cases k with
    | stop => simp [srcExit] at h
    | scope e a k =>
      simp only [srcExit] at h
      cases e
      · simp only [runs, Bool.not_false, Bool.true_or, ite_true] at h
        cases h; simp [pending, meets, starts, Nat.add_comm]
      · split at h <;> cases h <;> simp [pending, meets, starts]
    | after y k => simp only [srcExit] at h; cases h; simp [pending, meets, starts]
    | _ => simp only [srcExit] at h; split at h <;> cases h <;> simp [pending, meets, starts]

theorem wait_kont {m : Sem A C W D} {t w d r} (h : srcNext m t = .waits w d r) (x y) :
    (r x y).k = t.k := by
  obtain ⟨f, k, d', h'⟩ := t
  cases f with
  | run s =>
    cases s with
    | wait w =>
      simp only [srcNext] at h
      split at h
      · cases h
      · cases h; simp only; split <;> rfl
    | _ => simp [srcNext] at h
  | exit x => simp only [srcNext] at h; cases k <;> simp only [srcExit] at h <;> (try split at h) <;> cases h

theorem path_pending {m : Sem A C W D} {s a b t} (h : Path m s a b t) :
    pending s.k + a = pending t.k + b := by
  induction h with
  | refl => rfl
  | tau _ e ih => have := tau_pending e; omega
  | wait _ e ih => rw [wait_kont e]; exact ih

/-- When a handler ends, each `defer` it met has run once: no more, and none left out. -/
theorem defers_run_once {m : Sem A C W D} {p d a b t o d'} (h : Path m (begin_ p d) a b t)
    (e : srcNext m t = .ends o d') : a = b := by
  have := path_pending h
  have k : t.k = .stop := by
    obtain ⟨f, k, d1, h'⟩ := t
    cases f with
    | run s =>
      cases s <;> simp [srcNext] at e
      split at e <;> cases e
    | exit x => simp only [srcNext] at e; cases k <;> simp only [srcExit] at e <;> (try split at e) <;> cases e; rfl
  rw [k] at this
  simpa [begin_, pending] using this

/-- After a request to stop, a machine waits only inside a deferred statement. -/
theorem stop_waits_in_cleanup_only {m : Sem A C W D} {code} {t : Mach D} {w d r}
    (h : t.halt = true) (e : machNext m code t = .waits w d r) :
    ∃ next, code[t.pc]? = some (.wait w next none) := by
  unfold machNext at e
  split at e <;> first | cases e | skip
  · rename_i h'; exact ⟨_, h'⟩
  · simp [h] at e

/-- A stop that comes during a wait ends that wait with the stop's error. -/
theorem stop_cuts {m : Sem A C W D} {code} {t : Mach D} {w next cut a} (h : t.halt = false)
    (e : code[t.pc]? = some (.wait w next (some cut))) :
    ∃ r, machNext m code t = .waits w t.d r ∧ r a true = ⟨cut, m.stopped a, true⟩ := by
  exact ⟨_, by simp only [machNext, e, h]; rfl, rfl⟩

end Oruga
#print axioms Oruga.defers_run_once
#print axioms Oruga.stop_waits_in_cleanup_only
