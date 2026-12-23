# Security policy

## How to report a vulnerability

Use GitHub's private vulnerability reports: [open a report](https://github.com/c4milo/oruga/security/advisories/new).
It stays private between you and the maintainer. Do not open a public issue or a pull request for a
vulnerability.

Say which version you use, what an attacker can do, and how to repeat it. The function and its
generated file help most.

## What to expect

One maintainer runs this project. You get an answer within 7 days. Within 30 days you hear whether
the report is confirmed, is not a vulnerability, or needs more information. The date of a fix follows
from that. Advisories credit the reporter, unless you decline.

## Supported versions

The latest release gets fixes. Before 1.0 there are no backports.

## In scope

The generator in `src/generator/`, the module `src/oruga.zig` and the code that they write. For
example:

- A generated function that does something else than its source, such as a check that it skips.
- A `defer` or an `errdefer` that does not run, or runs twice.
- A generated function that reads a local before it has a value, or after its end.

## Out of scope

- `test/`, `tools/`, `proofs/` and `examples/`, which are not part of the package.
- A program that breaks a rule in [Run it](README.md#run-it), such as one that moves a
  struct after its first `wait_poll`.
- A function from a person that you do not trust. The generator writes that source into your
  program, so it can do all that your program can.
