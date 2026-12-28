# MoonCrash x regolith

Optional adapter module for MoonCrash: confirmed-flush campaigns, adapter-level
in-flight checks, seeded stress, and an upstream FailpointStorage TornWrite
probe against `QYF795/regolith@0.5.2`.

Requires the core module `QYF795/mooncrash@0.5.0`. Dependency graph:
core + regolith (which pulls `moonbitlang/x`).

From a MoonCrash checkout:

```bash
moon -C adapters/regolith run examples/regolith_demo --target wasm-gc
moon -C adapters/regolith run examples/regolith_stress --target wasm-gc
moon -C adapters/regolith test --target all --deny-warn
```

The adapter reports `mooncrash.regolith.v2` and the shared
`mooncrash.adapter.v1`. The main result is 24/24 checks (8 confirmed flush
boundaries + 16 adapter-level in-flight). Scope: regolith's documented
process-crash (confirmed flush) contract over `Storage::Memory`, not hardware
power-loss safety.
