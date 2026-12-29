# Contributing

Bug reports, questions and pull requests are welcome. A function that oruga should accept and does not
is a good first report: paste the smallest one into an issue.

## Before you write code

- **A small fix** needs no issue. Open the pull request.
- **A new shape of function, a change of a public name or a new dependency** needs an issue first.
- **A security bug** goes through the private route of [SECURITY.md](SECURITY.md), and never through an
  issue or a pull request.

## Check a change

You need Zig 0.16.0 and git. The first build fetches the other tools.

```sh
zig build test lint
```

Each change passes this before a commit. Some changes need one more command:

| You changed | Also run | It needs |
| --- | --- | --- |
| The generator | `zig build test -Dseed=<n>` with a few numbers, for other random functions | |
| The generator's output or the example | `zig build test` in `examples/greet/` | |
| The code that the generator writes | `zig build instructions` on x86-64 Linux with valgrind. After a change that must move a count, `zig build instructions-rewrite` | |
| `src/generator/lower.zig` or `proofs/` | The two commands below | Lean 4.34.0, from [elan](https://github.com/leanprover/elan) |

These compare the Zig and the Lean `lower` on 185,928 functions:

```sh
(cd proofs && lake build --wfail && lake env lean --run Vectors.lean full) > /tmp/vectors.txt
zig build test -Dvectors=/tmp/vectors.txt
```

CI runs all of these on each pull request.

## What a change needs

- **A test that fails without it.** For a function that oruga should accept, add it to
  [test/shapes.zig](test/shapes.zig), and compare it with its source in
  [test/shapes_test.zig](test/shapes_test.zig). For one that it should refuse, add it to
  [test/refused.zig](test/refused.zig), and its message to [build/error_tests.zig](build/error_tests.zig).
- **The same rule in Lean.** `lower.zig` and [Lower.lean](proofs/Oruga/Lower.lean) change together, and
  so do `all` in [promise.zig](src/promise.zig) and [All.lean](proofs/Oruga/All.lean) with
  [Deadlock.lean](proofs/Oruga/Deadlock.lean). The proofs have no `sorry`.
- **Small pieces.** A function scores 15 or less on cognitive complexity, and a file has 500 lines or
  fewer. Split it, and do not raise the limit.
- **Standard terms.** A name uses the word that programmers already know from an RFC, the operating system
  or Zig's std: `idle_timeout_ns`, and not `silence_ns`. The lint refuses the made-up words that it knows.
- **Clear refusals.** When oruga refuses a function, the message says what to write in its place.

## Review

[REVIEW.md](REVIEW.md) says who reviews a pull request, and what stops a merge. Read it before you review one or ask
for a review.

## Commits

- The subject is `type: description` or `type(scope): description`, in 72 columns or fewer, such as
  `fix: accept a return with no value`.
- The type is `feat`, `fix`, `docs`, `test`, `refactor`, `perf`, `build`, `ci` or `chore`.
- The body says why.
- A message names no AI tool, and it has no `Co-Authored-By` line.
- `zig build lint-commits` checks the format.

## Where things are

| Path | Holds |
| --- | --- |
| [src/oruga.zig](src/oruga.zig) | The module that a function imports: `await`, and what the generated code uses |
| [src/promise.zig](src/promise.zig) | `all`, `Promise` and `Call`, and the checks of what a function waits for |
| [src/generator/](src/generator) | The generator. `reader*.zig` reads the source, `lower.zig` makes the states, and `read_back.zig` checks the result |
| [proofs/](proofs) | The Lean proofs, and the program that writes functions for the comparison |
| [test/](test) | Functions written by hand, random functions, and one function for each refusal |
| [examples/greet/](examples/greet) | A whole program, which the README shows |
| [docs/](docs) | The picture of the README, and the page that it is made from |
| [build/](build) and [tools/](tools) | The steps of the build, the linters, and the install scripts of CI |
