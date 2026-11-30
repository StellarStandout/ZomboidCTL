# ZomboidCTL 0.7.6 developer fixture. Windows PowerShell 5.1.
# Actual updater, isolated LOCALAPPDATA in child processes, synthetic ZIPs.
# Never launch a game, provision SSH, access Docker, or change the installed app.
[CmdletBinding()]
param()
$ErrorActionPreference='Stop'
if ($PSVersionTable.PSEdition -ne 'Desktop' -or $PSVersionTable.PSVersion -lt [version]'5.1') {
    throw 'Run with Windows PowerShell 5.1.'
}

# Obtain the already trusted updater from the installed 0.7.6 release.
$installedRoot=Join-Path $env:LOCALAPPDATA 'ZomboidCTL'
$installedStatePath=Join-Path $installedRoot 'active-release.json'
$installedState=Get-Content -LiteralPath $installedStatePath -Raw | ConvertFrom-Json
if ($installedState.SchemaVersion -ne 1 -or [string]$installedState.Active -cnotmatch '^0\.7\.6-[a-f0-9]{12}$') {
    throw 'This fixture requires a managed ZomboidCTL v0.7.6 installation.'
}
$installedRelease=Join-Path (Join-Path $installedRoot 'releases') $installedState.Active
$updater=Join-Path $installedRelease 'ZomboidCTL-Updater.ps1'
. $updater
$null=Read-ZctlPackage $installedRelease

$runId=(Get-Date -Format 'yyyyMMdd-HHmmss')+'-'+[guid]::NewGuid().ToString('N').Substring(0,12)
$fixture=Join-Path ([IO.Path]::GetTempPath()) ('zctl-update-failure-'+$runId)
$local=Join-Path $fixture 'LocalAppData'
$root=Join-Path $local 'ZomboidCTL'
$releases=Join-Path $root 'releases'
$baselineId='0.7.6-000000000001'
$baseline=Join-Path $releases $baselineId
$worker=Join-Path $fixture 'worker.ps1'
$marker=Join-Path $fixture 'candidate-executed.txt'
$ready=Join-Path $fixture 'ready-to-interrupt.txt'
$ps=Join-Path $PSHOME 'powershell.exe'
$reportDir=Join-Path $HOME 'Downloads\ZomboidLogs'
$report=Join-Path $reportDir ('update-failure-'+$runId+'.txt')
Write-Host "Disposable fixture: $fixture" -ForegroundColor Cyan
Write-Host 'The installed 0.7.6 release is read only. No SSH, Docker or Steam operations.'
if ((Read-Host 'Type TEST to run isolated negative-path checks') -cne 'TEST') { return }

$lines=New-Object 'System.Collections.Generic.List[string]'
function Add-FixtureLine([string]$Text) {
    $lines.Add($Text)
    Write-Host $Text
}
function Get-WorkerArguments([string]$Package,[string]$Answer) {
    @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',$worker,
        '-Updater',$updater,'-FixtureLocal',$local,'-Package',$Package,'-Answer',$Answer,
        '-Marker',$marker,'-Ready',$ready)
}
function Assert-FixtureBaseline([switch]$AllowOrphanStage) {
    foreach ($path in $hashes.Keys) {
        if (!(Test-Path -LiteralPath $path -PathType Leaf) -or
            (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -cne $hashes[$path]) {
            throw "Baseline unexpectedly changed: $path"
        }
    }
    # The installed application's pointer and any existing profile/settings
    # are checked read-only; their contents are never sent to the fixture.
    foreach ($path in $installedHashes.Keys) {
        if (!(Test-Path -LiteralPath $path -PathType Leaf) -or
            (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -cne $installedHashes[$path]) {
            throw 'The actual installed application state changed during the fixture. Stop testing.'
        }
    }
    $dirs=@(Get-ChildItem -LiteralPath $releases -Directory)
    $promoted=@($dirs | Where-Object Name -notlike 'staging-*')
    if ($promoted.Count -ne 1 -or $promoted[0].Name -cne $baselineId) {
        throw 'An unexpected release was promoted.'
    }
    if (!$AllowOrphanStage -and @($dirs | Where-Object Name -like 'staging-*').Count) {
        throw 'An unsuccessful graceful operation left a staging directory.'
    }
    # Successful acquisition proves that the worker released its update lock.
    $lock=[IO.File]::Open((Join-Path $root 'app-update.lock'),[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
    $lock.Dispose()
}
function Invoke-FixtureCase([string]$Name,[string]$Package,[string]$Answer,[int]$ExpectedCode,[string]$ExpectedText,[bool]$ShouldExecute) {
    if (Test-Path -LiteralPath $marker) { Remove-Item -LiteralPath $marker -Force }
    $r=Invoke-ZctlNative -Exe $ps -Arguments (Get-WorkerArguments $Package $Answer) -TimeoutSeconds 60 -Label "Fixture $Name"
    if ($r.Code -ne $ExpectedCode -or ($r.Out+[Environment]::NewLine+$r.Err) -notlike "*$ExpectedText*") {
        throw "$Name returned unexpected result (exit $($r.Code)): $($r.Out) $($r.Err)"
    }
    if ((Test-Path -LiteralPath $marker -PathType Leaf) -ne $ShouldExecute) {
        throw "$Name executed or failed to execute the candidate unexpectedly."
    }
    Assert-FixtureBaseline
    Add-FixtureLine "[PASS] $Name; active release, profile, settings, files and lock verified."
}

$success=$false
$started=[DateTime]::UtcNow
try {
    if (Test-Path -LiteralPath $fixture) { throw 'Fixture directory already exists.' }
    New-Item -ItemType Directory -Path $baseline,(Join-Path $root 'bin') -Force | Out-Null
    Copy-ZctlPackage $installedRelease $baseline
    $null=Read-ZctlPackage $baseline
    Copy-Item -LiteralPath (Join-Path $baseline 'ZomboidCTL-Launch.ps1') -Destination (Join-Path $root 'bin\ZomboidCTL-Launch.ps1')
    Set-ZctlState $root $baselineId ''
    [IO.File]::WriteAllText((Join-Path $root 'profile.json'),'{"fixture":"profile; do not change"}')
    [IO.File]::WriteAllText((Join-Path $root 'settings.json'),'{"fixture":"settings; do not change"}')
    $installedHashes=@{}
    foreach ($path in @($installedStatePath,(Join-Path $installedRoot 'profile.json'),(Join-Path $installedRoot 'settings.json'))) {
        if (Test-Path -LiteralPath $path -PathType Leaf) {
            $installedHashes[$path]=(Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
        }
    }
    $hashes=@{}
    foreach ($file in @(Get-ChildItem -LiteralPath $root -File -Recurse)) {
        $hashes[$file.FullName]=(Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash
    }

    # Child has its own process environment. Override only the confirmation
    # input; the actual updater and its filesystem/locking logic execute.
    @'
param([string]$Updater,[string]$FixtureLocal,[string]$Package,[string]$Answer,[string]$Marker,[string]$Ready)
$ErrorActionPreference='Stop'
try {
    $env:LOCALAPPDATA=$FixtureLocal
    $env:ZCTL_FIXTURE_MARKER=$Marker
    . $Updater
    if ((Get-ZctlRoot) -cne (Join-Path $FixtureLocal 'ZomboidCTL')) { throw 'Fixture root mismatch.' }
    function Read-Host([string]$Prompt) {
        if ($Prompt -notlike 'Type INSTALL*') { throw 'Unexpected confirmation prompt.' }
        if ($Answer -eq 'INTERRUPT') {
            [IO.File]::WriteAllText($Ready,'awaiting confirmation')
            Start-Sleep -Seconds 60
            throw 'The fixture worker was not interrupted.'
        }
        return $Answer
    }
    $entry=Install-ZctlRelease -Source $Package
    if ($entry) { throw 'A fixture unexpectedly activated a candidate.' }
    [Console]::Out.WriteLine('FIXTURE_CANCELLED')
    exit 0
} catch {
    [Console]::Error.WriteLine($_.Exception.Message)
    exit 17
}
'@ | Set-Content -LiteralPath $worker -Encoding UTF8

    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $sameZip=Join-Path $fixture 'same-version.zip'
    [IO.Compression.ZipFile]::CreateFromDirectory($baseline,$sameZip)
    $packageDir=Join-Path $fixture 'synthetic-candidate'
    New-Item -ItemType Directory -Path $packageDir | Out-Null
    # Fictional version, never distribute or install on a real application.
    $entry='ZomboidCTL-v99.0.0.ps1'
    $body=@'
param([switch]$ReleaseCheck)
if (!$ReleaseCheck -or !$env:ZCTL_FIXTURE_MARKER) { exit 8 }
[IO.File]::WriteAllText($env:ZCTL_FIXTURE_MARKER,'candidate ran')
Write-Output 'ZCTL_RELEASE_CHECK_OK'
exit 7
'@
    Set-Content -LiteralPath (Join-Path $packageDir $entry) -Value $body -Encoding ASCII
    foreach ($name in @('ZomboidCTL-Updater.ps1','ZomboidCTL-Launch.ps1','Install-ZomboidCTL.ps1')) {
        Set-Content -LiteralPath (Join-Path $packageDir $name) -Value '# inert fixture only' -Encoding ASCII
    }
    Set-Content -LiteralPath (Join-Path $packageDir 'Install-ZomboidCTL.cmd') -Value '@echo off' -Encoding ASCII
    $files=@(foreach ($file in @(Get-ChildItem -LiteralPath $packageDir -File)) {
        [pscustomobject]@{Name=$file.Name; SHA256=(Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash}
    })
    [pscustomobject]@{SchemaVersion=1;Product='ZomboidCTL';Version='99.0.0';EntryPoint=$entry;Files=$files} |
        ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $packageDir 'manifest.json') -Encoding UTF8
    $null=Read-ZctlPackage $packageDir
    $validZip=Join-Path $fixture 'synthetic-valid.zip'
    [IO.Compression.ZipFile]::CreateFromDirectory($packageDir,$validZip)
    Add-Content -LiteralPath (Join-Path $packageDir $entry) -Value '# intentional byte change'
    $badZip=Join-Path $fixture 'synthetic-corrupt.zip'
    [IO.Compression.ZipFile]::CreateFromDirectory($packageDir,$badZip)

    Add-FixtureLine "ZomboidCTL 0.7.6 isolated update failure test | $env:COMPUTERNAME"
    Add-FixtureLine "Run: $runId"
    Invoke-FixtureCase -Name 'Same-version update rejected' -Package $sameZip -Answer INSTALL -ExpectedCode 17 -ExpectedText 'is not newer than active' -ShouldExecute $false
    Invoke-FixtureCase -Name 'Altered package rejected before execution' -Package $badZip -Answer INSTALL -ExpectedCode 17 -ExpectedText 'SHA256 mismatch' -ShouldExecute $false
    Invoke-FixtureCase -Name 'Cancelled confirmation does not run candidate' -Package $validZip -Answer CANCEL -ExpectedCode 0 -ExpectedText 'FIXTURE_CANCELLED' -ShouldExecute $false
    Invoke-FixtureCase -Name 'Nonzero candidate exit rejects activation' -Package $validZip -Answer INSTALL -ExpectedCode 17 -ExpectedText 'Candidate release did not pass validation' -ShouldExecute $true

    Remove-Item -LiteralPath $marker -Force
    # Kill exactly our test child after it reaches the pre-activation
    # confirmation boundary. Never kill a real ZCTL, Docker or game process.
    $info=[Diagnostics.ProcessStartInfo]::new()
    $info.FileName=$ps
    $info.Arguments=(Get-WorkerArguments $validZip INTERRUPT | ForEach-Object { ConvertTo-ZctlNativeArgument $_ }) -join ' '
    $info.UseShellExecute=$false
    $info.CreateNoWindow=$true
    $process=[Diagnostics.Process]::new()
    $process.StartInfo=$info
    $workerStarted=$false
    try {
        if (!$process.Start()) { throw 'Could not start the interruption fixture.' }
        $workerStarted=$true
        $clock=[Diagnostics.Stopwatch]::StartNew()
        while (!(Test-Path -LiteralPath $ready -PathType Leaf) -and !$process.HasExited -and $clock.Elapsed.TotalSeconds -lt 30) {
            Start-Sleep -Milliseconds 100
        }
        if (!(Test-Path -LiteralPath $ready -PathType Leaf) -or $process.HasExited) { throw 'Worker did not reach the expected confirmation boundary.' }
        $process.Kill()
        if (!$process.WaitForExit(10000)) { throw 'Fixture worker did not terminate.' }
    } finally {
        try { if ($workerStarted -and !$process.HasExited) { $process.Kill(); $null=$process.WaitForExit(10000) } }
        finally { $process.Dispose() }
    }
    if (Test-Path -LiteralPath $marker) { throw 'Interrupted worker executed the candidate.' }
    Assert-FixtureBaseline -AllowOrphanStage
    if (@(Get-ChildItem -LiteralPath $releases -Directory -Filter 'staging-*').Count -ne 1) {
        throw 'Expected exactly one interrupted staging directory.'
    }
    Add-FixtureLine '[PASS] Abrupt interruption at confirmation; active state preserved and lock released.'
    Add-FixtureLine 'Interrupted staging may remain; it is contained inside this disposable fixture.'
    $success=$true
    Add-FixtureLine 'UPDATE_FAILURE_TEST_OK'
} catch {
    Add-FixtureLine "UPDATE_FAILURE_TEST_FAILED: $($_.Exception.Message)"
} finally {
    Add-FixtureLine "Duration seconds: $([Math]::Round(([DateTime]::UtcNow-$started).TotalSeconds,2))"
    if ($success) {
        Remove-Item -LiteralPath $fixture -Recurse -Force -ErrorAction SilentlyContinue
        if (Test-Path -LiteralPath $fixture) { Add-FixtureLine "Fixture cleanup incomplete; retained at $fixture" }
    } else {
        Add-FixtureLine "Fixture retained for inspection: $fixture"
    }
    New-Item -ItemType Directory -Path $reportDir -Force | Out-Null
    $lines | Set-Content -LiteralPath $report -Encoding UTF8
    Write-Host "Report: $report"
}
if (!$success) { exit 1 }
