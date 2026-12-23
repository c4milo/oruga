# oruga

[![CI](https://github.com/c4milo/oruga/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/c4milo/oruga/actions/workflows/ci.yml?query=branch%3Amain)
[![Zig 0.16.0](https://img.shields.io/badge/zig-0.16.0-f7a41d.svg)](https://ziglang.org/download/)
[![Proofs: Lean 4](https://img.shields.io/badge/proofs-Lean%204-5c4ee5.svg)](#how-it-is-checked)
[![License: Apache 2.0](https://img.shields.io/badge/license-Apache%202.0-blue.svg)](LICENSE)

oruga gives Zig programs that run an event loop an `await`. You write a handler that waits as a
normal function. At build time, oruga turns it into a struct that your loop can pause and resume.

```zig
pub fn greet(db: *Database, id: u32) ![]const u8 {
    const session = try await(db.open());
    defer await(session.close());
    const row = try await(session.find(id));
    return row.name;
}
```

At each `await`, the handler saves its place and gives the thread back. While it waits, the same
thread runs other handlers.

> [!WARNING]
> oruga is a prototype. It has no release, and each name can change. Pin a commit.

The name is Spanish for a caterpillar, which moves one segment at a time.

## Why oruga

- **Handlers read from top to bottom.** `try`, `defer`, `errdefer`, loops and `switch` work across an
  `await`. You write no callbacks and no states.
- **A paused handler is a small struct.** It has no stack and no thread, oruga allocates nothing for
  it, and the compiler knows its size.
- **It works with any event loop.** oruga opens no socket and starts no thread. Your loop decides when
  a handler runs.
- **The translation is proved.** Lean proofs show that the states do the same as the handler. The
  [checks](#how-it-is-checked) say what the proofs leave out.
- **You can read the result.** The generated file is plain Zig.

## Try it

You need git and Zig 0.16.0. [examples/greet/](examples/greet) runs three calls of the handler above on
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

No call holds the thread while it waits, so the three take turns.

## Install

Add oruga to your `build.zig.zon`:

```sh
zig fetch --save git+https://github.com/c4milo/oruga
```

Put your handlers in a file of their own. In `build.zig`, give that file to oruga, and make a module of
the file that it writes. `b` and `exe` are the names that `zig init` gives:

```zig
const oruga_build = @import("oruga"); // at the top of build.zig

// The generator runs on the machine that builds, so it takes the target of the host.
const oruga = b.dependency("oruga", .{ .target = b.graph.host });
const handlers = b.createModule(.{
    .root_source_file = oruga_build.generate(b, oruga, b.path("src/handlers.zig")),
});
handlers.addImport("oruga", oruga.module("oruga"));
exe.root_module.addImport("handlers", handlers);
```

The generated file is in Zig's cache, so it cannot import your other files by path. Give it each one as a
module, with `addImport`.

## Write a handler

Import `await`, and call it on [a thing to wait for](#make-a-thing-to-wait-for). It is a function and no
keyword of Zig, and it gives the result of the wait:

```zig
const await = @import("oruga").await;
```

A handler that waits returns an error union, because a stop ends it with `error.Stopped`. A function
with no `await` stays as you wrote it.

One handler can wait for another: `try await(greet(db, id))`.

## Run a handler

In the generated file, `greet(&db, 7)` runs nothing yet. It gives a struct that holds the arguments and
the place in the handler. Your loop then calls `wait_poll` until it gives a result:

```zig
var call = greet(&db, 7);

// On each wake of this call:
if (call.wait_poll()) |result| {
    const name = try result;
    // The handler has ended.
}
```

- **Poll once to start it,** and then each time that something it waits for is ready. A poll that comes
  too early gives null and does no harm.
- **Do not move the struct after the first poll.** Its fields can point to each other.
- **To end it early, call `wait_stop`,** and poll on until it gives a result. The handler leaves at its
  current `await` with `error.Stopped`. A `catch` on that `await` does not see the error, but each
  `defer` and `errdefer` still runs, and can wait too.
- **Do not drop a handler that has not ended.** Stop it first. If you do not, its `defer` statements
  never run.

[connect-zig](https://github.com/c4milo/connect-zig), an RPC library, does all of this for its
handlers. Its [waiting example](https://github.com/c4milo/connect-zig/tree/main/examples/waiting) is a
whole server.

## Make a thing to wait for

`await` takes a struct with these three public declarations:

| Declaration | What it does |
| --- | --- |
| `WaitResult` | The type that the `await` gives |
| `wait_poll(*Self) ?WaitResult` | Gives null until the result is there. The first call starts the work |
| `wait_stop(*Self) void` | Asks the work to end early. The polls go on until it has ended |

A generated handler has the same three. [database.zig](examples/greet/src/database.zig) of the example
shows one that you write yourself.

## How it works

oruga reads your handlers when your program builds, and cuts each one at its `await` calls. Each piece
becomes a numbered state of a `switch`. A local that lives across an `await` becomes a field of the
struct.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/how-it-works-dark.png">
  <img src="docs/how-it-works-light.png" width="760" alt="When your program builds, oruga turns your handler into a struct with one numbered state for each step. When it runs, your event loop calls wait_poll on a paused call, and gets null or the result.">
</picture>

The line `const row = try await(session.find(id));` becomes three states. Here they are with shorter
names, and without the checks for a stop:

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

oruga refuses what it cannot translate, and the message says what to write in its place. Today it
refuses:

- two `await` calls in one statement, or an `await` that is not what runs first in its statement;
- `errdefer` with a capture;
- an `await` inside a block with a label, or inside a loop with `else`;
- a parameter that is `anytype` or `comptime`.

Two more limits:

- A compile error in a generated file names a line of that file, and not of your source.
- oruga wakes nothing. Your loop must know which handler to poll when an answer arrives.

## When to choose something else

- **A thread for each call is fine for you.** Then use blocking calls, which need no generator.
- **You have one or two simple waits.** A state machine that you write by hand is short, and it adds no
  dependency.
- **You need a stable API today.** oruga has no release yet.

## How it is checked

[proofs/](proofs) holds Lean 4 proofs with no `sorry`. They cover handlers of every size:

| Theorem | What it says |
| --- | --- |
| `same_behaviour` | The states wait for the same things as the handler, in the same order and with the same data, and end the same way. This holds for each answer and each stop |
| `never_stuck` | Each jump goes to a state that exists |
| `defers_run_once` | When the handler ends, each `defer` that it reached ran once |
| `stop_waits_in_cleanup_only` | After a stop, only a `defer` or an `errdefer` waits |
| `no_lost_wake`, `late_wake_is_ignored` | A loop that names each waiting call by a slot and a generation loses no wake and ignores an old one, if no generation repeats |

> [!IMPORTANT]
> The proofs cover the step that turns a handler into states, as
> [Lower.lean](proofs/Oruga/Lower.lean) defines it. They do not cover the code that reads and writes
> Zig text.

Tests cover the rest:

- **The Zig code repeats the Lean definition.** CI compares the two on 185,928 small handlers.
- **Each build checks its own output.** oruga reads back the file that it wrote, and stops your build
  when a state goes to the wrong place.
- **Random handlers run beside their source.** `zig build test` writes 60 of them, runs both with
  failures and with a stop at each poll, and compares what they did. CI uses a new seed on each run.

## Contributing

Bug reports and pull requests are welcome. [CONTRIBUTING.md](CONTRIBUTING.md) says how to check a change
and where things are. Report a security bug in private, as [SECURITY.md](SECURITY.md) describes.

## License

Apache 2.0. See [LICENSE](LICENSE).
