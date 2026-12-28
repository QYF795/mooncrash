# Security

MoonCrash is a testing and modelling tool, not a production storage engine or cryptographic implementation.

The reference WAL uses CRC-32 only to detect accidental corruption and torn records. It does not authenticate data and must not be used as a security boundary.

The `CrashFs` model is intentionally incomplete with respect to real filesystem semantics; see `docs/design.md`. Do not cite a MoonCrash report as a proof of hardware power-loss safety. The regolith adapter covers confirmed-flush boundaries plus adapter-level public-subcall in-flight on `Storage::Memory` and one official FailpointStorage TornWrite-WAL probe; the vellum adapter is native-only and covers confirmed transaction boundaries plus adapter-level public-subcall in-flight. Neither adapter enumerates every storage write inside the engine's internal commit.

Report defects privately through the repository's GitHub security advisory tab if available, otherwise open an issue that describes impact without sharing secrets.
