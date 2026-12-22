import Oruga.Lower
/-! # The proof that the machine does what the handler means -/
namespace Oruga
variable {A C W D : Type}

/-- `code` holds the arms `is` from arm `at_` on. -/
def Has (code : List (Instr A C W)) (at_ : Label) (is : List (Instr A C W)) : Prop :=
  ∀ i, i < is.length → code[at_ + i]? = is[i]?

theorem Has.left {code : List (Instr A C W)} {a xs ys} (h : Has code a (xs ++ ys)) : Has code a xs := by
  intro i hi
  rw [h i (by simp; omega), List.getElem?_append_left hi]

theorem Has.right {code : List (Instr A C W)} {a xs ys} (h : Has code a (xs ++ ys)) :
    Has code (a + xs.length) ys := by
  intro i hi
  have := h (xs.length + i) (by simp; omega)
  rw [Nat.add_assoc, this, List.getElem?_append_right (by omega)]
  congr 1; omega

theorem Has.head {code : List (Instr A C W)} {a x xs} (h : Has code a (x :: xs)) : code[a]? = some x := by
  simpa using h 0 (by simp)

theorem Has.tail {code : List (Instr A C W)} {a x xs} (h : Has code a (x :: xs)) : Has code (a + 1) xs := by
  have := Has.right (xs := [x]) (ys := xs) h
  simpa using this

theorem flatten_const {n : Nat} (ls : List (List (Instr A C W))) (h : ∀ l ∈ ls, l.length = n) :
    ls.flatten.length = ls.length * n := by
  induction ls with
  | nil => simp
  | cons a t ih =>
    simp only [List.flatten_cons, List.length_append, List.length_cons]
    rw [ih fun l m => h l (List.mem_cons_of_mem _ m), h a List.mem_cons_self, Nat.succ_mul]
    omega

theorem length_lower (s : Stmt A C W) : ∀ cl env a, (lower cl env a s).length = size cl s := by
  induction s with
  | skip | act | wait => intros; simp [lower, size]
  | seq s t hs ht => intros; simp [lower, size, hs, ht]
  | ite c s t hs ht => intros; simp [lower, size, hs, ht]; omega
  | loop b p hb hp => intros; simp [lower, size, hb, hp]
  | scope e d r hd hr =>
    intro cl env a
    simp only [lower, size, List.length_append, hr]
    rw [flatten_const (n := size true d)]
    · simp
    · intro l hl
      obtain ⟨i, hi, rfl⟩ := List.mem_mapIdx.mp hl
      exact hd ..

theorem Has.flat {code : List (Instr A C W)} {n : Nat} (ls : List (List (Instr A C W)))
    (h : ∀ l ∈ ls, l.length = n) : ∀ a, Has code a ls.flatten → ∀ i (hi : i < ls.length),
      Has code (a + i * n) ls[i] := by
  induction ls with
  | nil => intro a _ i hi; simp at hi
  | cons l t ih =>
    intro a H i hi
    rw [List.flatten_cons] at H
    cases i with
    | zero => simpa using H.left
    | succ j =>
      have hl := h l List.mem_cons_self
      have := ih (fun l m => h l (List.mem_cons_of_mem _ m)) _ H.right j (by simpa using hi)
      rw [hl] at this
      simp only [List.getElem_cons_succ]
      have e : a + (j + 1) * n = a + n + j * n := by rw [Nat.succ_mul, Nat.add_right_comm, Nat.add_assoc]
      rwa [e]

/-! ## The relation -/

/-- Arm `l` starts the arms of `s`, and each exit of `s` goes to an arm that `G` accepts. -/
def At (code : List (Instr A C W)) (cl : Bool) (G : Exit → Label → Prop) (s : Stmt A C W) (l : Label) :
    Prop :=
  ∃ env, Has code l (lower cl env l s) ∧ ∀ x ∈ exits cl s, G x (env x)

def loopTo (code : List (Instr A C W)) (cl : Bool) (G : Exit → Label → Prop) (s : Stmt A C W) :
    Exit → Label → Prop :=
  fun x l => if goesOn x then At code cl G s l else G (leaveLoop x) l

/-- Arm `l` is right for the exit `x` with `k` left to do. -/
def Good (code : List (Instr A C W)) : Kont A C W → Exit → Label → Prop
  | .stop => fun x l => code[l]? = some (.done (outcome x))
  | .seq t k => fun x l =>
    if x = .next then At code (cleanup k) (Good code k) t l else Good code k x l
  | .body b p k => fun x l =>
    if goesOn x then At code (cleanup k) (loopTo code (cleanup k) (Good code k) (.loop b p)) p l
    else Good code k (leaveLoop x) l
  | .post b p k => loopTo code (cleanup k) (Good code k) (.loop b p)
  | .scope e d k => fun x l =>
    if runs e x then At code true (fun _ l => Good code k x l) d l else Good code k x l
  | .after x k => fun _ l => Good code k x l

structure Rel (code : List (Instr A C W)) (s : Src A C W D) (t : Mach D) : Prop where
  d : s.d = t.d
  halt : s.halt = t.halt
  at_ : match s.f with
    | .run p => At code (cleanup s.k) (Good code s.k) p t.pc
    | .exit x => Good code s.k x t.pc

/-! ## What the exits are -/

theorem mem_union {x : Exit} {xs ys} : x ∈ union xs ys ↔ x ∈ xs ∨ x ∈ ys := by
  simp [union]; grind

theorem at_seq {code : List (Instr A C W)} {k s t l} (h : At code (cleanup k) (Good code k) (.seq s t) l) :
    At code (cleanup k) (Good code (.seq t k)) s l := by
  obtain ⟨env, H, G⟩ := h
  simp only [lower] at H
  refine ⟨_, H.left, fun x hx => ?_⟩
  have R := H.right
  rw [length_lower] at R
  simp only [Good]
  by_cases hn : x = .next
  · simp only [hn, ite_true]
    exact ⟨env, R, fun y hy => G y (by simp [exits, mem_union, hy])⟩
  · simp only [hn, ite_false, Bool.false_eq_true]
    exact G x (by simp [exits, mem_union, hx, hn])

theorem at_ite {code : List (Instr A C W)} {cl G c s t l} (h : At code cl G (.ite c s t) l) :
    ∃ yes no, code[l]? = some (.branch c yes no) ∧ At code cl G s yes ∧ At code cl G t no := by
  obtain ⟨env, H, E⟩ := h
  simp only [lower] at H
  have R := H.tail.right
  rw [length_lower] at R
  exact ⟨_, _, H.head, ⟨env, H.tail.left, fun x hx => E x (by simp [exits, mem_union, hx])⟩,
    ⟨env, R, fun x hx => E x (by simp [exits, mem_union, hx])⟩⟩

theorem leave_mem {b p : Stmt A C W} {cl x} (h : x ∈ exits cl b ∨ x ∈ exits cl p)
    (n : goesOn x = false) : leaveLoop x ∈ exits cl (.loop b p) := by
  simp only [exits, mem_union, List.mem_map, List.mem_filter]
  exact Or.inr ⟨x, ⟨h, by simp [n]⟩, rfl⟩

theorem at_loop {code : List (Instr A C W)} {k b p l}
    (h : At code (cleanup k) (Good code k) (.loop b p) l) :
    At code (cleanup k) (Good code (.body b p k)) b l := by
  have whole := h
  obtain ⟨env, H, G⟩ := h
  simp only [lower] at H
  have R := H.right
  rw [length_lower] at R
  refine ⟨_, H.left, fun x hx => ?_⟩
  simp only [Good, inLoop, loopTo]
  by_cases hn : goesOn x
  · simp only [hn, ite_true]
    refine ⟨_, R, fun y hy => ?_⟩
    simp only [inLoop, loopTo]
    by_cases hy' : goesOn y
    · simpa only [hy', ite_true] using whole
    · simp only [hy', Bool.false_eq_true, ite_false]
      exact G _ (leave_mem (Or.inr hy) (by simpa using hy'))
  · simp only [hn, Bool.false_eq_true, ite_false]
    exact G _ (leave_mem (Or.inl hx) (by simpa using hn))

theorem at_scope {code : List (Instr A C W)} {k e d r l}
    (h : At code (cleanup k) (Good code k) (.scope e d r) l) :
    At code (cleanup k) (Good code (.scope e d k)) r l := by
  obtain ⟨env, H, G⟩ := h
  simp only [lower] at H
  have R := H.right
  rw [length_lower] at R
  refine ⟨_, H.left, fun x hx => ?_⟩
  simp only [Good]
  by_cases hr : runs e x
  · simp only [hr, ite_true]
    have mem : x ∈ copies (cleanup k) e r := by simp [copies, hx, hr]
    have lt := List.idxOf_lt_length_iff.mpr mem
    have := Has.flat (n := size true d) _ (by
      intro l hl
      obtain ⟨i, hi, rfl⟩ := List.mem_mapIdx.mp hl
      exact length_lower ..) _ R ((copies (cleanup k) e r).idxOf x) (by simpa using lt)
    simp only [List.getElem_mapIdx, List.getElem_idxOf] at this
    exact ⟨_, this, fun _ _ => G x hx⟩
  · simp only [hr, Bool.false_eq_true, ite_false]
    exact G x hx

/-! ## One step -/

/-- A bound on the source steps that the machine takes no step for. -/
def ssize : Stmt A C W → Nat
  | .skip | .act .. | .wait _ => 1
  | .seq s t | .ite _ s t | .loop s t | .scope _ s t => 1 + ssize s + ssize t

def ksize : Kont A C W → Nat
  | .stop => 1
  | .seq t k => 1 + ssize t + ksize k
  | .body b p k | .post b p k => 3 + ssize b + ssize p + ksize k
  | .scope _ d k => 2 + ssize d + ksize k
  | .after _ k => 1 + ksize k

def meas (c : Src A C W D) : Nat :=
  match c.f with
  | .run s => ssize s
  | .exit _ => ksize c.k

/-- How a source step and the machine agree. -/
def Agree (m : Sem A C W D) (code : List (Instr A C W)) (s : Src A C W D) (t : Mach D) : Prop :=
  match srcNext m s with
  | .tau s' => (Rel code s' t ∧ meas s' < meas s) ∨ ∃ t', machNext m code t = .tau t' ∧ Rel code s' t'
  | .waits w d r => ∃ r', machNext m code t = .waits w d r' ∧ ∀ a b, Rel code (r a b) (r' a b)
  | .ends o d => machNext m code t = .ends o d
  | .stuck => False

theorem agree_exit (m : Sem A C W D) (code : List (Instr A C W)) {x k d h t}
    (R : Rel code ⟨.exit x, k, d, h⟩ t) : Agree m code ⟨.exit x, k, d, h⟩ t := by
  obtain ⟨rfl, rfl, g⟩ := R
  simp only at g
  unfold Agree
  simp only [srcNext]
  cases k with
  | stop => simp only [srcExit, Good] at *; simp [machNext, g]
  | seq q k =>
    simp only [srcExit, Good] at *
    by_cases hx : x = .next <;> simp only [hx, Bool.false_eq_true, ite_true, ite_false] at g ⊢
    · exact Or.inl ⟨⟨rfl, rfl, g⟩, by simp only [meas, ksize]; omega⟩
    · exact Or.inl ⟨⟨rfl, rfl, g⟩, by simp only [meas, ksize]; omega⟩
  | body b p k =>
    simp only [srcExit, Good, loopTo] at *
    by_cases hx : goesOn x <;> simp only [hx, Bool.false_eq_true, ite_true, ite_false] at g ⊢
    · exact Or.inl ⟨⟨rfl, rfl, g⟩, by simp only [meas, ksize]; omega⟩
    · exact Or.inl ⟨⟨rfl, rfl, g⟩, by simp only [meas, ksize]; omega⟩
  | post b p k =>
    simp only [srcExit, Good, loopTo] at *
    by_cases hx : goesOn x <;> simp only [hx, Bool.false_eq_true, ite_true, ite_false] at g ⊢
    · exact Or.inl ⟨⟨rfl, rfl, g⟩, by simp only [meas, ksize, ssize]; omega⟩
    · exact Or.inl ⟨⟨rfl, rfl, g⟩, by simp only [meas, ksize]; omega⟩
  | scope e s k =>
    simp only [srcExit, Good] at *
    by_cases hx : runs e x <;> simp only [hx, Bool.false_eq_true, ite_true, ite_false] at g ⊢
    · exact Or.inl ⟨⟨rfl, rfl, g⟩, by simp only [meas, ksize]; omega⟩
    · exact Or.inl ⟨⟨rfl, rfl, g⟩, by simp only [meas, ksize]; omega⟩
  | after y k =>
    simp only [srcExit, Good] at *
    exact Or.inl ⟨⟨rfl, rfl, g⟩, by simp only [meas, ksize]; omega⟩

theorem actIn_mem (m : Sem A C W D) (a : A) (x : Exit) (xs : List Exit) (d : D) :
    (m.actIn a x xs d).1 ∈ x :: xs := by
  simp only [Sem.actIn]; split <;> simp_all

theorem agree_run (m : Sem A C W D) (code : List (Instr A C W)) {s k d h t}
    (R : Rel code ⟨.run s, k, d, h⟩ t) : Agree m code ⟨.run s, k, d, h⟩ t := by
  obtain ⟨rfl, rfl, g⟩ := R
  simp only at g
  unfold Agree
  cases s with
  | skip =>
    obtain ⟨env, H, G⟩ := g
    refine Or.inr ⟨_, by simp only [machNext, H.head]; rfl, ?_⟩
    refine ⟨rfl, rfl, ?_⟩
    exact G .next (by simp [exits])
  | act a x xs =>
    obtain ⟨env, H, G⟩ := g
    refine Or.inr ⟨_, by simp only [machNext, H.head]; rfl, ?_⟩
    refine ⟨rfl, rfl, ?_⟩
    have := actIn_mem m a x xs t.d
    exact G _ (by simpa [exits, mem_union] using this)
  | seq s q => exact Or.inl ⟨⟨rfl, rfl, at_seq g⟩, by simp only [meas, ssize]; omega⟩
  | loop b p => exact Or.inl ⟨⟨rfl, rfl, at_loop g⟩, by simp only [meas, ssize]; omega⟩
  | scope e s r => exact Or.inl ⟨⟨rfl, rfl, at_scope g⟩, by simp only [meas, ssize]; omega⟩
  | ite c s q =>
    obtain ⟨yes, no, H, S, T⟩ := at_ite g
    refine Or.inr ⟨_, by simp only [machNext, H]; rfl, ?_⟩
    refine ⟨rfl, rfl, ?_⟩
    simp only
    split
    · exact S
    · exact T
  | wait w =>
    obtain ⟨env, H, G⟩ := g
    have H := H.head
    simp only [srcNext]
    cases hc : cleanup k with
    | true =>
      simp only [hc, ite_true] at H
      simp only [Bool.not_true, Bool.and_false, Bool.false_eq_true, ite_false, Bool.false_eq_true]
      refine ⟨_, by simp only [machNext, H]; rfl, fun a b => ⟨rfl, rfl, ?_⟩⟩
      exact G .next (by simp [exits, hc])
    | false =>
      simp only [hc] at H
      cases ht : t.halt with
      | true =>
        simp only [Bool.not_false, Bool.and_self, ite_true]
        refine Or.inr ⟨_, by simp only [machNext, H, ht]; rfl, ?_⟩
        refine ⟨rfl, by simp [ht], ?_⟩
        exact G (.ret true) (by simp [exits, hc])
      | false =>
        simp only [Bool.not_false, Bool.and_true, Bool.false_or, Bool.false_eq_true, ite_false, Bool.false_eq_true]
        refine ⟨_, by simp only [machNext, H, ht]; rfl, fun a b => ?_⟩
        cases b with
        | true => exact ⟨rfl, rfl, G (.ret true) (by simp [exits, hc])⟩
        | false => exact ⟨rfl, rfl, G .next (by simp [exits, hc])⟩

theorem agree (m : Sem A C W D) (code : List (Instr A C W)) {s : Src A C W D} {t}
    (R : Rel code s t) : Agree m code s t := by
  obtain ⟨f, k, d, h⟩ := s
  cases f with
  | run s => exact agree_run m code R
  | exit x => exact agree_exit m code R

theorem rel_start (s : Stmt A C W) (d : D) : Rel (compile s) (begin_ s d) (start d) := by
  refine ⟨rfl, rfl, ?_⟩
  refine ⟨_, Has.tail (Has.tail (Has.tail (a := 0) (fun i _ => by rw [Nat.zero_add]; rfl))), ?_⟩
  intro x _
  cases x with
  | ret e => cases e <;> rfl
  | _ => rfl

/-! ## The same behaviour -/

/-- What someone outside sees next. -/
inductive Seen (W D S : Type)
  | waits (w : W) (d : D) (resume : D → Bool → S)
  | ends (o : Outcome) (d : D)

/-- The machine or handler `next`, from `s`, works and then shows `r`. -/
inductive Shows {W D S : Type} (next : S → Next W D S) : S → Seen W D S → Prop
  | tau {s s' r} : next s = .tau s' → Shows next s' r → Shows next s r
  | waits {s w d r} : next s = .waits w d r → Shows next s (.waits w d r)
  | ends {s o d} : next s = .ends o d → Shows next s (.ends o d)

/-- What a run gives for a list of answers: each wait with its data, and the end if it comes. -/
inductive Run {W D S : Type} (next : S → Next W D S) :
    S → List (D × Bool) → List (W × D) → Option (Outcome × D) → Prop
  | pause {s} : Run next s [] [] none
  | ends {s o d} : Shows next s (.ends o d) → Run next s [] [] (some (o, d))
  | waits {s w d r a b as ws e} : Shows next s (.waits w d r) → Run next (r a b) as ws e →
      Run next s ((a, b) :: as) ((w, d) :: ws) e

def SeenRel (code : List (Instr A C W)) : Seen W D (Src A C W D) → Seen W D (Mach D) → Prop
  | .waits w d r, .waits w' d' r' => w = w' ∧ d = d' ∧ ∀ a b, Rel code (r a b) (r' a b)
  | .ends o d, .ends o' d' => o = o' ∧ d = d'
  | _, _ => False

theorem shows_forward (m : Sem A C W D) (code) {s : Src A C W D} {r} (H : Shows (srcNext m) s r) :
    ∀ t, Rel code s t → ∃ r', Shows (machNext m code) t r' ∧ SeenRel code r r' := by
  induction H with
  | tau e _ ih =>
    intro t R
    have := agree m code R
    simp only [Agree, e] at this
    rcases this with ⟨R', _⟩ | ⟨t', e', R'⟩
    · exact ih t R'
    · obtain ⟨r', S, Q⟩ := ih t' R'
      exact ⟨r', .tau e' S, Q⟩
  | waits e =>
    intro t R
    have := agree m code R
    simp only [Agree, e] at this
    obtain ⟨r', e', R'⟩ := this
    exact ⟨_, .waits e', rfl, rfl, R'⟩
  | ends e =>
    intro t R
    have := agree m code R
    simp only [Agree, e] at this
    exact ⟨_, .ends this, rfl, rfl⟩

theorem shows_backward (m : Sem A C W D) (code) {t : Mach D} {r'} (H : Shows (machNext m code) t r') :
    ∀ s : Src A C W D, Rel code s t → ∃ r, Shows (srcNext m) s r ∧ SeenRel code r r' := by
  induction H with
  | @tau t t' r' e _ ih =>
    suffices ∀ n, ∀ s : Src A C W D, meas s = n → Rel code s t →
        ∃ r, Shows (srcNext m) s r ∧ SeenRel code r r' from fun s => this _ s rfl
    intro n
    induction n using Nat.strongRecOn with
    | _ n IH =>
      intro s hn R
      have := agree m code R
      unfold Agree at this
      split at this
      · rename_i s' es
        rcases this with ⟨R', lt⟩ | ⟨u, e', R'⟩
        · obtain ⟨r, S, Q⟩ := IH _ (hn ▸ lt) s' rfl R'
          exact ⟨r, .tau es S, Q⟩
        · rw [e] at e'; cases e'
          obtain ⟨r, S, Q⟩ := ih s' R'
          exact ⟨r, .tau es S, Q⟩
      · obtain ⟨_, e', _⟩ := this; rw [e] at e'; cases e'
      · rw [e] at this; cases this
      · exact this.elim
  | @waits t w d r' e =>
    suffices ∀ n, ∀ s : Src A C W D, meas s = n → Rel code s t →
        ∃ r, Shows (srcNext m) s r ∧ SeenRel code r (.waits w d r') from fun s => this _ s rfl
    intro n
    induction n using Nat.strongRecOn with
    | _ n IH =>
      intro s hn R
      have := agree m code R
      unfold Agree at this
      split at this
      · rename_i s' es
        rcases this with ⟨R', lt⟩ | ⟨u, e', R'⟩
        · obtain ⟨r, S, Q⟩ := IH _ (hn ▸ lt) s' rfl R'
          exact ⟨r, .tau es S, Q⟩
        · rw [e] at e'; cases e'
      · rename_i es
        obtain ⟨_, e', Q⟩ := this; rw [e] at e'; cases e'
        exact ⟨_, .waits es, rfl, rfl, Q⟩
      · rw [e] at this; cases this
      · exact this.elim
  | @ends t o d e =>
    suffices ∀ n, ∀ s : Src A C W D, meas s = n → Rel code s t →
        ∃ r, Shows (srcNext m) s r ∧ SeenRel code r (.ends o d) from fun s => this _ s rfl
    intro n
    induction n using Nat.strongRecOn with
    | _ n IH =>
      intro s hn R
      have := agree m code R
      unfold Agree at this
      split at this
      · rename_i s' es
        rcases this with ⟨R', lt⟩ | ⟨u, e', R'⟩
        · obtain ⟨r, S, Q⟩ := IH _ (hn ▸ lt) s' rfl R'
          exact ⟨r, .tau es S, Q⟩
        · rw [e] at e'; cases e'
      · obtain ⟨_, e', _⟩ := this; rw [e] at e'; cases e'
      · rename_i es
        rw [e] at this; cases this
        exact ⟨_, .ends es, rfl, rfl⟩
      · exact this.elim

theorem run_forward (m : Sem A C W D) (code) {s : Src A C W D} {as ws e}
    (H : Run (srcNext m) s as ws e) : ∀ t, Rel code s t → Run (machNext m code) t as ws e := by
  induction H with
  | pause => intro t _; exact .pause
  | ends h =>
    intro t R
    obtain ⟨r', S, Q⟩ := shows_forward m code h t R
    cases r' with
    | waits => exact Q.elim
    | ends => obtain ⟨rfl, rfl⟩ := Q; exact .ends S
  | waits h _ ih =>
    intro t R
    obtain ⟨r', S, Q⟩ := shows_forward m code h t R
    cases r' with
    | ends => exact Q.elim
    | waits => obtain ⟨rfl, rfl, Q⟩ := Q; exact .waits S (ih _ (Q _ _))

theorem run_backward (m : Sem A C W D) (code) {t : Mach D} {as ws e}
    (H : Run (machNext m code) t as ws e) :
    ∀ s : Src A C W D, Rel code s t → Run (srcNext m) s as ws e := by
  induction H with
  | pause => intro t _; exact .pause
  | ends h =>
    intro s R
    obtain ⟨r, S, Q⟩ := shows_backward m code h s R
    cases r with
    | waits => exact Q.elim
    | ends => obtain ⟨rfl, rfl⟩ := Q; exact .ends S
  | waits h _ ih =>
    intro s R
    obtain ⟨r, S, Q⟩ := shows_backward m code h s R
    cases r with
    | ends => exact Q.elim
    | waits => obtain ⟨rfl, rfl, Q⟩ := Q; exact .waits S (ih _ (Q _ _))

/-- The machine and the handler do the same, for every answer and every request to stop. -/
theorem same_behaviour (m : Sem A C W D) (s : Stmt A C W) (d : D) (as ws e) :
    Run (machNext m (compile s)) (start d) as ws e ↔ Run (srcNext m) (begin_ s d) as ws e :=
  ⟨fun h => run_backward m _ h _ (rel_start s d), fun h => run_forward m _ h _ (rel_start s d)⟩

/-- No machine state that stands for a handler lacks its arm. -/
theorem never_stuck (m : Sem A C W D) (code) {s : Src A C W D} {t} (R : Rel code s t) :
    machNext m code t ≠ .stuck := by
  suffices ∀ n, ∀ s : Src A C W D, meas s = n → Rel code s t → machNext m code t ≠ .stuck from
    this _ s rfl R
  intro n
  induction n using Nat.strongRecOn with
  | _ n IH =>
    intro s hn R e
    have := agree m code R
    unfold Agree at this
    split at this
    · rcases this with ⟨R', lt⟩ | ⟨u, e', _⟩
      · exact IH _ (hn ▸ lt) _ rfl R' e
      · rw [e] at e'; cases e'
    · obtain ⟨_, e', _⟩ := this; rw [e] at e'; cases e'
    · rw [e] at this; cases this
    · exact this

end Oruga
#print axioms Oruga.same_behaviour
#print axioms Oruga.never_stuck
