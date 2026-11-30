# Developer-only fault injection: actual rollback module, synthetic INI,
# disposable Docker containers, fault at the copied native adapter boundary.
[CmdletBinding()]
param([string]$ImageFrom='projectzomboid',[string]$ReleaseDirectory)
$ErrorActionPreference='Stop'
if ($PSVersionTable.PSEdition -ne 'Desktop' -or $PSVersionTable.PSVersion -lt [version]'5.1') { throw 'Use Windows PowerShell 5.1.' }
if (!$ReleaseDirectory) { $ReleaseDirectory=Join-Path (Split-Path -Parent $PSScriptRoot) 'release' }
$release=(Resolve-Path -LiteralPath $ReleaseDirectory).ProviderPath
. (Join-Path $release 'ZomboidCTL-Updater.ps1')
$manifest=Read-ZctlPackage $release
if ($manifest.Version -cne '0.7.6') { throw 'This fixture requires v0.7.6 release files.' }
. (Join-Path $release 'ZomboidCTL-Config.ps1')
. (Join-Path $release 'ZomboidCTL-Reports.ps1')
$docker=Get-ZctlDockerExe (New-ZctlProfile)
function Invoke-FixtureDocker {
    $r=Invoke-ZctlNative -Exe $docker -Arguments ([string[]]$args) -TimeoutSeconds 180 -Label ('fixture docker '+$args[0])
    if ($r.Code -ne 0) { throw "Docker $($args[0]) failed: $($r.Err)" }
    $r.Out.Trim()
}
if ($ImageFrom -cnotmatch '^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}$') { throw 'Invalid image source container name.' }
$image=Invoke-FixtureDocker inspect --type container --format '{{.Image}}' $ImageFrom
if ($image -cnotmatch '^sha256:[a-f0-9]{64}$') { throw 'Unexpected Docker image ID.' }
$id=[guid]::NewGuid().ToString('N').Substring(0,12)
$run=New-ZctlReportId
$reportDir=Join-Path $HOME 'Downloads\ZomboidLogs'
$reportPath=Join-Path $reportDir ('docker-recovery-'+$run+'.txt')
$lines=New-Object 'System.Collections.Generic.List[string]'
function Add-TestLine([string]$Text) { $lines.Add($Text); Write-Host $Text }

# Only this test copy is instrumented. The actual rollback, reports, and
# shared deployment code are copied verbatim from the verified release.
$instrumentation=@'

# TEST-ONLY adapter. Permit only the explicitly named fixture target.
$script:ZctlFixtureNativeRunner=${function:Invoke-ZctlNative}
function Invoke-ZctlNative {
    param([string]$Exe,[string[]]$Arguments,[int]$TimeoutSeconds=45,[string]$Label='Native command')
    $name=$env:ZCTL_FIXTURE_CONTAINER
    $root=$env:ZCTL_FIXTURE_ROOT
    if ($name -cnotmatch '^zctl-recovery-test-[a-f0-9]{12}-[12]$' -or !$root -or $Exe -cne $env:ZCTL_FIXTURE_DOCKER) {
        throw 'Fault injector refused unrecognized target.'
    }
    $prefix=$name+':'
    $ini=$prefix+'/zctl-test-config/Server/zctl-test.ini'
    $dir=$prefix+'/zctl-test-config'
    if ($Arguments[0] -eq 'cp') {
        if ($Arguments.Count -ne 3) { throw 'Unexpected fixture copy syntax.' }
        $from=$Arguments[1]; $to=$Arguments[2]
        if ($from -cin @($ini,$dir) -and $to -cnotin @($ini,$dir)) { $localPath=$to }
        elseif ($to -ceq $ini -and $from -cnotin @($ini,$dir)) { $localPath=$from }
        else { throw 'Fixture copy refused non-fixture container path.' }
        $full=[IO.Path]::GetFullPath($localPath)
        if (!$full.StartsWith(([IO.Path]::GetFullPath($root).TrimEnd('\')+'\'),[StringComparison]::OrdinalIgnoreCase)) {
            throw 'Fixture copy refused path outside its root.'
        }
    } elseif ($Arguments[0] -in @('inspect','stop','start')) {
        if ($Arguments[-1] -cne $name) { throw 'Fixture refused non-fixture container command.' }
    } else { throw 'Unexpected fixture Docker operation.' }

    $result=& $script:ZctlFixtureNativeRunner -Exe $Exe -Arguments $Arguments -TimeoutSeconds $TimeoutSeconds -Label $Label
    if ($result.Code -eq 0 -and $Arguments[0] -eq 'cp' -and $Arguments[1] -ceq $ini) {
        $leaf=[IO.Path]::GetFileName($Arguments[2])
        if ($leaf -ceq 'verify.ini' -or ($leaf -ceq 'undo-verify.ini' -and $env:ZCTL_FIXTURE_MODE -ceq 'RecoveryUnverified')) {
            # Simulate a corrupt readback, not a modification to the real server.
            Add-Content -LiteralPath $Arguments[2] -Value '# synthetic readback mismatch' -Encoding ASCII
            Add-Content -LiteralPath (Join-Path $root 'faults.txt') -Value $leaf -Encoding ASCII
            Write-Host "Fixture injected readback failure: $leaf" -ForegroundColor Yellow
        }
    }
    return $result
}
'@
$workerText=@'
param([string]$Module,[string]$ConfigData,[string]$ReportId,[string]$FixtureContainer,[string]$FixtureRoot,[string]$FixtureDocker,[string]$FixtureMode)
$ErrorActionPreference='Stop'
$env:ZCTL_FIXTURE_CONTAINER=$FixtureContainer
$env:ZCTL_FIXTURE_ROOT=$FixtureRoot
$env:ZCTL_FIXTURE_DOCKER=$FixtureDocker
$env:ZCTL_FIXTURE_MODE=$FixtureMode
function Read-Host([string]$Prompt) {
    if ($Prompt -like 'Select backup number*') { return '1' }
    if ($Prompt -like 'Type ROLLBACK*') { return 'ROLLBACK' }
    throw 'Unexpected fixture prompt.'
}
try {
    & $Module -ConfigData $ConfigData -ReportId $ReportId
    [Console]::Error.WriteLine('Rollback unexpectedly returned without failure.')
    exit 9
} catch {
    [Console]::Error.WriteLine($_.Exception.Message)
    exit 7
}
'@

function Invoke-RecoveryCase([int]$Number,[string]$Mode) {
    $c=New-ZctlProfile
    $c.Role='Server'
    $c.ServerRoot="GameServers/ZomboidCTL-Recovery-Test-$id-$Number"
    $c.ContainerName="zctl-recovery-test-$id-$Number"
    $c.ContainerConfigRoot='/zctl-test-config'
    $c.ServerIniName='zctl-test.ini'
    $c.ServerWorkshopRoot='/zctl-test-workshop'
    $root=Get-ZctlServerRoot $c
    $c.ReportDirectory=Join-Path $root 'Reports'
    $c.DockerExe=$docker
    Assert-ZctlProfile $c
    if (Test-Path -LiteralPath $root) { throw 'Fixture path already exists.' }
    Add-TestLine "Case $Number - $Mode | container: $($c.ContainerName) | files: $root"

    $backupName=(Get-Date -Format yyyyMMdd-HHmmss)+'-'+$id.Substring(0,8)
    $backupDir=Join-Path $root "Backups\$backupName\Server"
    $modules=Join-Path $root 'instrumented-modules'
    New-Item -ItemType Directory -Path $backupDir,$modules | Out-Null
    $original=Join-Path $root 'original.ini'
    $target=Join-Path $backupDir $c.ServerIniName
    $encoding=[Text.UTF8Encoding]::new($false)
    [IO.File]::WriteAllLines($target,[string[]]@('Mods=\ZctlBaseline','WorkshopItems=1','Map=Muldraugh, KY','TestSetting=old'),$encoding)
    [IO.File]::WriteAllLines($original,[string[]]@('Mods=\ZctlBaseline;\ZctlTrial','WorkshopItems=1;2','Map=Muldraugh, KY','TestSetting=keep'),$encoding)
    foreach ($name in @('ZomboidCTL-Rollback-v0.3.2.ps1','ZomboidCTL-Config.ps1','ZomboidCTL-Deployment.ps1','ZomboidCTL-Reports.ps1','ZomboidCTL-Native.ps1')) {
        Copy-Item -LiteralPath (Join-Path $release $name) -Destination (Join-Path $modules $name)
        if ((Get-FileHash -LiteralPath (Join-Path $release $name)).Hash -cne (Get-FileHash -LiteralPath (Join-Path $modules $name)).Hash) {
            throw 'Fixture module copy mismatch.'
        }
    }
    Add-Content -LiteralPath (Join-Path $modules 'ZomboidCTL-Native.ps1') -Value $instrumentation -Encoding ASCII
    $worker=Join-Path $root 'worker.ps1'
    Set-Content -LiteralPath $worker -Value $workerText -Encoding ASCII

    $containerId=$null
    try {
        # Run a shell loop only, never the game's entrypoint. No published
        # ports, network, binds, or production volume references.
        $containerId=Invoke-FixtureDocker run --detach --pull=never --name $c.ContainerName --label "org.zctl.fixture=$id" --network none --entrypoint /bin/sh --user 0 $image -c 'trap ''exit 0'' TERM INT; while :; do sleep 1 & wait $!; done'
        if ($containerId -cnotmatch '^[a-f0-9]{64}$') { throw 'Unexpected fixture container ID.' }
        $inspect=(Invoke-FixtureDocker inspect --format '{{json .}}' $containerId) | ConvertFrom-Json
        if ($inspect.Name -cne ('/'+$c.ContainerName) -or $inspect.Config.Labels.'org.zctl.fixture' -cne $id -or
            $inspect.HostConfig.NetworkMode -cne 'none' -or ($inspect.HostConfig.PortBindings -and @($inspect.HostConfig.PortBindings.PSObject.Properties).Count)) {
            throw 'Fixture isolation verification failed.'
        }
        foreach ($mount in @($inspect.Mounts | Where-Object { $_ })) {
            if ($mount.Type -cne 'volume' -or $mount.Name -cnotmatch '^[a-f0-9]{64}$') { throw 'Unexpected fixture mount.' }
        }
        $folder=$c.ContainerConfigRoot+'/Server'
        $destination="${containerId}:${folder}/$($c.ServerIniName)"
        Invoke-FixtureDocker exec $containerId mkdir -p $folder | Out-Null
        Invoke-FixtureDocker cp $original $destination | Out-Null

        $reportId=New-ZctlReportId
        $ps=Join-Path $PSHOME 'powershell.exe'
        $r=Invoke-ZctlNative -Exe $ps -Arguments @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',$worker,
            '-Module',(Join-Path $modules 'ZomboidCTL-Rollback-v0.3.2.ps1'),'-ConfigData',(ConvertTo-ZctlConfigData $c),
            '-ReportId',$reportId,'-FixtureContainer',$c.ContainerName,'-FixtureRoot',$root,'-FixtureDocker',$docker,'-FixtureMode',$Mode) -TimeoutSeconds 360 -Label 'Disposable rollback failure'
        if ($r.Out) { Add-TestLine $r.Out.TrimEnd() }
        if ($r.Err) { Add-TestLine $r.Err.TrimEnd() }
        if ($r.Code -ne 7 -or $r.Err -notmatch 'INI_READBACK_MISMATCH') { throw "Unexpected rollback result (exit $($r.Code))." }

        $receipt=Read-ZctlOperationReport (Join-Path $c.ReportDirectory (Get-ZctlReportName 'rollback' $reportId)) (New-ZctlOperationReport 'rollback' 'Live' $reportId $c)
        if ($receipt.Status -cne 'FAILED' -or $receipt.Phase -cne 'RECOVERY' -or !$receipt.BackupSettingsVerified) {
            throw 'Failure report does not describe the expected verified backup and recovery phase.'
        }
        $backups=@(Get-ChildItem -LiteralPath (Join-Path $root 'Backups') -Directory -Filter 'pre-rollback-*')
        if ($backups.Count -ne 1) { throw 'Expected exactly one recovery backup.' }
        $backupIni=Join-Path $backups[0].FullName "Server\$($c.ServerIniName)"
        $hash=(Get-FileHash -LiteralPath $original).Hash
        if ((Get-FileHash -LiteralPath $backupIni).Hash -cne $hash) { throw 'Recovery backup does not match original bytes.' }
        $actual=Join-Path $root 'independent-readback.ini'
        Invoke-FixtureDocker cp $destination $actual | Out-Null
        if ((Get-FileHash -LiteralPath $actual).Hash -cne $hash) { throw 'Independent readback does not match original bytes.' }
        $faults=@(Get-Content -LiteralPath (Join-Path $root 'faults.txt'))
        $running=Invoke-FixtureDocker inspect --format '{{.State.Running}}' $containerId
        if ($Mode -ceq 'RecoveryVerified') {
            if ($faults.Count -ne 1 -or $faults[0] -cne 'verify.ini' -or $running -cne 'true' -or
                $receipt.ConfigurationWrite -cne 'RESTORED_VERIFIED' -or $receipt.ContainerAction -cne 'RECOVERY_START_COMMAND_SUCCEEDED') {
                throw 'Verified recovery did not restore running state and report accurately.'
            }
            Add-TestLine '[PASS] Failed write verification: original bytes and backup verified, fixture restarted, FAILED operation report accurately records recovery.'
        } else {
            if ($faults.Count -ne 2 -or $faults[0] -cne 'verify.ini' -or $faults[1] -cne 'undo-verify.ini' -or $running -cne 'false' -or
                $receipt.ConfigurationWrite -cne 'RECOVERY_UNVERIFIED' -or $receipt.ContainerAction -cne 'RECOVERY_START_PENDING') {
                throw 'Unverified recovery did not fail closed.'
            }
            Add-TestLine '[PASS] Failed recovery verification: original bytes independently present, fixture remains stopped, FAILED operation report does not claim verified restoration.'
        }
        # Only remove the exact container ID created in this case.
        if ((Invoke-FixtureDocker inspect --format '{{index .Config.Labels "org.zctl.fixture"}}' $containerId) -cne $id) { throw 'Fixture cleanup identity mismatch.' }
        Invoke-FixtureDocker rm -f -v $containerId | Out-Null
        Add-TestLine "Disposable container removed; synthetic evidence retained: $root"
    } catch {
        Add-TestLine "Fixture retained. Inspect only $($c.ContainerName), not the production container."
        throw
    }
}

Write-Host "Using existing image ID only from $ImageFrom; two isolated containers, synthetic configs, no network or production mounts." -ForegroundColor Cyan
Write-Host 'Do not run concurrent ZCTL server deployments while this fixture uses the normal deployment lock.'
if ((Read-Host 'Type TEST to run the disposable Docker recovery cases') -cne 'TEST') { return }
$success=$false
$started=[DateTime]::UtcNow
try {
    Add-TestLine "ZomboidCTL 0.7.6 isolated Docker recovery | $env:COMPUTERNAME | run $run"
    Invoke-RecoveryCase -Number 1 -Mode RecoveryVerified
    Invoke-RecoveryCase -Number 2 -Mode RecoveryUnverified
    Add-TestLine 'DOCKER_RECOVERY_FAILURE_TEST_OK'
    $success=$true
} catch {
    Add-TestLine "DOCKER_RECOVERY_FAILURE_TEST_FAILED: $($_.Exception.Message)"
} finally {
    Add-TestLine "Duration seconds: $([Math]::Round(([DateTime]::UtcNow-$started).TotalSeconds,2))"
    New-Item -ItemType Directory -Path $reportDir -Force | Out-Null
    $lines | Set-Content -LiteralPath $reportPath -Encoding UTF8
    Write-Host "Report: $reportPath"
}
if (!$success) { exit 1 }
