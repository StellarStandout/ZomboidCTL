# Contributing

Thanks for helping improve ZomboidCTL. Start with a small, reproducible issue or proposed change.

1. State the version, Windows/PowerShell version, container image and game build.
2. Reproduce on a disposable test server where possible. Never test fault injection against a live world.
3. Include expected/actual behavior and relevant redacted report data. Never post credentials, raw server INIs, private addresses, backups or identifying logs.
4. Keep changes focused, use the existing shared modules and preserve explicit confirmations, locks, backup verification and fail-closed reporting.
5. Add or update regression checks for any changed behavior. Run Windows PowerShell 5.1 validation and review analyzer findings. Clearly distinguish tests run from tests not run.
6. Do not submit generated packages, local state, world data, private git bundles or unrelated changes.

All contributions are subject to the repository's MIT license and maintainer review. The maintainer may request live integration evidence from isolated fixtures before accepting deployment changes.
