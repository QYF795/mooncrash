# Notice

MoonCrash is original implementation written for this project.

It uses only the MoonBit core standard library. No third-party source files were copied. CRC-32 uses the standard IEEE 802.3 reflected polynomial; it is an integrity check, not a cryptographic primitive.

The `MCR1` WAL format is a small reference format specific to this project. It is not wire-compatible with regolith, MoonJournalKit, vellum, or any other storage engine.

No claim is made about compatibility with hardware power-loss behavior or about the security of the reference WAL.
