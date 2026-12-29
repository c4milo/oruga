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
zig fetch --save git+https://github.com/c4milo/oruga#v0.2.1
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
  `defer` and `errdefer` still runs. Each one can wait too, but [not for a promise](#wait-for-several-calls-at-once).
- **Do not drop a struct whose function has not ended.** Stop it first. If you do not, its `defer` statements
  never run.

[connect-zig](https://github.com/c4milo/connect-zig), a library for servers, does all of this for
you. Its [waiting example](https://github.com/c4milo/connect-zig/tree/main/examples/waiting) is a
whole server.

## Wait for several calls at once

`all` runs several calls at the same time, and ends when each of them has ended. Here `create_all` creates a
list of nodes, and each `create` first waits for the nodes that its own node needs. `node.needs`
holds their positions in the list, and `nodes_max` is the most nodes that a list can have:

```zig
const oruga = @import("oruga");
const await = oruga.await;

pub fn create_all(db: *Database, nodes: []const Node) Error!void {
    var created: [nodes_max]oruga.Promise(Error!Id) = @splat(.{});
    var creates: [nodes_max]oruga.Call(create) = undefined;
    for (nodes, 0..) |node, i| creates[i] = create(db, node, &created);
    try await(oruga.all(creates[0..nodes.len], created[0..nodes.len]));
}

fn create(db: *Database, node: Node, created: []const oruga.Promise(Error!Id)) Error!Id {
    for (node.needs) |need| _ = try await(&created[need]);
    return try await(db.insert(node));
}
```

- **`Call(create)` is the type of a call of `create`.** You need it to keep the calls in an array.
  All the calls of one `all` have the same type: they are calls of one function, or values of
  [one type that you wrote](#make-a-thing-to-wait-for).
- **A `Promise` keeps the result of one call.** `all` takes two slices of the same length, and `created[i]`
  gets the result of `creates[i]`. The type names what the function returns, with its errors. For a function
  that returns `!Id`, it is `Promise(anyerror!Id)`. After the `all`, `try await(&created[i])` gives the value
  at once.
- **Use new promises for each `all`.** If a promise was used before, or the slices have different lengths, the
  program ends with a message.
- **Any number of functions can wait for a promise.** Each one gets the same value, or the same error. `all`
  polls its own calls again when a promise gets its result. Your loop must poll any other function that waits
  for it.
- **Wait for the promise itself, and not for a copy.** A copy that you make before the call ends never gets
  the result. `await(created[i])` without the `&` does not compile, but Zig cannot refuse the address of a
  copy. In `for (created) |promise|`, `promise` is a copy. Write `for (created) |*promise|` instead, or
  `for (&created) |*promise|` for an array. There `promise` is already an address, so write `await(promise)`.
- **An error does not stop the other calls.** When all have ended, `all` gives the error of the first call in the
  slice that failed. The order in which they failed does not matter.
- **A stop reaches each call that still runs.** A function that waits for a promise then leaves with
  `error.Stopped`, as at any other `await`. In a `defer`, the calls of an `all` run to their end.
- **A deadlock ends with `error.Deadlock`.** Calls that wait for each other's promises in a cycle can never go
  on. When no call that is left can go on, `all` stops them and gives this error, also when another call
  failed. The promises of the stopped calls give it too. A call that waits for something else, such as a
  database, runs to its end first. Put `Deadlock` in the error set of a function that waits for `all` or for a
  promise.
- **`all` also finds a deadlock between functions that your loop polls.** When each one waits for a promise
  that an `all` of another one runs, the last one that you poll gets the error. Then poll the others until
  each one ends. One poll of each may not be enough, because the error goes from one function to the next.
- **A wait for a promise that no `all` runs ends with `error.Deadlock` too.** The same is true for a copy that
  you make before the call ends. It is also true for a promise whose function returned an error before its
  `all`. In a call of an `all`, a `catch` on that wait does not see the error. There, the outermost `all`
  stops the call when no other call can go on, and gives the error itself. When two functions that your loop
  polls share a promise, the `all` that runs it must start first. If you poll the other function earlier, it
  can get this error.
- **`all` has no time limit.** It waits as long as one of its calls waits for something outside, such as a database.
  Give each of those calls its own limit, or call `wait_stop` when the time is over.
- **A `defer` or an `errdefer` cannot wait for a promise.** Zig refuses to compile it, also when the wait is in a
  function that the `defer` waits for. A stop does not end a wait there, so a cycle would never end.

When an answer arrives for one of the calls, poll the function that waits for `all`. Each poll of `all` polls
every call that has not ended. `all` allocates no memory, and calls that share promises must run on one
thread.

## Make a thing to wait for

`await` takes the address of a [promise](#wait-for-several-calls-at-once), or a struct or a union with these
four public declarations:

| Declaration | What it does |
| --- | --- |
| `WaitResult` | The type that the `await` gives |
| `wait_poll(*Self) ?WaitResult` | Gives null until the result is there. The first call starts the work. A call that comes too early changes nothing |
| `wait_stop(*Self) void` | Asks the work to end early. The calls of `wait_poll` go on until it has ended |
| `waits_for_promise: bool` | Says whether your type waits for a promise. Without it, a wait for your type in a `defer` or an `errdefer` does not compile, and neither does an `all` whose calls are of your type or wait for it |

The value of `waits_for_promise` depends on what your type does:

- **It runs no call and polls no promise:** write `pub const waits_for_promise = false;`.
- **It runs a call of type `T`:** write `pub const waits_for_promise = oruga.has_promise_wait(T);`. For calls of
  several types, join one `has_promise_wait` for each type with `or`. When the call can wait for your type again,
  Zig cannot compute the value. Write `true` or `false` yourself.
- **It polls a promise itself:** write `pub const waits_for_promise = true;`. Your type must also give
  `error.Stopped` after `wait_stop`, because the promise does not.

> [!WARNING]
> Zig cannot check the value. If your type says `false` and waits for a promise, a wait for it in a `defer`
> compiles, and `all` cannot find a deadlock through it.

When `waits_for_promise` is true, your type also needs `wait_blocked`, so that `all` can find a deadlock. Without
it, an `all` of such calls does not compile. Here, `call` is the field that holds the call that your type runs,
or the address of the promise:

```zig
pub fn wait_blocked(self: *const Self, group: *const oruga.Group) bool {
    return oruga.is_blocked(&self.call, group);
}
```

In `wait_poll`, do not poll a function that your type does not run.

In `wait_blocked`, give false while your type waits for anything else. If your type stops a promise wait by
itself, give false after the stop too.

A function that Oruga generated gives a struct with all of these declarations. The example has a type written
by hand that needs only the four in the table, in [database.zig](examples/greet/src/database.zig).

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
- a capture by pointer around an `await`, as in `if (x) |*y|`. A `for` can have one;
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
they cover functions of every size, and any number of calls in `all`:

| Theorem | What it says |
| --- | --- |
| `same_behaviour` | The states wait for the same things as the function, in the same order and with the same data, and end the same way. This holds for each answer and each stop |
| `never_stuck` | Each jump goes to a state that exists |
| `defers_run_once` | When the function ends, each `defer` that it reached ran once |
| `stop_waits_in_cleanup_only` | After a stop, only a `defer` or an `errdefer` waits |
| `passes_are_enough` | When `all` gives the thread back, no result that a promise has can let one of its calls go on. This holds if a poll that comes too early changes nothing |
| `result_never_changes` | A promise that has a result keeps it |
| `ended_or_deadlock_or_outside` | After a poll of `all`, each call has ended, there is a deadlock, or a call waits for something from outside this `all` |
| `deadlock_is_real` | In a deadlock, no poll and no answer from outside can change anything |
| `answers_are_bounded` | `all` takes only as many answers as its calls can take together |
| `ends_or_deadlock` | In whatever order the answers arrive, when no call waits for something outside any more, each call has ended, or there is a deadlock |
| `no_lost_wake`, `late_wake_is_ignored` | A loop can name each waiting call by its place in a table and a count of the uses of that place. Then it loses no answer and ignores a late one, if no count repeats |

Each theorem about `all` makes some of these assumptions, or none:

- A poll that comes too early changes nothing.
- A call that waits for a promise goes on exactly when the promise has its result.
- Each call takes a limited number of answers.

> [!IMPORTANT]
> The proofs cover the step that turns a function into states, as
> [Lower.lean](proofs/Oruga/Lower.lean) defines it. They also cover the way that `all` polls, as
> [All.lean](proofs/Oruga/All.lean) and [Deadlock.lean](proofs/Oruga/Deadlock.lean) define it. They do
> not cover the code that reads and writes Zig text, or how `all` finds a deadlock and stops its calls. They cover one
> `all`, and not an `all` inside another one or a deadlock between two of them.

Tests cover the rest:

- **The Zig code that turns a function into states repeats the Lean definition.** CI compares the two on
  185,928 small functions.
- **Each build checks its own output.** Oruga reads back the file that it wrote, and stops your build
  when a state goes to the wrong place.
- **Random functions run beside their originals.** `zig build test` writes 60 of them, runs both with
  failures and with a stop at each step, and compares what they did. CI uses a new seed on each run.
- **Random calls run through `all`, and some wait for the results of others.** The tests answer one call at a
  time, in a random order. After each answer, they check that exactly the calls that can go on have started. In
  half of these runs, calls can also wait for each other in a cycle.

## Contributing

Bug reports and pull requests are welcome. [CONTRIBUTING.md](CONTRIBUTING.md) says how to check a change
and where things are. Report a security bug in private, as [SECURITY.md](SECURITY.md) describes.

## License

Apache 2.0. See [LICENSE](LICENSE).
