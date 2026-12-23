# Security policy

## How to report a vulnerability

Use GitHub's private vulnerability reports: [open a report](https://github.com/c4milo/oruga/security/advisories/new).
It stays private between you and the maintainer. Do not open a public issue or a pull request for a
vulnerability.

Say which commit you use, what an attacker can do, and how to repeat it. The handler and its
generated file help most.

## What to expect

One maintainer runs this project. You get an answer within 7 days. Within 30 days you hear whether
the report is confirmed, is not a vulnerability, or needs more information. The date of a fix follows
from that. Advisories credit the reporter, unless you decline.

## Supported versions

oruga has no release yet, so `main` gets the fixes.

## In scope

The generator in `src/generator/`, the module `src/oruga.zig` and the code that they write. For
example:

- A generated handler that does something else than its source, such as a check that it skips.
- A `defer` or an `errdefer` that does not run, or runs twice.
- A generated handler that reads a local before it has a value, or after its end.

## Out of scope

- `test/`, `tools/`, `proofs/` and `examples/`, which are not part of the package.
- A program that breaks a rule in [Run a handler](README.md#run-a-handler), such as one that moves a
  handler after its first poll.
- A handler source from a person that you do not trust. The generator writes that source into your
  program, so it can do all that your program can.
