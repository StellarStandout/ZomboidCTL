# Exercise the real rollback module against a disposable Docker container.
[CmdletBinding()]
param([string]$ImageFrom='projectzomboid')
$ErrorActionPreference='Stop'
if ($PSVersionTable.PSEdition -ne 'Desktop' -or $PSVersionTable.PSVersion -lt [version]'5.1') {
    throw 'Run in Windows PowerShell 5.1.'
}
$release=Join-Path (Split-Path -Parent $PSScriptRoot) 'release'
. (Join-Path $release 'ZomboidCTL-Config.ps1')
. (Join-Path $release 'ZomboidCTL-Native.ps1')
. (Join-Path $release 'ZomboidCTL-Reports.ps1')
$id=[guid]::NewGuid().ToString('N').Substring(0,12)
$c=New-ZctlProfile
$c.Role='Server'
$c.ServerRoot="GameServers/ZomboidCTL-Rollback-Test-$id"
$c.ContainerName="zctl-rollback-test-$id"
$c.ContainerConfigRoot='/zctl-test-config'
$c.ServerIniName='zctl-test.ini'
$c.ServerWorkshopRoot='/zctl-test-workshop'
$root=Get-ZctlServerRoot $c
$c.ReportDirectory=Join-Path $root 'Reports'
Assert-ZctlProfile $c
$docker=Get-ZctlDockerExe $c
function Run-FixtureDocker {
    $result=Invoke-ZctlNative $docker ([string[]]$args) 180 ('fixture docker '+$args[0])
    if ($result.Code -ne 0) { throw "Docker $($args[0]) failed: $($result.Err)" }
    $result.Out.Trim()
}
if ($ImageFrom -notmatch '^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}$') { throw 'Invalid source container name.' }
$image=Run-FixtureDocker inspect --type container --format '{{.Image}}' $ImageFrom
if ($image -notmatch '^sha256:[a-f0-9]{64}$') { throw 'Could not identify the existing image.' }
Write-Host "Isolated test container: $($c.ContainerName)"
Write-Host "Test directory: $root"
Write-Host "Only the image ID is read from $ImageFrom. No game ports, network, production mounts, profile or world."
if ((Read-Host 'Type TEST to create the disposable fixture') -cne 'TEST') { return }
if (Test-Path -LiteralPath $root) { throw 'Fixture directory already exists.' }
$backupName=(Get-Date -Format yyyyMMdd-HHmmss)+'-'+$id.Substring(0,8)
$backupDir=Join-Path $root "Backups\$backupName\Server"
New-Item -ItemType Directory -Path $backupDir | Out-Null
$encoding=[Text.UTF8Encoding]::new($false)
$target=Join-Path $backupDir $c.ServerIniName
$before=Join-Path $root 'current.ini'
$expected=Join-Path $root 'expected.ini'
$after=Join-Path $root 'actual.ini'
[IO.File]::WriteAllLines($target,[string[]]@('Mods=\ZctlBaseline','WorkshopItems=1','Map=Muldraugh, KY','TestSetting=old'),$encoding)
[IO.File]::WriteAllLines($before,[string[]]@('Mods=\ZctlBaseline;\ZctlTrial','WorkshopItems=1;2','Map=Muldraugh, KY','TestSetting=keep'),$encoding)
[IO.File]::WriteAllLines($expected,[string[]]@('Mods=\ZctlBaseline','WorkshopItems=1','Map=Muldraugh, KY','TestSetting=keep'),$encoding)
$containerId=$null
try {
    $containerId=Run-FixtureDocker run --detach --pull=never --name $c.ContainerName --network none --entrypoint /bin/sh --user 0 $image -c 'while :; do sleep 60; done'
    if ($containerId -notmatch '^[a-f0-9]{64}$') { throw 'Unexpected fixture container ID.' }
    $folder="$($c.ContainerConfigRoot)/Server"
    $destination="${containerId}:${folder}/$($c.ServerIniName)"
    Run-FixtureDocker exec $containerId mkdir -p $folder | Out-Null
    Run-FixtureDocker cp $before $destination | Out-Null
    Write-Host 'Choose backup 1 and type ROLLBACK in the following disposable fixture.' -ForegroundColor Cyan
    $ps=Join-Path $PSHOME 'powershell.exe'
    $reportId=New-ZctlReportId
    & $ps -NoProfile -ExecutionPolicy Bypass -File (Join-Path $release 'ZomboidCTL-Rollback-v0.3.2.ps1') -ConfigData (ConvertTo-ZctlConfigData $c) -ReportId $reportId
    if ($LASTEXITCODE -ne 0) { throw 'Rollback module failed.' }
    Run-FixtureDocker cp $destination $after | Out-Null
    if ((Get-FileHash $after).Hash -ne (Get-FileHash $expected).Hash) { throw 'Restored configuration did not match expected bytes.' }
    $recovery=@(Get-ChildItem -LiteralPath (Join-Path $root 'Backups') -Directory -Filter 'pre-rollback-*')
    if ($recovery.Count -ne 1) { throw 'Expected one new recovery backup.' }
    $recoveryIni=Join-Path $recovery[0].FullName "Server\$($c.ServerIniName)"
    if ((Get-FileHash $recoveryIni).Hash -ne (Get-FileHash $before).Hash) { throw 'Recovery backup did not match original bytes.' }
    if ((Run-FixtureDocker inspect --format '{{.State.Running}}' $containerId) -ne 'true') { throw 'Fixture did not return to running state.' }
    $reportPath=Join-Path $c.ReportDirectory (Get-ZctlReportName 'rollback' $reportId)
    $report=Read-ZctlOperationReport $reportPath (New-ZctlOperationReport 'rollback' 'Live' $reportId $c)
    if ($report.Status -ne 'ROLLED_BACK' -or $report.ConfigurationWrite -ne 'VERIFIED' -or
        !$report.BackupSettingsVerified -or $report.ContainerAction -ne 'START_COMMAND_SUCCEEDED') {
        throw 'Rollback report did not match independently verified results.'
    }
    Run-FixtureDocker rm -f -v $containerId | Out-Null
    Write-Host 'ROLLBACK_DOCKER_TEST_OK: config restored, unrelated setting preserved, recovery backup verified, running state restored.' -ForegroundColor Green
    Write-Host "Fixture removed. Test files retained: $root"
} catch {
    Write-Warning "Fixture test failed or was cancelled. Inspect only $($c.ContainerName) and $root; live server is not the test target."
    throw
}
