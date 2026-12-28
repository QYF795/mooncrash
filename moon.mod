name = "QYF795/mooncrash"

version = "0.4.0"

readme = "README.md"

repository = "https://github.com/QYF795/mooncrash"

license = "Apache-2.0"

keywords = [
  "crash-consistency",
  "testing",
  "storage",
  "wal",
  "developer-tools",
]

preferred_target = "wasm"

description = "Deterministic crash-boundary testing for MoonBit storage code: crash images, recovery oracles, torn-tail scans, and shrinkable counterexamples."

import {
  "Nanaloveyuki/vellum@0.5.1",
  "QYF795/regolith@0.5.2",
}
