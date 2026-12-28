#!/usr/bin/env python3
"""Validate checked-in MoonCrash evidence against the formal JSON Schema bundle.

Requires jsonschema (see tools/requirements.txt). This complements the MoonBit
tests: MoonBit proves report construction/parsing; this proves the stored JSON
evidence conforms to the explicit Draft 2020-12 contract asset.
"""

from __future__ import annotations

import json
import sys
from pathlib import Path

try:
    from jsonschema import Draft202012Validator
except ImportError:  # pragma: no cover - a setup error, not a schema result
    print("jsonschema is required: python -m pip install -r tools/requirements.txt", file=sys.stderr)
    raise SystemExit(2)


ROOT = Path(__file__).resolve().parents[1]
SCHEMA = ROOT / "schema" / "mooncrash-reports.schema.json"
EVIDENCE = ROOT / "docs" / "evidence"


def main() -> int:
    bundle = json.loads(SCHEMA.read_text(encoding="utf-8"))
    Draft202012Validator.check_schema(bundle)
    validator = Draft202012Validator(bundle)

    paths = sorted(EVIDENCE.glob("*.json"))
    if not paths:
        print("no evidence JSON files found", file=sys.stderr)
        return 1
    total = 0
    failures = 0
    for path in paths:
        total += 1
        try:
            document = json.loads(path.read_text(encoding="utf-8-sig"))
        except Exception as error:  # malformed JSON is a validation failure
            print(f"FAIL {path.name}: invalid JSON: {error}")
            failures += 1
            continue
        errors = sorted(validator.iter_errors(document), key=lambda e: list(e.absolute_path))
        if errors:
            failures += 1
            print(f"FAIL {path.name}: {len(errors)} schema violation(s)")
            for error in errors[:5]:
                location = "/".join(str(part) for part in error.absolute_path) or "<root>"
                print(f"  {location}: {error.message}")
        else:
            print(f"OK   {path.name}: {document.get('schema')}")
    print(f"JSON Schema: {total - failures}/{total} evidence files valid")
    return 1 if failures else 0


if __name__ == "__main__":
    raise SystemExit(main())
