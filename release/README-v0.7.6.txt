ZOMBOIDCTL v0.7.6 | PUBLIC BETA RELEASE CANDIDATE
========================================
Created and maintained by StellarStandout. Licensed under MIT.
A command-line administration and diagnostics utility for existing
Project Zomboid Build 42 dedicated servers. This package targets
Windows PowerShell 5.1; it is not a game or dedicated server installer.

Read SAFETY-AND-SUPPORT.txt before making live changes. This is a beta,
not a guarantee of compatibility or a stable v1.0 release.

1. Requirements
---------------
- Windows PowerShell 5.1 on your management computer and Docker host.
- An existing, running Linux Project Zomboid container on a Windows
  Docker host. Confirm that the actual game and Workshop build match.
  Build 42.22.2 is the tested game configuration; other Build 42 versions
  are not certified. Native Linux hosts and Build 41 are out of scope.
- Docker CLI and access to the configured container on the server account.
- For remote (Client) mode: working Windows OpenSSH server, SSH/SCP client
  and an authorized Windows account on that server. Confirm the server
  host key independently; configure authentication separately. CTL does
  not install OpenSSH or generate/store passwords or credentials.
- For imports: pzmod, configured separately on the server with its own
  Steam API key. Other features can work without pzmod (PASS_LIMITED).
- For client conflict scanning/comparison: installed Steam Workshop files.
- For the remote platform scan: GNU find with -printf in the container.
- A separate, tested world backup stored outside the live Docker volumes.

2. Install or update
--------------------
Download the flat portable release ZIP from the publisher, not the
GitHub-generated source archive. For an update, select that flat ZIP
in the updater; for a first install, extract it to an empty folder.

Check the portable ZIP against the published SHA-256 in PowerShell
(run from the ZIP download directory):
    Get-FileHash .\ZomboidCTL-v0.7.6-portable-release.zip -Algorithm SHA256
Compare all digits against a checksum obtained independently from the
trusted publisher. A matching hash alone does not establish authenticity.
This release is unsigned. Do not run a package from an untrusted source.

New installation:
- Extract the portable ZIP into a new empty folder.
- Run Install-ZomboidCTL.cmd from that folder. Review the prompts.
- The installer validates release contents and runs offline tests.
  Confirm INSTALL when asked. Decline if the package is not trusted.
- If asked to add the launcher to your user PATH, choose y if desired.
  Open a fresh PowerShell and run zomboidctl. Without PATH, use:
    & "$env:LOCALAPPDATA\ZomboidCTL\bin\zomboidctl.cmd"
- Use the intended Windows user account; no routine elevation required.
  Supply only the permissions necessary for the Docker and SSH tasks.

Existing managed installation:
- Main menu 08 > 4 > 1, then select the portable ZIP (P to enter its path).
- Type INSTALL. Wait for activation and relaunch.
- The active application release changes, not the live game server.
- Same-version installs and downgrades are intentionally rejected.
- An existing v0.7.5 installation may update to v0.7.6 after validation.

v0.7.6 is the public packaging successor to v0.7.5. No deployment
logic changed. Windows validation of the new package is pending;
review the release status before using it on a live server.

3. Configure your own server
----------------------------
First-run wizard or menu 13 > 2. Choose Client for remote Windows Docker,
or Server if Docker is local to the account running CTL.
Example values only (replace with your real configuration):
  SSH target: admin@server.example, port 22
  Server working directory: GameServers/ProjectZomboid
  Container name: projectzomboid
  Configuration root: /project-zomboid-config
  INI filename: servertest.ini
  Server Workshop: /project-zomboid/steamapps/workshop/content/108600
  Game and query ports: match the running server.
  Local Workshop and reports: enter actual Windows drive paths.
Check the image's real mounts and paths instead of assuming these defaults.
Working directory is relative to the server user's home; container paths
must be absolute and contain no spaces. Use one working directory for one
server configuration. Never reuse another server's backups.
Type SAVE after checking the displayed profile. No API key is requested.

For Client mode, use 13 > 3 and type DEPLOY to install the versioned
server modules. This uploads and hash-verifies scripts only; it does not
stop Docker or change game settings. Prior bundles are retained.
If SSH times out, check the host/IP, service and current profile. If the
server IP changes, edit 13 > 2. Stop if the host identity is unexpected.
An SSH key/agent and a DHCP reservation may be configured independently.

4. First-use read-only checks
-----------------------------
07      Regression test: expect 83 checks, exit code 0, ZCTL_RELEASE_CHECK_OK.
13 > 4  Environment: PASS, or PASS_LIMITED for missing optional features.
10 > 1  Readiness: READY_FOR_TEST is evidence of startup, not a player join.
04      Generate fresh conflict report; 05 compares a client to it.
06,09   Collect bounded logs and analyze them; check coverage/age.
12 > 3  Scan installed server Workshop metadata; review advisories.
01      Preview a proposed Workshop import before any live deployment.
11 > 1  Preview a known backup; do not restore an unfamiliar backup.
Preview operations can write staging files and reports, but not live mod
configuration. Do not use live features on your only copy of a world.
Join using the actual game and confirm gameplay before making changes.

5. Live operations (only after safe previews and independent backups)
--------------------------------------------------------------------
Use 02 to import reviewed Workshop items. Pick intended Mod ID variants
explicitly. When all players are disconnected, type APPLY only if the
proposed changes are correct. This can stop the server, copy its config
root and write the mod settings. Start only after successful verification
and the explicit startup prompt. Following logs is optional.
Use 11 > 2 only for intentional configuration rollback, after confirming
the backup identity and proposed settings. Type ROLLBACK only when ready.
This restores mod settings, not the world. See SAFETY-AND-SUPPORT.txt.

6. Find reports and recover the application
-------------------------------------------
The default local report folder is Downloads\ZomboidLogs (13 > 1 shows
the actual folder). Option 07 records regression-*.txt; imports and
rollback record per-operation JSON; environment/readiness save JSON.
06 also collects server logs. Some reports are saved again on the server.
Review all reports for private paths, identifiers, and log content.
08 > 4 > 2 restores the prior local application release when available.
If the menu will not open, use zomboidctl -RecoverPrevious. This does not
restore world files, remove server bundles, or undo a live mod deployment.
The portable installer is the supported beta package; no new graphical
installer or automated uninstaller is included.
