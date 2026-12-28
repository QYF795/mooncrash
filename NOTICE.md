# Notice

MoonCrash is original implementation written for this project.

The core package uses only the MoonBit core standard library. No third-party source files were copied. CRC-32 uses the standard IEEE 802.3 reflected polynomial; it is an integrity check, not a cryptographic primitive.

The optional `QYF795/mooncrash-regolith` module in `adapters/regolith` depends on the published `QYF795/regolith@0.5.2` module (Apache-2.0) and uses only its public API. Regolith is not modified or redistributed here. Its durability contract is process-crash level (confirmed flush); MoonCrash does not claim fsync or hardware power-loss safety for it.

The optional `QYF795/mooncrash-vellum` module in `adapters/vellum` depends on the published `Nanaloveyuki/vellum@0.5.1` module (Apache-2.0), uses only its public native API, and is not modified or redistributed here. Vellum's disk API is native-only and its own documentation explicitly limits its durability claims; MoonCrash does not upgrade those claims.

Neither adapter dependency is declared by the core `QYF795/mooncrash` module; the workspace uses separate member modules so the core remains a zero-third-party artifact.

The `MCR1` WAL format is a small reference format specific to this project. It is not wire-compatible with regolith, MoonJournalKit, vellum, or any other storage engine.

No claim is made about compatibility with hardware power-loss behavior or about the security of the reference WAL.
