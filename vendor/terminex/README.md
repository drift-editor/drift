# Vendored terminex

Upstream: https://github.com/elcritch/terminex
Commit: `f2d5a6b3ba30f8ae3cac6523701671f56565bccc` (tag `v0.5.1`).
License: BSD-3-Clause (declared in upstream `terminex.nimble`).

Local patch (`src/terminex/termsessions.nim`, in `poll`):
replaced the `deadline` MonoTime comparison with monotonic tick nanosecond math
(`monotimes.getMonoTime().ticks`) because instantiating generic `poll` from a
module importing `std/times` mixes `times` and `monotimes` overload resolution
on Nim 2.2.12 (`type mismatch` on `MonoTime`).
