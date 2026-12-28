# Security

MoonCrash is a testing and modelling tool, not a production storage engine or cryptographic implementation.

The reference WAL uses CRC-32 only to detect accidental corruption and torn records. It does not authenticate data and must not be used as a security boundary.

The `CrashFs` model is intentionally incomplete with respect to real filesystem semantics; see `docs/design.md`. Do not cite a MoonCrash report as a proof of hardware power-loss safety. The regolith adapter is limited to confirmed-flush boundaries on `Storage::Memory`; the vellum adapter is native-only and limited to confirmed transaction boundaries on real files. In-flight coverage is currently provided for the reference WAL's `CrashFs` path, not inside either real engine's internal commit.

Report defects privately through the repository's GitHub security advisory tab if available, otherwise open an issue that describes impact without sharing secrets.
