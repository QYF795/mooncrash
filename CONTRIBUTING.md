# Contributing

MoonCrash is a crash-consistency testing harness for MoonBit storage code. Small, reproducible reports are the most useful contributions.

For a bug report, include:

1. `moon version --all`
2. the exact CLI command or minimal MoonBit snippet,
3. observed output and expected outcome,
4. if possible, a reduced workload from `minimize_workload`.

Before sending a change:

```bash
moon fmt
moon info
moon check --target all --deny-warn
moon test --target all --deny-warn
moon run cmd/main --target wasm-gc -- selftest
moon run cmd/main --target wasm-gc -- stress
moon run cmd/main --target wasm-gc -- controls
moon run cmd/main --target wasm-gc -- partial
moon -C adapters/regolith run examples/regolith_demo --target wasm-gc
moon -C adapters/regolith run examples/regolith_stress --target wasm-gc
moon -C adapters/vellum run examples/vellum_demo --target native
```

Please keep the intentionally unsafe `NoSync` and `SplitBatch` policies, and the missing-sync_dir/wrong-overwrite controls, clearly labelled; they exist as negative controls. Do not weaken an oracle or special-case an expected failure to make them pass.
