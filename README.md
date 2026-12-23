# Oruga

[![CI](https://github.com/c4milo/oruga/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/c4milo/oruga/actions/workflows/ci.yml?query=branch%3Amain)
[![Release](https://img.shields.io/github/v/release/c4milo/oruga)](https://github.com/c4milo/oruga/releases/latest)
[![Zig 0.16.0](https://img.shields.io/badge/zig-0.16.0-f7a41d.svg)](https://ziglang.org/download/)
[![Proofs: Lean 4](https://img.shields.io/badge/proofs-Lean%204-5c4ee5.svg)](#how-it-is-checked)
[![License: Apache 2.0](https://img.shields.io/badge/license-Apache%202.0-blue.svg)](LICENSE)

Oruga lets a Zig function wait for something, such as a database, without holding up its thread. You
write a normal function and mark each wait with `await`:

```zig
pub fn greet(db: *Database, id: u32) ![]const u8 {
    const session = try await(db.open());
    defer await(session.close());
    const row = try await(session.find(id));
    return row.name;
}
```

At each `await`, the function saves its place and gives the thread back. When the answer arrives, it
goes on from that place. In between, the same thread does other work.

> [!WARNING]
> Oruga is a prototype. Until 1.0, a minor version can change each name.

The name is Spanish for a caterpillar, which moves one segment at a time.

## The problem

Think of a server that answers many requests at once. To answer one, it asks a database and waits for a
few milliseconds. There are two common ways to write that wait:

- **Give each request its own thread.** The code is simple, but thousands of threads that only wait cost
  memory and time.
- **Use an event loop.** One thread runs a loop, and the loop starts a piece of work each time that an
  answer arrives. This handles many requests at a low cost. But a function cannot stop in the middle, so
  you cut it into pieces by hand and keep its variables yourself.

Oruga is for the second way. You write the whole function, and Oruga cuts it into pieces when your
program builds.

## Why Oruga

- **Your code reads from top to bottom.** `try`, `defer`, `errdefer`, loops and `switch` work as usual,
  also when there is an `await` inside.
- **A call that waits is small.** It is a struct with the variables that it needs later. It holds no
  thread, and Oruga allocates no memory for it.
- **It works with any event loop.** Oruga opens no socket and starts no thread. Your loop decides when a
  function goes on.
- **The way it cuts a function is proved.** Lean, a proof checker, confirms that the pieces do the same
  as the function. [How it is checked](#how-it-is-checked) says what the proofs leave out.
- **You can read the result.** Oruga writes plain Zig.

## Try it

You need git and Zig 0.16.0. [examples/greet/](examples/greet) runs the function above three times on
one thread, with a small database in memory:

```sh
git clone https://github.com/c4milo/oruga
cd oruga/examples/greet
zig build run
```

It prints:

```text
tick 0: call 0 waits
tick 0: call 1 waits
tick 0: call 2 waits
tick 1: call 0 waits
tick 1: call 1 waits
tick 1: call 2 waits
tick 2: call 0 waits
tick 2: call 1 waits
tick 2: call 2 waits
tick 3: call 0 returned Ada
tick 3: call 1 returned Grace
tick 3: call 2 failed with NotFound
```

A tick is one turn of the loop. No call holds the thread while it waits, so the three take turns.

## Install

Add Oruga to your `build.zig.zon`:

```sh
zig fetch --save git+https://github.com/c4milo/oruga#v0.1.1
```

Put the functions that use `await` in a file of their own, such as `src/greet.zig`. In `build.zig`, give
that file to Oruga, and make a module of the file that it writes. `b` and `exe` are the names that
`zig init` gives:

```zig
const oruga_build = @import("oruga"); // at the top of build.zig

// The generator runs on the machine that builds, so it takes the target of the host.
const oruga = b.dependency("oruga", .{ .target = b.graph.host });
const greet = b.createModule(.{
    .root_source_file = oruga_build.generate(b, oruga, b.path("src/greet.zig")),
});
greet.addImport("oruga", oruga.module("oruga"));
exe.root_module.addImport("greet", greet);
```

The generated file is in Zig's cache, so it cannot import your other files by path. Give it each one as a
module, with `addImport`.

## Write a function that waits

Import `await`, and call it on [a thing to wait for](#make-a-thing-to-wait-for). It gives the
result of the wait. Zig 0.16 has no keyword `await`, so this is a normal import:

```zig
const await = @import("oruga").await;
```

The function must be able to return an error, as `!T` says, because your program can stop it early with
`error.Stopped`. Oruga leaves a function with no `await` as you wrote it.

An `await` can be anywhere in a statement. What runs before it still runs first, and Oruga keeps the
values for after the wait:

```zig
const total = price(id) + try await(db.count(id)) * try await(db.rate(id));
```

One such function can wait for another: `try await(greet(db, id))`.

## Run it

Oruga changes what a call of the function does. `greet(&db, 7)` runs nothing yet. It gives a struct that
holds the arguments and the place where the function is. Your loop then calls `wait_poll` until it gives
a result:

```zig
var call = greet(&db, 7);

// When you start it, and each time that an answer for it arrives:
if (call.wait_poll()) |result| {
    const name = try result;
    // The function has ended.
}
```

- **Call `wait_poll` once to start it,** and then each time that something it waits for is ready. A call
  that comes too early gives null and does no harm.
- **Do not move the struct after the first `wait_poll`.** Its fields can point to each other.
- **To end it early, call `wait_stop`,** and then `wait_poll` until it gives a result. The function leaves at
  its current `await` with `error.Stopped`. A `catch` on that `await` does not see the error, but each
  `defer` and `errdefer` still runs, and can wait too.
- **Do not drop a struct whose function has not ended.** Stop it first. If you do not, its `defer` statements
  never run.

[connect-zig](https://github.com/c4milo/connect-zig), a library for servers, does all of this for
you. Its [waiting example](https://github.com/c4milo/connect-zig/tree/main/examples/waiting) is a
whole server.

## Make a thing to wait for

`await` takes a struct with these three public declarations:

| Declaration | What it does |
| --- | --- |
| `WaitResult` | The type that the `await` gives |
| `wait_poll(*Self) ?WaitResult` | Gives null until the result is there. The first call starts the work |
| `wait_stop(*Self) void` | Asks the work to end early. The calls of `wait_poll` go on until it has ended |

A function that Oruga generated gives a struct with the same three. The example has one written by
hand, in [database.zig](examples/greet/src/database.zig).

## How it works

Oruga runs when your program builds. It cuts your function at each `await`, and gives each piece a
number. These numbered pieces are called states. A variable that is needed after an `await` becomes a
field of the struct, so that it is still there when the function goes on.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/how-it-works-dark.png">
  <img src="docs/how-it-works-light.png" width="760" alt="When your program builds, Oruga turns your function into a struct with one numbered state for each step. When it runs, your event loop calls wait_poll on a paused call, and gets null or the result.">
</picture>

The line `const row = try await(session.find(id));` becomes three states, in one
`switch`. `f` is the struct. The names are shorter here, and the checks for a stop are left out:

```zig
6 => { // Start the query.
    f.query = f.session.find(f.id);
    continue :state 7;
},
7 => { // Wait: save the place and give the thread back.
    f.answer = f.query.wait_poll() orelse {
        f.state = 7;
        return null;
    };
    continue :state 8;
},
8 => { // Take the row, or go to the state that runs the `defer`.
    f.row = f.answer catch |err| {
        f.result = err;
        continue :state 10;
    };
    continue :state 9;
},
```

## Limits

Oruga refuses what it cannot translate, and the message says what to write in its place. Today it
refuses:

- an `await` inside an `inline` loop, or inside a `switch` with a label;
- a capture by pointer, as in `if (x) |*y|`, around an `await`;
- several names at once, as in `const a, const b = f();`;
- a parameter that is `anytype` or `comptime`.

Two more limits:

- Zig finds some mistakes, such as a wrong type, only in the generated file. The error then starts
  with a line of that file. The line that Zig prints under it ends with the line of your source, as
  `// src/greet.zig:7`.
- Oruga wakes nothing. When an answer arrives, your loop must know which call it is for.

## When to choose something else

- **A thread for each request is fine for you.** Then use calls that block, and you need no Oruga.
- **You have one or two simple waits.** The pieces that you write by hand are short, and they add no
  dependency.
- **You need a stable API today.** Names can change until 1.0.

## How it is checked

[proofs/](proofs) holds the proofs, written in [Lean 4](https://lean-lang.org). They have no gaps (`sorry`), and
they cover functions of every size:

| Theorem | What it says |
| --- | --- |
| `same_behaviour` | The states wait for the same things as the function, in the same order and with the same data, and end the same way. This holds for each answer and each stop |
| `never_stuck` | Each jump goes to a state that exists |
| `defers_run_once` | When the function ends, each `defer` that it reached ran once |
| `stop_waits_in_cleanup_only` | After a stop, only a `defer` or an `errdefer` waits |
| `no_lost_wake`, `late_wake_is_ignored` | A loop can name each waiting call by its place in a table and a count of the uses of that place. Then it loses no answer and ignores a late one, if no count repeats |

> [!IMPORTANT]
> The proofs cover the step that turns a function into states, as
> [Lower.lean](proofs/Oruga/Lower.lean) defines it. They do not cover the code that reads and writes
> Zig text.

Tests cover the rest:

- **The Zig code repeats the Lean definition.** CI compares the two on 185,928 small functions.
- **Each build checks its own output.** Oruga reads back the file that it wrote, and stops your build
  when a state goes to the wrong place.
- **Random functions run beside their originals.** `zig build test` writes 60 of them, runs both with
  failures and with a stop at each step, and compares what they did. CI uses a new seed on each run.

## Contributing

Bug reports and pull requests are welcome. [CONTRIBUTING.md](CONTRIBUTING.md) says how to check a change
and where things are. Report a security bug in private, as [SECURITY.md](SECURITY.md) describes.

## License

Apache 2.0. See [LICENSE](LICENSE).
