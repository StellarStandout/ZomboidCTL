# Stable ZomboidCTL dispatcher (protocol 1). Relaunch in the current console on exit 75.
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
$ps=Join-Path $PSHOME 'powershell.exe'
$forward=@($args)
try {
    if ($forward.Count -eq 1 -and $forward[0] -ieq '-RecoverPrevious') {
        $state=Get-Content -LiteralPath (Join-Path $root 'active-release.json') -Raw | ConvertFrom-Json
        if ($state.SchemaVersion -ne 1 -or [string]$state.Previous -cnotmatch '^(0|[1-9][0-9]{0,4})\.(0|[1-9][0-9]{0,4})\.(0|[1-9][0-9]{0,4})-[a-f0-9]{12}$') { throw 'No previous managed release available. Use the preserved legacy launcher.' }
        $previousDir=Join-Path (Join-Path $root 'releases') $state.Previous
        . (Join-Path $previousDir 'ZomboidCTL-Updater.ps1')
        $restored=Restore-ZctlRelease
        if (!$restored) { exit 0 }
        $forward=@()
    }
    while ($true) {
        $state=Get-Content -LiteralPath (Join-Path $root 'active-release.json') -Raw | ConvertFrom-Json
        if ($state.SchemaVersion -ne 1 -or [string]$state.Active -cnotmatch '^(0|[1-9][0-9]{0,4})\.(0|[1-9][0-9]{0,4})\.(0|[1-9][0-9]{0,4})-[a-f0-9]{12}$') { throw 'Invalid active release pointer.' }
        $version=($state.Active -split '-')[0]
        $entry=Join-Path (Join-Path (Join-Path $root 'releases') $state.Active) ('ZomboidCTL-v'+$version+'.ps1')
        if (!(Test-Path -LiteralPath $entry -PathType Leaf)) { throw "Active release not found: $entry" }
        $before=$state.Active
        & $ps -NoProfile -ExecutionPolicy Bypass -File $entry -ManagedLaunch @forward
        $code=$LASTEXITCODE
        if ($code -ne 75) { exit $code }
        $after=Get-Content -LiteralPath (Join-Path $root 'active-release.json') -Raw | ConvertFrom-Json
        if ($after.Active -ceq $before) { throw 'Restart requested without a changed active release.' }
        Write-Host 'Relaunching ZomboidCTL...' -ForegroundColor Cyan
    }
} catch {
    Write-Host "Launcher error: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host 'Your previous release folders and original project are unchanged.'
    exit 1
}
