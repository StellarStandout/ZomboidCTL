# Validation evidence and limits

Assessment: November 29, 2026. v0.7.6 is a public beta derived from tested v0.7.5. Runtime changes are restricted to version identifiers and packaged documentation/license notices. The deployment, rollback and diagnostic logic is unchanged.

## v0.7.6 validation results

| Check | Evidence |
|---|---|
| Windows developer gate | OFFLINE_VALIDATION_OK; 441 analyzer findings, 0 blocking under the project gate |
| Managed regression | Two runs, 83/83 each, successful exit, completion marker, empty error output |
| Remote environment | PASS; all 4 client and 6 server checks passed |
| Readiness | READY_FOR_TEST; healthy running container, current-instance startup and listening markers observed; no missing-mod, animation XML, Workshop download, or checksum errors recognized |
| Guarded rollback | PREVIEW completed; no live write or container action |
| Gameplay | Owner confirmed actual post-update player join and expected server gameplay |

Advisory and unclassified log findings remain. These checks are configuration-specific, not a comprehensive security audit or proof of exhaustive compatibility. The immutable portable ZIP retains its pre-validation documentation; this repository summary records the later results.

## v0.7.5 and earlier development evidence

| Check | Evidence |
|---|---|
| Offline regression | 83/83, exit 0 on two independent Windows computers |
| PSScriptAnalyzer | 441 findings: 357 warnings, 84 informational, 0 blocking under the project gate; not an audit |
| Managed updates | v0.7.4 to v0.7.5 successful; prior-release round trip owner-reported; five isolated negative paths passed |
| Docker recovery | Two isolated rollback readback-fault cases passed, including no restart on unverified recovery |
| Cross-account lock | Explicit rejection of competing SSH account, owner-confirmed acquisition after release |
| Remote integration | v0.7.5 environment PASS, readiness READY_FOR_TEST, rollback PREVIEW without live changes |
| Gameplay | Earlier live import/rollback followed by successful gameplay; owner confirmed server playable and stable following final integration |

This does not demonstrate compatibility with all images/mods, full-world restoration, mid-commit interruption recovery, a security audit, or long-duration/high-load stability. The cause of an earlier transient multiplayer nonresponse was not established.

## Offline development gate

Use Windows PowerShell 5.1. Install PSScriptAnalyzer separately from a trusted source. From the repository root:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tools\Test-Release.ps1
```

Optional `-AnalyzerReportPath` saves the CSV. The default release directory resolves relative to the tool. Review all findings; the project gate rejects parse errors, errors, and selected security rules, not every warning. Do not suppress or bypass a failed gate.

`tools/Build-Release.ps1` regenerates hashes in staging and requires the offline and analyzer gates. It refuses to overwrite an existing output ZIP. A modified runtime or documentation inside the runtime archive needs a new version and validation. Do not reuse a previously distributed version label with different packaged bytes.

## Developer-only integration fixtures

- `Test-UpdateFailure.ps1`: on a test workstation with managed v0.7.6, closes no production server; reads installed runtime and uses isolated synthetic LOCALAPPDATA. Checks rejection of same version, tampered ZIP, cancellation, nonzero candidate exit and interruption at confirmation. Requires explicit TEST. Expect UPDATE_FAILURE_TEST_OK. It does not test mid-commit interruption.
- `Test-RollbackDocker.ps1`: on an authorized Windows Docker host with the existing default projectzomboid image, creates an isolated container and synthetic configuration. Read all prompts and verify isolation; confirm TEST, backup 1, ROLLBACK. Expect ROLLBACK_DOCKER_TEST_OK.
- `Test-RecoveryDocker.ps1`: isolated Docker containers with injected local readback faults, actual rollback/deployment logic and verified independent bytes/running state. Confirm TEST. Expect DOCKER_RECOVERY_FAILURE_TEST_OK. No network/production mounts. Not an actual daemon-failure simulation.

Do not alter names/targets or run against a live world, and do not run live CTL deployments concurrently with the Docker fixtures. Retained fixture reports may contain private paths. Review before sharing. Raw private development logs, images and backup data are not included.

## v0.7.6 pre-publication gate

- [x] Windows developer release gate: zero blocking findings.
- [x] Managed regression: 83 passing checks.
- [x] Versioned remote modules, environment, readiness, rollback preview and actual player join.
- [ ] Verify publication settings, enable private vulnerability reporting, and check the intended repository and release asset.

No repeat live deployment or fault injection is required solely for these packaging changes unless a new finding indicates a relevant problem. Prior recovery tests are not new v0.7.6 evidence.
