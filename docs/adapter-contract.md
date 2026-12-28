# Storage adapter contract

**Status (v0.5.0): two real adapters implement this contract in separate workspace modules (`QYF795/mooncrash-regolith`, `QYF795/mooncrash-vellum`), with a shared `AdapterReport` / `CrashPoint` / `InFlightPoint` / `failure_signature` contract and formal JSON Schema. The core `QYF795/mooncrash` module has no third-party dependencies.**

- `QYF795/regolith@0.5.2` over `Storage::Memory`. 8-step workload **24/24** (8 confirmed-flush boundaries + 16 adapter-level in-flight); generated 32 × 24 = **768 boundaries + 1536 in-flight**; compaction peaks L0=1 / L1=2 / L2=2; official `FailpointStorage` TornWrite-WAL probe recovers to before. Implementation: [`adapters/regolith/`](../adapters/regolith/).
- `Nanaloveyuki/vellum@0.5.1`, native-only, with real disk page file and sibling `.wal`. 8-step workload **37/37** (9 confirmed transaction boundaries + 28 adapter-level in-flight); fresh-directory reopen; main file 8192 bytes; uncommitted-put control is caught. Implementation: [`adapters/vellum/`](../adapters/vellum/).

This document remains the contract for further adapters. Adapter-level in-flight at public subcalls is now implemented on both; exhaustive enumeration of every engine-internal storage write and real power-loss claims are still outside the current adapters.

## Why an adapter at all

The reference WAL made the harness executable and gave it matched safe/unsafe policies. A real engine has its own API, record format, snapshot mechanism, and durability contract. An adapter exposes those facts to a checker **without changing the engine's logic to make the checker pass**.

A candidate is declared supported only after the checklist below is reproduced from a clean checkout. "Supported" always names the boundary type and storage configuration; it is never a blanket claim for every mode of the engine.

## Interface shape

The MoonBit encoding is adapter-defined; semantically an adapter supplies:

```text
init()                    -> fresh Target + initial ModelState
apply(target, WorkloadOp) -> acknowledged result
crash_image(target)       -> bytes/objects visible after sudden loss
recover(crash_image)      -> recovered Target + observable State
expected(ModelState, op)  -> next ModelState
compare(expected, actual) -> Match | FirstDifference
```

An `apply` is acknowledged only when the engine's documented confirmation operation has returned. For regolith 0.5.2 that operation is `flush` (or `Db::close`, which calls it); a bare `put` return is **not** a durability confirmation. This is a deliberate mapping: one workload step is one `WriteBatch` + `flush`.

Boundary rule: boundary 0 is before any op; boundary k means the first k operations returned, then the process stops. For engines without an instrumentable individual write path, the adapter starts with this confirmed-boundary mode and declares it explicitly.

## Implemented mechanism: regolith on Storage::Memory

- `RegolithAdapter::memory()` opens a real `Db` over a fresh `Storage::Memory`.
- Each workload op is `WriteBatch` + `Db::flush`; `regolith_workload()` has eight steps mixing single-key writes, deletes, overwrites and atomic mixed batches.
- `RegolithAdapter::snapshot()` copies every stored file in sorted name order with the public `list` / `read` helpers.
- `RegolithAdapter::from_image(image)` writes those files to a new `MemoryStorage` and calls the real `Db::open_with_options`; recovery never reuses the original `Db` object.
- `RegolithAdapter::observe()` reads the live state via public `Db::scan()` and decodes it into the same sorted key/value model used by the workload.
- Tuning options lower compaction thresholds so both L0→L1 and L1→L2 paths execute; this test-only configuration is disclosed in the adapter source and report (`max_l0_files`, `max_l1_files`, `max_l2_files`).
- The engine is a pinned Mooncakes dependency, not modified or forked.

Output: **24/24 checks** (8 confirmed-flush + 16 adapter-level in-flight); peak files L0=1 / L1=1 / L2=1; final L2=1; `unflushed_put_control` is caught. `commit_recording` records snapshots after the public `Db::write` and `Db::flush` subcalls; a `FailpointStorage` TornWrite-WAL probe goes one level deeper and recovers to before. See [acceptance.md](acceptance.md#6-真实引擎-adapter-1regolith-052).

### What this mechanism does not cover

- It models regolith's published **process-crash** contract (flush returned). It does not claim OS-level fsync or hardware power-loss safety; regolith's own docs assign those levels best-effort/no guarantee.
- It snapshots at confirmed boundaries plus adapter-level subcalls; it does not enumerate every storage write inside the engine's `write`/`flush` calls. The one internal fault probe is the upstream `FailpointStorage::TornWrite` WAL scenario.
- Concurrency, background threads and real kernel/libc writeback are outside this adapter.

## Implemented mechanism: vellum on real native files

- `VellumAdapter::new()` prefers the system temp directory, falling back to `MOONCRASH_VELLUM_TMPDIR` or a cwd-local `.mooncrash-vellum-*` directory when the native process cannot write the temp directory; each `apply_step` opens a real `@vellum.Db`, runs `begin -> put/delete -> commit -> close`.
- `snapshot()` copies the actual page file and `.wal` bytes; `from_image(image)` writes them to a fresh directory; `observe()` calls real `@vellum.open`, `begin`, `scan_prefix(b"")` and returns the sorted state. The campaign reuses one cleared scratch directory to avoid exhausting Windows temp directories.
- `run_vellum_campaign(vellum_workload())` checks 8 steps plus boundary 0 = **9 boundaries + 28 in-flight = 37/37**; main file peak/final = 8192 bytes, at most 2 real files.
- `uncommitted_put_control()` puts but closes without commit; the re-opened state lacks `ghost=1`, so the negative control is caught.
- The package is `supported_targets = "native"`; this is intentional, because vellum's disk API is native-only. `moon test --target all` therefore has 33 tests on wasm/wasm-gc/js and 35 on native.
- Vellum's own docs note data pages have no CRC and the engine does not claim hardware power loss; this adapter does not upgrade those claims. It verifies the engine's commit/reopen behavior and fresh-directory recovery.

## Acceptance checklist

For the first adapter (regolith 0.5.2):

- [x] Clean-clone command builds the adapter and runs one documented workload: `moon -C adapters/regolith run examples/regolith_demo --target wasm-gc`.
- [x] Safe baseline has zero failed boundaries with full count: 24/24 regolith checks (8 boundary + 16 in-flight) and 37/37 vellum checks (9 boundary + 28 in-flight).
- [x] At least one deliberate negative control is rejected: `unflushed_put_control` reports expected `ghost=1`, recovered empty, `caught=true`.
- [x] Production durability configuration named explicitly: regolith docs/durability.md, process-crash level; Storage::Memory; test-only compaction thresholds disclosed.
- [x] No allowlist skips a boundary; observed states are full live-state sorted arrays.
- [x] Engine version pinned: `QYF795/regolith@0.5.2`; adapter never edits engine sync logic.
- [x] Known gaps documented (above).
- [x] Report contains expected/actual and first difference; JSON schema `mooncrash.regolith.v2` and shared `mooncrash.adapter.v1`.

Both current real adapters report shared `AdapterReport` values. In-flight capture currently means public-subcall-level snapshots; exhaustive per-storage-write coverage remains future work. An all-green baseline alone is not enough; the negative controls plus fresh-reopen path are the evidence that the result is not self-confirming.

## Not permitted

- Editing the engine's sync logic during the run so the expected answer becomes true.
- Calling an engine sync operation in the test driver on the engine's behalf when the engine contract did not.
- Rechecking only the final state instead of every declared boundary.
- Treating a crash during an unreturned call as a lost acknowledged write. In-flight checking uses its own before/after rule (see [design.md](design.md)); it is separate from confirmed-boundary checking.
- Claiming device-level or filesystem-level power-loss guarantees from an API-level model.

## Integration order for the next adapter

1. Pick an engine and name its production confirmation boundary without changing semantics.
2. Add an adapter-only regression fixture and a deliberate negative control.
3. Run existing boundary enumeration against that candidate.
4. Publish an honest report: pass/fail counts, configuration, limitations, issue links.
5. Add another engine only after the contract and evidence are reviewable.

Tracked by GitHub issue #1. In-flight crash semantics are implemented for the reference `CrashFs` path and now at adapter-level public subcalls; a generic executable adapter trait and per-internal-write enumeration remain future work.
