# Changelog

## 0.1.0 — 2026-12-27

First initial-review-ready cut.

### Added

- Deterministic `CrashFs` model with separate working and durable state, inode identities, file sync, directory sync, truncate, create/remove/rename, and crash images.
- Reference `WalStore` with self-delimiting `MCR1` records, CRC-32, atomic batch records, strict prefix recovery, and `SyncEach` / `NoSync` policies.
- Campaign runner that checks the initial boundary and every post-step boundary, plus expected/recovered state comparison.
- Torn-tail report over every byte prefix of a complete reference WAL.
- Greedy 1-minimal workload shrinker.
- Text and JSON reports, CLI commands (`selftest`, `demo`, `torn`, `shrink`), and built-in negative control.
- 11 tests, run on wasm / wasm-gc / js / native (44 target-test runs).
- Documentation: README, design boundaries, acceptance record, initial-review submission copy.

### Explicitly not included

- Real storage adapter.
- In-flight / mid-call crash injection.
- Hardware or real filesystem crash semantics.
