# oruga

oruga turns a Zig function that waits into a state machine. The function reads from top to bottom.
The machine needs no fiber and no stack of its own, and it allocates nothing.

**This is a prototype.** No release exists, and each name can change.

```zig
pub fn greet(db: *Database, id: u32) ![]const u8 {
    const session = try await(db.open());
    defer await(session.close());
    const row = try await(session.find(id));
    return row.name;
}
```

The generator copies code without an `await` as written. It splits the rest at each `await`. A local
that lives across a wait becomes a field of the machine's frame, and Zig works out its type.

## A thing to wait for

It is a struct with three declarations. A generated machine has them too, so one can wait for
another.

| Name | Meaning |
| --- | --- |
| `WaitResult` | the type that the wait gives |
| `wait_poll(*Self) ?WaitResult` | null until the result is there; the first call starts the work |
| `wait_stop(*Self) void` | asks the work to end early; polls go on until it has ended |

A stop ends a machine at its current wait with `error.Stopped`. Its `defer` and `errdefer`
statements then run, and they can wait too.

## What is proved

`proofs/` holds Lean 4 proofs with no `sorry`. They cover handlers of every size:

- `same_behaviour`: the machine waits for the same things as the handler, in the same order, with
  the same data, and ends the same way. This holds for each answer and each stop.
- `never_stuck`: each jump of a machine has a target.
- `defers_run_once`: each `defer` that a handler met ran once when the handler ends.
- `stop_waits_in_cleanup_only`: after a stop, only a deferred statement waits.
- `no_lost_wake` and `late_wake_is_ignored`: the rules of a host that names each waiting request
  by a slot and a generation. They assume that a generation does not repeat.

The proofs are about `lower` in `proofs/Oruga/Lower.lean`. `src/generator/lower.zig` repeats it, and
a test compares the two on many small handlers. The code that reads Zig text and writes it is
not proved. Three checks cover it:

- The generator reads each file that it wrote with Zig's own parser, and compares where each arm
  goes with the machine that `lower` made. A difference fails your build.
- `zig build test` writes 60 random handlers. It runs each one and its machine from the same start,
  with failures and with a stop at each poll, and compares what they did. `-Dseed=<n>` writes
  others.
- `test/` does the same for handlers written by hand, and holds one handler for each refusal.

## Build

```sh
zig build test lint
cd proofs && lake build
```

To compare the Zig and the Lean `lower` on the full set of 185,928 handlers:

```sh
(cd proofs && lake env lean --run Vectors.lean full) > /tmp/vectors.txt
zig build test -Dvectors=/tmp/vectors.txt
```

## Not done

- One statement holds one wait, and the wait must be what runs first in it. The generator refuses
  the others and says what to change.
- `errdefer` with a capture, blocks with a label, and loops with `else` are refused.
- Compile errors in a generated file do not name the source line.
