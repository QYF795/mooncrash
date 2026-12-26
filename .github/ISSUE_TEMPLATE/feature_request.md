---
name: Feature or verification proposal
about: Propose a boundary, adapter, workload, or negative control
title: "[feature] "
labels: ""
assignees: ""
---

## Problem

<!-- What failure mode is currently not observable? -->

## Proposed oracle or invariant

<!-- What would count as pass or fail? Prefer a deterministic comparison. -->

## Negative control

<!-- How do we know a harness for this feature can actually catch the bug? -->

## Scope check

- [ ] This fits the documented boundary in `docs/design.md`
- [ ] This does not replace the `NoSync` negative control with a weaker expectation
