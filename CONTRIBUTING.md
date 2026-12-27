# Contributing

MoonCrash is currently a focused initial-review prototype. Small, reproducible reports are the most useful contributions.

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
moon run examples/regolith_demo --target wasm-gc
```

Please keep the intentionally unsafe `NoSync` policy clearly labelled; it exists as a negative control.
