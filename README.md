# ZomboidCTL

![ZomboidCTL — server administration, diagnostics, and mod management](assets/zomboidctl-banner.jpg)

**Project Zomboid server administration, diagnostics and mod management**

> **v0.7.6 public beta** — Windows PowerShell 5.1, existing Build 42 Linux container on a Windows Docker host. Not a stable v1.0 release. Do not use on your only copy of a world.

Created and maintained by **StellarStandout**. ZomboidCTL is an independently developed, AI-assisted command-line utility. It was built iteratively with hands-on testing against Windows, SSH and Docker environments.

## Quick links

| [![Download public beta v0.7.6](assets/card-download.svg)](https://github.com/StellarStandout/ZomboidCTL/releases/tag/v0.7.6) | [![Getting started](assets/card-setup.svg)](docs/START-HERE.txt) | [![Validation evidence and limitations](assets/card-validation.svg)](docs/VALIDATION.md) |
| :---: | :---: | :---: |
| [Release assets](https://github.com/StellarStandout/ZomboidCTL/releases/tag/v0.7.6) | [Installation & setup](docs/START-HERE.txt) | [Test results & limitations](docs/VALIDATION.md) |

## What it does

- Preview Workshop imports and explicitly select Mod ID variants.
- Apply approved mod settings with guarded backup and verified read-back.
- Detect duplicate mod identifiers and compare client/server reports.
- Inspect static platform compatibility, collect bounded logs and check startup readiness.
- Preview and restore configuration mod lists (not world save data).
- Coordinate concurrent deployments with host-wide and per-directory locks.
- Install versioned remote modules and manage local application updates.

## Getting started

See [installation and configuration](docs/START-HERE.txt), [release notes](docs/RELEASE-NOTES.txt) and [safety and support](docs/SAFETY-AND-SUPPORT.txt). Download the official flat portable release asset after publication. A GitHub-generated source archive is not the portable updater ZIP. The v0.7.6 package is a documentation/privacy and licensing successor to v0.7.5; Windows offline validation, managed regression checks, remote smoke checks and owner-confirmed gameplay passed. See [validation evidence and limits](docs/VALIDATION.md) for the tested scope.

Prerequisites: Windows PowerShell 5.1; a configured Build 42 Docker server (tested on 42.22.2); OpenSSH for remote use; Docker access; pzmod for imports; independent, verified world backups.

Run regression (menu 07), environment checks (13 > 4), readiness (10 > 1) and previews before live deployment. A readiness marker does not prove gameplay. The beta does not support full-world restoration, native Linux hosts or all other game/image versions.

## Development

- `release/`: flat runtime, installer, manifest and shared modules.
- `tools/`: developer-only validation/build scripts and isolated failure fixtures.
- `docs/`: architecture, safety, setup and validation evidence.

Run the offline gate from Windows PowerShell 5.1 with PSScriptAnalyzer installed:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tools\Test-Release.ps1
```

The v0.7.6 Windows gate passed with 83 regression checks and `OFFLINE_VALIDATION_OK`; static analysis returned 441 findings, none blocking under the project gate. This is not a comprehensive security audit. The published runtime itself must match the verified manifest. Build scripts generate a new package in `dist/`; do not publish different bytes under an existing release label.

Read [validation scope](docs/VALIDATION.md) before running disposable Docker or updater fixtures. Never deliberately inject faults into a live world.

## Contributions and support

Read [CONTRIBUTING.md](CONTRIBUTING.md). Report reproducible issues with private data removed. Use the repository's issue tracker after public release; security concerns should use a private contact once enabled.

## License and independence

Licensed under the [MIT License](LICENSE). Copyright (c) 2026 StellarStandout. See [third-party notices](docs/THIRD-PARTY-NOTICES.txt). No official affiliation with Project Zomboid, The Indie Stone, Valve, Microsoft or Docker is claimed.
