# ZomboidCTL architecture

## Scope

Windows PowerShell 5.1 CLI for Build 42, Windows Docker host with Linux
Project Zomboid container. Client mode uses Windows OpenSSH; Server mode
executes the same modules locally. pzmod is an optional dependency for
diagnostics, mandatory for imports. No administrator elevation required
by ZomboidCTL itself. Docker access is a privileged capability; use an
account authorized to administer that server.

## Boundaries

- CLI: menus, user confirmation, report presentation, local orchestration.
- Config: schema validation, executable discovery, profile serialization,
  target binding. Profile schema 1 remains unchanged.
- Native: argument quoting, bounded non-interactive child-process calls,
  capture of stdout, stderr, and exit code. No business logic.
- Deployment: exclusive Windows host mutex plus existing per-root file
  lock, verified INI copies, recovery rules. No UI or target discovery.
- Importer/rollback: only server configuration writers; must obtain both
  locks before staging or touching Docker state. Only modify Mods and
  WorkshopItems. Never restore world files automatically.
- Scanners/doctor/diagnostics: read-only on game/container state.
  Diagnostics shares the same log classifier between historical analysis
  and current-instance readiness; unknown error records are evidence for
  review, not automatic blockers. A capped log cannot establish readiness.
  No report proves playability.
- Reports: shared operation identity, safe summary schema, atomic new-file
  writes and result validation. Reports are evidence, not a deployment
  journal or a readiness guarantee. Report save failures never cause a
  retry or change the deployment outcome.
- Setup: explicitly provision immutable versioned remote modules;
  verify every module dependency before running it over SSH.
  Remote module process exit status is shown when available. The SSH
  process exit value is not authoritative for interactive Windows SSH.
  The validated run-specific report is the operation outcome; a missing
  receipt remains UNKNOWN. Wrapper failures use bounded static messages.
- Updater/dispatcher: stage a complete ZIP, validate hashes and syntax,
  execute offline tests, then activate by atomic pointer replacement.
  Application rollback is distinct from server configuration rollback.

## State and ownership

Local app state: %LOCALAPPDATA%\ZomboidCTL. Stable launcher and versioned
release directories; profile and user settings survive upgrades.
Server work root: relative to actual Windows user's home. Each root is
bound to one server configuration. Staging and recovery backups remain
private; server INIs and logs may contain credentials or player data.
Operation summaries stay in the configured report directory in Server
mode. Over SSH they are written under the server work root Reports and
retrieved by a unique run ID. Missing receipts are UNKNOWN, not success.

A host-wide named mutex serializes v0.7+ deployments on the same Windows
machine, even with different working roots/accounts/sessions. The legacy
per-root file lock is retained for interoperability in that root. If
either lock is unavailable or its state is uncertain, fail closed.
This deliberately permits only one deployment per host at a time.
It does not coordinate older versions in other roots, external Docker
commands, native edits, or a Docker daemon shared by multiple hosts.

## Deployment state machine

1. Validate profile and input; take host and root locks.
2. Read live settings into staging. Skip already configured Workshop
   items, require explicit choices for new multi-ID items, and validate
   requested changes. Unknown provider associations are rejected.
3. Preview / cancel makes no live game changes.
4. Explicit live confirmation; stop running container.
5. Copy configuration tree to new recovery location. Check expected INI
   exists and Mods/WorkshopItems/Map have not changed since staging.
6. Write new lists to fresh INI, copy to container, read back, compare
   SHA-256 against the expected bytes.
7. On ordinary failure after possible write, restore original INI and
   verify read-back before any automatic restart. Never restart if
   verification fails. If a Docker operation times out, server state may
   be unknown: do not retry or automatically restart. Inspect manually.
8. On successful import, require explicit startup confirmation; rollback restores
   prior running/stopped state. Release both locks in finally blocks.

The backup copy is not a certified full-world backup or a restore test.
External changes, interrupted commands and process death can leave the
server in an uncertain state; inspect state and retained backup before
retrying. A mutex is not a persistent deployment journal.

## Release rules

- Preserve existing menu numbers, configuration and report schemas.
- Do not ship private profiles, backup data, logs, API keys or SSH keys.
- Treat Workshop data and reports as untrusted input.
- Release hashes detect corruption, not publisher authenticity.
- No arbitrary code/URLs from users are evaluated as commands.
- Keep change sets small, with failing/negative fixtures where practical.
- Run the release check on Windows before activation. A failed test
  blocks activation. Static analysis and disposable-server integration
  tests are separate development gates, not claims of security.
