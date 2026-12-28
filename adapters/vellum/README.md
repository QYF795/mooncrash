# MoonCrash x vellum

Optional native-only adapter module for MoonCrash: real disk page file plus
`.wal` recovery for `Nanaloveyuki/vellum@0.5.1`, with adapter-level in-flight
checks.

Requires the core module `QYF795/mooncrash@0.5.0`. Dependency graph:
core + vellum.

From a MoonCrash checkout:

```bash
moon -C adapters/vellum run examples/vellum_demo --target native
moon -C adapters/vellum test --target native --deny-warn
```

The adapter reports the shared `mooncrash.adapter.v1`: 37/37 checks
(9 confirmed transaction boundaries + 28 adapter-level in-flight). It uses real
files and fresh Db reopens; it does not claim every internal storage write or
hardware power-loss coverage. The disk API is native only.
