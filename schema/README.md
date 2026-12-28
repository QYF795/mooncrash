# MoonCrash report schemas

`mooncrash-reports.schema.json` is an explicit JSON Schema Draft 2020-12 bundle for the machine-readable reports. Its root is a `oneOf` over the report families; each family selects itself with its `schema` constant.

Covered families:

- `mooncrash.campaign.v2`
- `mooncrash.torn_tail.v1`
- `mooncrash.shrink.v2`
- `mooncrash.stress.v3`
- `mooncrash.selftest.v2`
- `mooncrash.demo.v2`
- `mooncrash.adapter.v1` — shared engine-neutral adapter report
- `mooncrash.regolith.v2`
- `mooncrash.negative_control.v1`
- `mooncrash.controls.v1`
- `mooncrash.partial_write.v1`

The storage format is plain JSON. MoonBit tests parse reports with `@json.parse`; this bundle is validated in CI against every stored `docs/evidence/*.json` using the real `jsonschema` Draft202012Validator.

```bash
python -m pip install -r tools/requirements.txt
python tools/validate_schemas.py
```

The schemas describe the current v0.4 report family. `mooncrash.regolith.v1` was the pre-adapter in-flight report and is intentionally superseded by v2; historical evidence snapshots are not rewritten. Older versions remain in git history and the changelog records the change.
