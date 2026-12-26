# Storage adapter contract (v0.2 design)

This document defines what "MoonCrash supports a real storage engine" must mean. It is a contract for the next milestone, not a claim that an adapter already exists.

## Why an adapter at all

The reference WAL made the harness executable and gave it a matched safe/unsafe pair. A real engine has its own API, record format, snapshot mechanism, and durability choices. The adapter's job is to expose those facts to the same boundary checker **without changing the engine's logic to make the checker pass**.

The first candidate is regolith; another independent engine is the next target. A candidate is only declared supported after the acceptance checklist below is reproduced from a clean checkout.

## Interface shape

The exact MoonBit encoding may change. Semantically an adapter supplies:

```text
init()                    -> fresh Target + initial ModelState
apply(target, WorkloadOp) -> acknowledged result (or a typed "not acknowledged")
crash_image(target)       -> the bytes/objects visible after sudden loss
recover(crash_image)      -> recovered Target + observable State
expected(ModelState, op)  -> next ModelState
compare(expected, actual) -> Match | FirstDifference
```

`WorkloadOp` is adapter-defined. It may be a single write, a transaction, a compaction, a flush, or a no-op. Every returned `apply` is considered acknowledged at that boundary. An `apply` that raises before returning is not acknowledged and must be represented separately if it is included.

The v0.1 boundary rule remains: boundary 0 is before any op; boundary k means the first k operations returned, then the process stops. Adapters do not get to silently change that definition.

## How to capture a crash image

An adapter may use any of these mechanisms, in increasing order of implementation cost:

1. **Instrumentable storage boundary**: pass a `CrashFs`-like object into the engine and ask it for its durable state at each boundary. This is valid only if the engine's real production path calls the same sync operations.
2. **Record/replay of storage calls**: record every write/truncate/rename/sync and feed the model to reproduce the durable state. Report the log as evidence so reviewers can check it is not post-hoc.
3. **Process-level re-execution**: persist durable bytes outside the engine, kill a child process at each boundary, recover from that directory. This most closely matches a real power loss but is slower and OS-specific.

v0.2 should start with mechanism 1 or 2 for one engine, then compare mechanism 3 on a small workload if feasible. The mechanism is part of the result, not a footnote to hide.

## Acceptance checklist

Before an engine is listed as supported, the repository must include:

- [ ] Clean-clone command that builds the adapter and runs one documented workload.
- [ ] At least one safe baseline campaign with zero failed boundaries, with the full boundary count.
- [ ] At least one deliberate negative control that the adapter+oracle rejects (for example a missing file sync or a synthetic crash image with a truncated tail).
- [ ] The engine's production durability configuration named explicitly; test-only overrides documented.
- [ ] No allowlist that skips a failing boundary or compares only a relaxed projection of state.
- [ ] Engine version / commit pinned; adapter code is not counted as new MoonCrash core logic if it contains the bug being tested.
- [ ] Known gaps: what is not represented (compaction, background flush, concurrent clients, directory fsync, etc.).
- [ ] At least one report with the first difference (or a statement that the first workload was already fully correct and the above negative control proves detection).

An all-green real-engine report by itself is not enough. The negative control is the evidence that the result was not a rubber stamp.

## Not permitted

- Editing the engine's sync logic during the run so the expected answer becomes true.
- Calling `sync_file` in the test driver on the engine's behalf after an operation the engine failed to sync.
- Rechecking only the final state instead of every declared boundary.
- Treating a crash during an unreturned call as a lost acknowledged write. v0.1 does not define in-flight expectations; that belongs to the later issue #2 design.
- Claiming device-level or filesystem-level power-loss guarantees from an API-level model.

## Adapter result shape

At minimum print a table with:

```text
engine: <name + revision>
durability: <production mode>
workload: <name> (<n> operations)
boundaries: <n+1 checked, p passed, f failed>
recovery: <state fields compared>
artifact: <path to replayable trace>
```

The raw trace and crash images should be reproducible by a reviewer in a clean checkout. If a failure is found, use the existing `minimize_workload` idea on the engine-level operation sequence; whether that is directly reusable is an open implementation question.

## Integration order

1. Pick one engine and expose/observe its freshness boundary without changing its semantics.
2. Build a small adapter-only regression fixture and a deliberate missing-sync control.
3. Run the existing boundary enumeration against one candidate.
4. Publish the first honest report: pass/fail counts, limitations, issue links.
5. Add a second engine only after the first contract and evidence are reviewable.

Tracked by GitHub issue #1. In-flight crash semantics have a separate contract (issue #2); they should not be folded into the adapter milestone.
