# ZomboidCTL // Guarded configuration rollback v0.3.2 (Windows PowerShell 5.1)
# Restores only Mods and WorkshopItems from a selected backup. Never restores world files.
[CmdletBinding()]
param([string]$ConfigData,[switch]$SelfTest,[switch]$PreviewOnly,[string]$ReportId)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'ZomboidCTL-Native.ps1')
. (Join-Path $PSScriptRoot 'ZomboidCTL-Deployment.ps1')
. (Join-Path $PSScriptRoot 'ZomboidCTL-Reports.ps1')
function Read-Value([string]$Path,[string]$Key) {
    $lines=@([IO.File]::ReadAllLines($Path) | Where-Object { $_ -match ('^'+[regex]::Escape($Key)+'=') })
    if ($lines.Count -ne 1) { throw "Expected exactly one $Key setting." }
    $lines[0].Substring($Key.Length+1)
}
function New-RollbackConfig([string]$Current,[string]$Target,[string]$Output) {
    if ((Read-Value $Current 'Map') -cne (Read-Value $Target 'Map')) { throw 'MAP_CHANGED: map changes require a separate recovery procedure.' }
    $mods=Read-Value $Target 'Mods'
    $items=Read-Value $Target 'WorkshopItems'
    [void](Read-Value $Current 'Mods'); [void](Read-Value $Current 'WorkshopItems')
    foreach ($id in @($items -split ';' | Where-Object { $_ })) {
        if ($id -notmatch '^\d+$') { throw 'Invalid Workshop ID in target backup.' }
    }
    $found=New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($mod in @($mods -split ';' | Where-Object { $_ })) {
        if ($mod -notmatch '^(?:\\)?[^\\;\r\n]+$') { throw 'Target backup contains malformed or Workshop-qualified Mod IDs; review manually.' }
        if (!$found.Add($mod.TrimStart([char]92))) { throw 'Target backup contains duplicate logical Mod IDs.' }
    }
    $lines=@([IO.File]::ReadAllLines($Current) | ForEach-Object {
        if ($_ -match '^Mods=') { "Mods=$mods" }
        elseif ($_ -match '^WorkshopItems=') { "WorkshopItems=$items" }
        else { $_ }
    })
    [IO.File]::WriteAllLines($Output,[string[]]$lines,[Text.UTF8Encoding]::new($false))
}
# Docker copies can preserve source directory modification times.
# Use the timestamp in a recognized operation name; label unknown names separately.
function Get-BackupOperationTime([string]$Name) {
    $value=$null; $format=$null
    if ($Name -match '^(?:pre-rollback-)?(\d{8}-\d{6})(?:-[0-9a-f]{8})?$') {
        $value=$Matches[1]; $format='yyyyMMdd-HHmmss'
    } elseif ($Name -match '^(\d{4}-\d{2}-\d{2}_\d{6})(?:-[0-9a-f]{8})?$') {
        $value=$Matches[1]; $format='yyyy-MM-dd_HHmmss'
    }
    if ($value) {
        $date=[datetime]::MinValue
        if ([datetime]::TryParseExact($value,$format,[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::None,[ref]$date)) { return $date }
    }
}
function Sort-BackupChoices([object[]]$Choices) {
    $Choices | Sort-Object @{Expression='KnownTime';Descending=$true}, @{Expression='SortTime';Descending=$true}, Name
}
if ($SelfTest) {
    $temp=Join-Path ([IO.Path]::GetTempPath()) ('zctl-test-'+[guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $temp | Out-Null
    try {
        $current=Join-Path $temp 'current.ini'; $target=Join-Path $temp 'target.ini'; $output=Join-Path $temp 'output.ini'
        @('Mods=\A;\B','WorkshopItems=1;2','Map=Muldraugh, KY','TestSetting=keep') | Set-Content $current
        @('Mods=\A','WorkshopItems=1','Map=Muldraugh, KY','TestSetting=old') | Set-Content $target
        New-RollbackConfig $current $target $output
        if ((Read-Value $output 'Mods') -cne '\A' -or (Read-Value $output 'WorkshopItems') -cne '1' -or (Read-Value $output 'TestSetting') -cne 'keep') { throw 'Rollback config test failed' }
        Write-Host '[PASS] Restore only mod settings; preserve unrelated settings' -ForegroundColor Green
        @('Mods=\A','WorkshopItems=1','Map=Other') | Set-Content $target
        try { New-RollbackConfig $current $target $output; throw 'Expected map rejection' } catch { if ($_.Exception.Message -notmatch '^MAP_CHANGED:') { throw } }
        Write-Host '[PASS] Map change rejected' -ForegroundColor Green
        @('Mods=1\A','WorkshopItems=1','Map=Muldraugh, KY') | Set-Content $target
        try { New-RollbackConfig $current $target $output; throw 'Expected malformed ID rejection' } catch { if ($_.Exception.Message -notmatch '^Target backup contains malformed') { throw } }
        Write-Host '[PASS] Malformed backup rejected' -ForegroundColor Green
        $newTime=Get-BackupOperationTime '20261128-121002-f4a9241b'
        $oldTime=Get-BackupOperationTime '20261127-161600-b3784441'
        $legacyTime=Get-BackupOperationTime '2026-11-27_130618-48dc3449'
        if (!$newTime -or !$oldTime -or !$legacyTime -or $newTime -le $oldTime -or $oldTime -le $legacyTime -or
            (Get-BackupOperationTime '20261131-000000-aabbccdd') -or (Get-BackupOperationTime 'unknown-name')) { throw 'Backup timestamp fixture failed.' }
        $ordered=@(Sort-BackupChoices @(
            [pscustomobject]@{Name='old';KnownTime=$true;SortTime=$oldTime},
            [pscustomobject]@{Name='unknown';KnownTime=$false;SortTime=[datetime]::MaxValue},
            [pscustomobject]@{Name='new';KnownTime=$true;SortTime=$newTime}
        ))
        if ($ordered.Count -ne 3 -or $ordered[0].Name -ne 'new' -or $ordered[2].Name -ne 'unknown') { throw 'Backup ordering fixture failed.' }
        Write-Host '[PASS] Recognized operation timestamps order backups before unknown legacy names' -ForegroundColor Green
    } finally { Remove-Item -LiteralPath $temp -Recurse -Force }
    return
}
. (Join-Path $PSScriptRoot 'ZomboidCTL-Config.ps1')
$config=Read-ZctlProfile $ConfigData
$mode=if ($PreviewOnly) {'Preview'} else {'Live'}
$report=New-ZctlOperationReport 'rollback' $mode $ReportId $config
$report.Details=[pscustomobject]@{SelectedBackup=$null; AddedWorkshopItems=@(); RemovedWorkshopItems=@(); OriginalWorkshopCount=$null; ProposedWorkshopCount=$null; OriginalModCount=$null; ProposedModCount=$null}
try {
    $root=Get-ZctlServerRoot $config
    $container=$config.ContainerName
    $remote=$config.ContainerConfigRoot
    $name=$config.ServerIniName
    $report.Phase='DOCKER_CLI'
    $docker=Get-ZctlDockerExe $config
    function Run-Docker {
        $limit=if ($args[0] -eq 'cp') { 1800 } else { 180 }
        $result=Invoke-ZctlNative $docker ([string[]]$args) $limit ('docker '+$args[0])
        if ($result.Err) { Write-Host $result.Err.TrimEnd() -ForegroundColor Yellow }
        if ($result.Code -ne 0) { throw "Docker $($args[0]) failed (exit $($result.Code))." }
        if ($result.Out) { $result.Out.TrimEnd() }
    }
    $report.Phase='BACKUP_SELECTION'
    Write-Host '=== ZomboidCTL // Guarded Rollback ===' -ForegroundColor Cyan
    $backupRoot=Join-Path $root 'Backups'
    if (!(Test-Path -LiteralPath $backupRoot -PathType Container)) { throw 'No backup directory found.' }
    $eligible=@(Get-ChildItem -LiteralPath $backupRoot -Directory | ForEach-Object {
        $ini=Join-Path $_.FullName "Server\$name"
        if (Test-Path -LiteralPath $ini -PathType Leaf) {
            $time=Get-BackupOperationTime $_.Name
            $known=$null -ne $time
            $sortTime=if ($known) {$time} else {$_.LastWriteTime}
            [pscustomobject]@{ Name=$_.Name; Path=$ini; KnownTime=$known; SortTime=$sortTime }
        }
    })
    $choices=@(Sort-BackupChoices $eligible)
    if (!$choices.Count) { throw 'No eligible full-config backups found.' }
    for ($i=0;$i -lt $choices.Count;$i++) {
        $choice=$choices[$i]
        $label=if ($choice.KnownTime) {'operation time'} else {'modified time only; creation unknown'}
        Write-Host "[$($i+1)] $($choice.Name) | $($choice.SortTime.ToString('yyyy-MM-dd HH:mm:ss')) ($label)"
    }
    $selection=0
    $answer=Read-Host 'Select backup number (0 to cancel)'
    if (![int]::TryParse($answer,[ref]$selection) -or $selection -lt 0 -or $selection -gt $choices.Count) { throw 'Invalid backup selection.' }
    if ($selection -eq 0) { $report.Status='CANCELLED'; return }
    $target=$choices[$selection-1].Path
    $selectedName=$choices[$selection-1].Name
    $report.Details.SelectedBackup=if (Get-BackupOperationTime $selectedName) {$selectedName} else {'UNRECOGNIZED_LEGACY_NAME'}
    $report.Phase='LOCK'
    $lock=Enter-ZctlDeploymentLock $root
    try {
        Assert-ZctlServerBinding $config $root
        $report.Phase='STAGING'
        $run=(Get-Date -Format yyyyMMdd-HHmmss)+'-'+[guid]::NewGuid().ToString('N').Substring(0,8)
        $stage=Join-Path $root "Staging\rollback-$run"
        New-Item -ItemType Directory -Force -Path $stage | Out-Null
        $before=Join-Path $stage 'current.ini'; $draft=Join-Path $stage 'preview.ini'; $targetCopy=Join-Path $stage 'target.ini'
        Copy-Item -LiteralPath $target -Destination $targetCopy
        Run-Docker cp "${container}:${remote}/Server/$name" $before | Out-Host
        $report.Phase='MAP_AND_MOD_VALIDATION'
        New-RollbackConfig $before $targetCopy $draft
        $currentItems=@((Read-Value $before 'WorkshopItems') -split ';' | Where-Object { $_ })
        $proposedItems=@((Read-Value $draft 'WorkshopItems') -split ';' | Where-Object { $_ })
        $report.Details.OriginalWorkshopCount=$currentItems.Count
        $report.Details.ProposedWorkshopCount=$proposedItems.Count
        $report.Details.AddedWorkshopItems=@($proposedItems | Where-Object { $_ -match '^\d{1,20}$' -and $currentItems -cnotcontains $_ })
        $report.Details.RemovedWorkshopItems=@($currentItems | Where-Object { $_ -match '^\d{1,20}$' -and $proposedItems -cnotcontains $_ })
        $report.Details.OriginalModCount=@((Read-Value $before 'Mods') -split ';' | Where-Object { $_ }).Count
        $report.Details.ProposedModCount=@((Read-Value $draft 'Mods') -split ';' | Where-Object { $_ }).Count
        foreach ($key in @('Mods','WorkshopItems')) {
            Write-Host "CURRENT  $key=$(Read-Value $before $key)"
            Write-Host "PROPOSED $key=$(Read-Value $draft $key)" -ForegroundColor Cyan
        }
        if ((Read-Value $before 'Mods') -ceq (Read-Value $draft 'Mods') -and (Read-Value $before 'WorkshopItems') -ceq (Read-Value $draft 'WorkshopItems')) {
            $report.Status='NO_CHANGES'; Write-Host 'No changes needed. Server left untouched.'; return
        }
        if ($PreviewOnly) { $report.Status='PREVIEW'; $report.Phase='FINISHED'; Write-Host 'Preview only. No changes to live server.'; return }
        Write-Warning 'Restoring mod settings may affect a world played with newer mods. This is NOT a save-game restore. Disconnect all players before continuing.'
        $report.Phase='CONFIRMATION'
        if ((Read-Host 'Type ROLLBACK to stop server, back up current world/config, and restore mod lists') -cne 'ROLLBACK') { $report.Status='CANCELLED'; Write-Host 'Cancelled; no live changes.'; return }
        $state=[string](Run-Docker inspect --format '{{.State.Running}}' $container)
        if ($state -cnotin @('true','false')) { throw 'Unexpected Docker running state; rollback cancelled.' }
        $running=$state -ceq 'true'
        $recovery=Join-Path $backupRoot "pre-rollback-$run"
        $touched=$false; $stopped=$false; $original=$null
        $destination="${container}:${remote}/Server/$name"
        $copy={param($from,$to) Run-Docker cp $from $to}
        $start={ Run-Docker start $container }
        try {
            if ($running) {
                $report.Phase='STOP'; $report.ContainerAction='STOP_REQUESTED'
                Run-Docker stop -t 60 $container | Out-Host; $stopped=$true
                $report.ContainerAction='STOPPED'
            } else { $report.ContainerAction='ALREADY_STOPPED' }
            $report.Phase='BACKUP'; $report.BackupId="pre-rollback-$run"
            Run-Docker cp "${container}:$remote" $recovery | Out-Host
            $original=Join-Path $recovery "Server\$name"
            if (!(Test-Path -LiteralPath $original -PathType Leaf)) { throw 'Fresh backup verification failed.' }
            foreach ($key in @('Mods','WorkshopItems','Map')) {
                if ((Read-Value $original $key) -cne (Read-Value $before $key)) { throw "Live $key changed since preview; retry with fresh evidence." }
            }
            $report.BackupSettingsVerified=$true
            $report.Phase='WRITE'
            $output=Join-Path $stage 'rollback.ini'
            New-RollbackConfig $original $targetCopy $output
            $touched=$true
            $report.ConfigurationWrite='UNVERIFIED'
            Copy-ZctlVerifiedIni $output $destination (Join-Path $stage 'verify.ini') $copy
            $report.ConfigurationWrite='VERIFIED'
            Write-Host "Verified configuration rollback. Recovery backup: $recovery" -ForegroundColor Green
        } catch {
            $failure=$_
            if ($failure.Exception -is [TimeoutException]) {
                Write-Warning "Uncertain Docker operation. Do not retry automatically. Recovery path: $recovery"
                throw $failure
            }
            try {
                $report.Phase='RECOVERY'
                if ($touched) { $report.ConfigurationWrite='RECOVERY_UNVERIFIED' }
                if ($stopped) { $report.ContainerAction='RECOVERY_START_PENDING' }
                Restore-ZctlFailedDeployment $touched $stopped $original $destination (Join-Path $stage 'undo-verify.ini') $copy $start
                if ($touched) { $report.ConfigurationWrite='RESTORED_VERIFIED' }
                if ($stopped) { $report.ContainerAction='RECOVERY_START_COMMAND_SUCCEEDED' }
            } catch { Write-Warning "Emergency recovery failed. Inspect server and backup at $recovery; do not start blindly." }
            throw $failure
        }
        if ($running) {
            $report.Phase='START'; $report.ContainerAction='START_REQUESTED'
            try { Run-Docker start $container | Out-Host; $report.ContainerAction='START_COMMAND_SUCCEEDED' } catch { Write-Warning "Rollback config was verified, but startup command failed. Recovery backup: $recovery"; throw }
            Write-Host 'Server start requested; run readiness verification and test a player connection.' -ForegroundColor Green
        } else { Write-Host 'Server was stopped before rollback and remains stopped.' }
        $report.Status='ROLLED_BACK'; $report.Phase='FINISHED'
    } finally { Exit-ZctlDeploymentLock $lock }
} catch {
    $report.Status='FAILED'
    $report.ErrorType=$_.Exception.GetType().Name
    throw
} finally {
    Complete-ZctlOperationReport $report $config
}
