## What changed

<!-- One paragraph; link the issue if there is one. -->

## Verification

- [ ] `moon fmt` and `moon info` run; only expected generated files changed
- [ ] `moon check --target all --deny-warn` passes
- [ ] `moon test --target all --deny-warn` passes
- [ ] `moon run cmd/main --target wasm-gc -- selftest` passes
- [ ] New behaviour has a deterministic test and, where relevant, a negative control

## Claim boundary

<!-- Did this change any pass count, model boundary, or published claim? -->

- [ ] `docs/acceptance.md` and `docs/evidence/` updated if a number changed
- [ ] Did not weaken `Durability::NoSync` or describe torn-tail scanning as a full crash model
