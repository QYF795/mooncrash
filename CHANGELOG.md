# Changelog

## 0.5.0 — 2026-12-28

### Changed

- Restored the original "core is zero third-party dependency" promise structurally: `moon.work` now manages three modules — core `QYF795/mooncrash@0.5.0` with an empty `moon.mod` dependency list, `QYF795/mooncrash-regolith@0.5.0` and `QYF795/mooncrash-vellum@0.5.0` as separate optional modules.
- Adapter sources remain at `adapters/regolith` and `adapters/vellum` but now each has its own `moon.mod`; their examples moved under `adapters/<engine>/examples/`. Core examples stay in `examples/quickstart`.
- The core `cmd/main` no longer imports regolith; the regolith FailpointStorage TornWrite assertion moved to the regolith adapter test. Core selftest now has 11 assertions (from 12); adapter validation still covers it.
- CI and docs now invoke adapter examples via `moon -C adapters/regolith run examples/...` / `moon -C adapters/vellum run examples/...`.
- Root `moon check --target all` / `moon test --target all` work through `moon.work` and still aggregate 34/34/34/36 tests (138 target-test runs).
- Added a root `.moonignore` so the published core archive excludes `/adapters/` and `/moon.work`; dry-run package contains 58 files with no adapter directory.

### Verified

- `moon tree` on the core shows `(no dependencies)`; regolith module tree shows core + regolith → moonbitlang/x; vellum module tree shows core + vellum.
- Core module and adapter modules compile and test under one workspace; adapter tests still pass 24/24 + 37/37.

## 0.4.1 — 2026-12-28

### Fixed

- `examples/regolith_stress` now checks `RegolithStress::failure_free()` instead of only boundary `failed`; an in-flight failure now makes the standalone stress command fail too.
- Vellum scratch directories prefer the system temp directory again and fall back to `MOONCRASH_VELLUM_TMPDIR` or cwd-local `.mooncrash-vellum-*` only when the native process cannot use temp.

### Added

- `examples/regolith_demo -- --contract-json` emits the shared `mooncrash.adapter.v1` report; `docs/evidence/adapter.json` is now validated by the formal JSON Schema (7/7 evidence JSON valid).
- `RegolithStress::failure_free` public predicate.
- `minimize_adapter_steps` shared callback shrink loop, plus a regression where a real regolith report with a stale boundary expectation shrinks 8→2 preserving `boundary:unexpected` (10 trials).
- Tests: wasm/wasm-gc/js 34 each, native 36 (138 target-test runs).

### Still explicit

- Adapter-specific shrink is only smoke-tested on safe workloads; no natural failing real-engine workload demonstrates reduction. The shared failure signature and report contract are exercised, but this remains an evidence gap.
- macOS optional workflow was manually triggered for v0.4.0 and was again cancelled while queued; latest required CI is Ubuntu + Windows only.

## 0.4.0 — 2026-12-28

### Added

- Shared engine-neutral `AdapterReport` (uses common `CrashPoint`, `InFlightPoint`, `failure_signature_of_checks`) with `to_adapter_report()` on both real adapters and JSON schema `mooncrash.adapter.v1`.
- Adapter-level in-flight snapshots: regolith records after public `Db::write` and `Db::flush` (8-step workload 24/24 = 8 boundaries + 16 in-flight; seeded stress 768 boundaries + 1536 in-flight); vellum records after `begin`, transaction mutations, `commit`, and `close` (37/37 = 9 boundaries + 28 in-flight).
- Regolith real-engine fault probe through upstream `FailpointStorage`: TornWrite on a WAL write, error observed, recovery equals before-state `alpha=1`; included in selftest (now 12 checks).
- Partial-write oracle expanded to multi-operation Batch (2 writes, 107/107 cuts) and generated seed 7 (22 writes, 748/748 cuts), in addition to showcase 221/221.
- Machine-readable negative-control (`mooncrash.negative_control.v1`, `mooncrash.controls.v1`) and partial-write (`mooncrash.partial_write.v1`) reports; `controls --json`, `partial --json`.
- Signature-preserving shrink for the new negative controls: missing-sync_dir 8→1 in 9 trials; wrong-overwrite 8→2 in 10 trials; both preserve `boundary:missing`.
- Formal JSON Schema Draft 2020-12 bundle (`schema/mooncrash-reports.schema.json`), generator-independent validator script (`tools/validate_schemas.py`), pinned `jsonschema` dev dependency, CI validation on Ubuntu/Windows and the manual macOS workflow.
- `mooncrash.regolith.v2` adds in-flight counts/points; old v1 is superseded.

### Changed

- Test suite: wasm/wasm-gc/js 33 tests each, native 35; 134 target-test runs.
- Vellum adapter's real-file scratch directory is workspace-local and reused with clearing because the MoonBit native process in this environment was denied writes to the system temp directory.
- Docs and evidence updated for v0.4.0; Mooncakes package version 0.4.0.

### Still explicit

- In-flight is adapter-level public-subcall coverage, not enumeration of every engine-internal storage write. A single official regolith TornWrite WAL probe is included; vellum's internal commit pause remains private/non-public.
- Shared report/schema contract does not imply a generic executable adapter trait; sync/async runners and adapter-specific shrink helpers remain.

## 0.3.0 — 2026-12-28

### Added

- Second real-engine adapter: pinned `Nanaloveyuki/vellum@0.5.1`, native-only, using actual disk page files plus the sibling `.wal`. 9/9 confirmed transaction boundaries; real fresh-directory reopen with `@vellum.open`; 8192-byte main file; uncommitted-put control caught.
- `rename_publish_control`: correct rename-publish with `sync_dir` passes 24/24; deliberate missing final `sync_dir` is rejected (2/17). Covers the directory-sync omission negative control.
- `wrong_overwrite_control`: in-place WAL overwrite from offset zero loses/mixes earlier records; rejected (7/24, first `missing alpha=1`).
- `partial_write_report`: every byte prefix (0..full length) of each newly written record at all 7 write calls; 221/221 cuts recover to before/full after, 0 rejected. This checks mid-write semantics per write, beyond the final-image torn-tail scan.
- CLI: `controls` and `partial`; selftest now has 11 hard assertions (added directory-sync, wrong-overwrite and partial-write checks).
- Docs: second-engine and negative-control sections, updated final report, acceptance record and evidence.

### Changed

- Test suite: wasm/wasm-gc/js 28 tests each, native 30 tests (vellum tests run on native only), total 114 target-test runs.
- Version/CLI strings now 0.3.0; regolith-only claim removed where superseded.

## 0.2.1 — 2026-12-28

### Added

- Seeded regolith stress: 32 deterministic workloads × 24 confirmed-flush steps = 768 real-engine boundaries; all passed, with compaction peaks L0=1 / L1=2 / L2=2.
- `examples/regolith_stress` and an extra adapter test for generated workloads.
- `mooncakes` distribution for `QYF795/mooncrash` (0.2.0 published, 0.2.1 this patch).

### Changed

- Test suite: 25 tests on each of wasm / wasm-gc / js / native = 100 target-test runs.
- Documentation records the Mooncakes install command and the new real-engine stress evidence.
- CI: push/PR jobs run and require Ubuntu + Windows. macOS moved to a separate manual `macos-optional` workflow (`workflow_dispatch`). A queued macOS job can be cancelled by GitHub at the 15-minute queue limit, which still fails a run even with `continue-on-error`; the previous v0.2.0 run did pass all three platforms.

## 0.2.0 — 2026-12-27

Final-acceptance candidate.

### Added

- In-flight crash points recorded after every mutating `CrashFs` call. Inside a step, recovery may equal only the before-state or after-state; intermediate subsets fail.
- `Durability::SplitBatch` adversarial policy: one batch split into individually synced records. Whole-step boundaries pass, in-flight atomicity fails.
- `InFlightPoint` reports and `mooncrash.campaign.v2`: separate boundary and in-flight totals, pass lists and expected/actual evidence.
- `failure_signature` and signature-preserving `minimize_workload`; shrink v2 includes the signature. Added `in_flight:discontinuity` preservation.
- Optional real-engine adapter for pinned `QYF795/regolith@0.5.2` on `Storage::Memory`: eight-step confirmed-flush workload, L0/L1/L2 compaction coverage, JSON report, and a deliberate unflushed-put control.
- `examples/regolith_demo`, with `--json`.
- JSON schemas: `mooncrash.selftest.v2`, `mooncrash.stress.v3`, `mooncrash.demo.v2`, `mooncrash.regolith.v1`.
- Final report (`docs/final-report.md`), refreshed acceptance record and evidence.
- Issue/PR templates and CI steps for the real adapter demo.

### Changed

- Test suite: 24 tests on each of wasm / wasm-gc / js / native = 96 target-test runs.
- `stress`: 32 seeds × 24 steps now checks 800 boundaries + 1465 in-flight points (2265 total). NoSync detected 32/32, SplitBatch detected 26/32 via in-flight points.
- `selftest` has 7 hard assertions, including two signature-preservation checks.
- Core package remains free of third-party dependencies; regolith is scoped to the optional adapter package.
- CI required matrix is Ubuntu + Windows. macOS stays in the matrix with `continue-on-error` after GitHub's macOS runner pool cancelled two queued attempts at the 15-minute queue limit; this is infrastructure capacity, not a test failure.

## 0.1.1 — 2026-12-27

### Added

- `Step::Batch`: several `WalOp`s in one atomic WAL record and one crash boundary.
- `generated_workload(seed, length)`: deterministic xorshift32 workload generator mixing Put, Delete, Batch and Flush.
- `stress` CLI: 32 seeds × 24 steps, 800 safe boundary checks, all NoSync controls caught at the last boundary.
- `examples/quickstart`: standalone runnable example (safe vs NoSync plus torn-tail) printing `QUICKSTART: PASS`.
- JSON report tests using the core `@json.parse` parser and malformed/oversized-frame robustness tests.
- Cross-backend golden test for generated seed 1.

### Changed

- Test count: 19 tests on each of four targets (76 target-test runs).
- Documentation updated for batches, seed determinism, stress numbers, and the runnable example.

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
