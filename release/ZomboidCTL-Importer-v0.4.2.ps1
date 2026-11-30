# ZomboidCTL v0.4.2 - configurable Workshop importer
# Requires Windows PowerShell 5.1+ and pzmod, configured with a Steam API key.
# pzmod: https://github.com/kldzj/pzmod (MIT, Nikolai Kolodziej).
# No pzmod code is bundled. See upstream LICENSE for third-party terms.
[CmdletBinding()]
param([string]$ConfigData,[string]$ListFile, [switch]$PreviewOnly, [switch]$SelfTest, [ValidateRange(30,3600)][int]$CommandTimeoutSeconds = 180, [ValidateRange(60,7200)][int]$BackupTimeoutSeconds = 1800,[string]$ReportId)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'ZomboidCTL-Native.ps1')
. (Join-Path $PSScriptRoot 'ZomboidCTL-Deployment.ps1')
. (Join-Path $PSScriptRoot 'ZomboidCTL-Reports.ps1')
# Normalize only newly introduced IDs; never rewrite existing entries.
function Normalize-NewMods([string]$oldValue,[string]$newValue,[string]$workshopValue) {
    $old = @($oldValue -split ';' | Where-Object { $_ })
    $items = @($workshopValue -split ';' | Where-Object { $_ })
    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    $result = New-Object 'System.Collections.Generic.List[string]'
    foreach ($entry in @($newValue -split ';' | Where-Object { $_ })) {
        $logical = $null
        if ($entry -match '^(?:([0-9]+)?\\)?([^\\;\r\n]+)$') {
            $prefix = $Matches[1]
            $logical = $Matches[2]
            if ($prefix -and $items -cnotcontains $prefix) {
                throw "INVALID_MOD_ID: Workshop prefix $prefix not present in WorkshopItems."
            }
            if ($logical -ne $logical.Trim() -or [string]::IsNullOrWhiteSpace($logical)) {
                throw "INVALID_MOD_ID: unexpected whitespace in $entry"
            }
        } else { throw "INVALID_MOD_ID: unexpected format $entry" }
        if (!$seen.Add($logical)) { throw "DUPLICATE_MOD_ID: $logical; review staging." }
        if ($old -ccontains $entry) { $result.Add($entry) }
        else { $result.Add(('\' + $logical)) }
    }
    return ($result -join ';')
}
# pzmod's new Build 42 entries identify their Workshop provider by a numeric prefix.
# Existing selections are immutable; a newly proposed variant of an existing item
# may indicate a dependency conflict, so do not silently change it.
function Get-PendingWorkshopItems([string[]]$Requested,[string[]]$Configured) {
    $Requested | Where-Object { $Configured -cnotcontains $_ }
}
function Get-NewModCandidates([string]$OldMods,[string]$DraftMods,[string[]]$OldItems,[string[]]$DraftItems) {
    $old = @($OldMods -split ';' | Where-Object { $_ })
    foreach ($entry in @($DraftMods -split ';' | Where-Object { $_ })) {
        if ($old -ccontains $entry) { continue }
        if ($entry -notmatch '^(\d+)\\([^\\;\r\n]+)$') {
            throw "Cannot identify Workshop provider for new Mod ID: $entry. No live changes."
        }
        $id=$Matches[1]; $mod=$Matches[2]
        if ($DraftItems -cnotcontains $id) { throw "Unknown Workshop provider: $id. No live changes." }
        if ($OldItems -ccontains $id) {
            throw "New Mod ID $mod would alter the existing selection for Workshop $id. Review dependencies separately. No live changes."
        }
        [pscustomobject]@{ WorkshopId=$id; ModId=$mod; Entry=$entry }
    }
}
function Select-ModVariantEntries([object[]]$Candidates,[string]$Selection) {
    if ($Selection -notmatch '^\s*\d+(?:\s*,\s*\d+)*\s*$') {
        throw 'Select one or more variant numbers separated by commas. No live changes.'
    }
    $seen=New-Object 'System.Collections.Generic.HashSet[int]'
    foreach ($part in $Selection.Split(',')) {
        $n=0
        if (![int]::TryParse($part.Trim(),[ref]$n) -or $n -lt 1 -or $n -gt $Candidates.Count -or !$seen.Add($n)) {
            throw 'Invalid or repeated variant number. No live changes.'
        }
        $Candidates[$n-1].Entry
    }
}
function Assert-KnownModConflicts([string[]]$ModIds) {
    # Explicit, tested exclusion. This is not a universal conflict database.
    $exclusive=@{
        Neat_Building=@('Neat_Building_UIOnly','Neat_Building_Railings','Neat_Building_Buildables_SESCompat')
    }
    foreach ($main in $exclusive.Keys) {
        if ($ModIds -contains $main -and @($ModIds | Where-Object { $_ -in $exclusive[$main] }).Count) {
            throw "Conflicting $main variants: review the staging profile manually."
        }
    }
}
if ($SelfTest) {
    $old = '\NeatUI_Framework;\ProximityInventory'
    $items = '3508537032;2847184718;3786120850'
    $expected = $old + ';\TacticalFlashlightAnimationB42'
    $actual = Normalize-NewMods $old ($old + ';3786120850\TacticalFlashlightAnimationB42') $items
    if ($actual -cne $expected) { throw 'COMPAT-001 failed' }
    Write-Host '[PASS] COMPAT-001 qualified Mod ID normalization' -ForegroundColor Green
    $actual = Normalize-NewMods $old $old $items
    if ($actual -cne $old) { throw 'Idempotency test failed' }
    Write-Host '[PASS] Existing Mod IDs preserved' -ForegroundColor Green
    try {
        $null = Normalize-NewMods $old ($old + ';2847184718\ProximityInventory') $items
        throw 'Expected duplicate rejection'
    } catch {
        if ($_.Exception.Message -notmatch '^DUPLICATE_MOD_ID:') { throw }
    }
    Write-Host '[PASS] COMPAT-002 duplicate logical Mod ID rejection' -ForegroundColor Green
    try {
        $null = Normalize-NewMods $old ($old + ';999999\UnknownMod') $items
        throw 'Expected invalid prefix rejection'
    } catch {
        if ($_.Exception.Message -notmatch '^INVALID_MOD_ID:') { throw }
    }
    Write-Host '[PASS] Unknown Workshop prefix rejection' -ForegroundColor Green
    Assert-KnownModConflicts @('Neat_Building_UIOnly','OtherMod')
    $blocked=$false
    try { Assert-KnownModConflicts @('Neat_Building','Neat_Building_Railings') }
    catch { if ($_.Exception.Message -notlike 'Conflicting Neat_Building variants*') { throw }; $blocked=$true }
    if (!$blocked) { throw 'Known variant conflict was not rejected.' }
    Write-Host '[PASS] Known exclusive variant rule' -ForegroundColor Green
    $pending=@(Get-PendingWorkshopItems @('3536052310','3586216562') @('3536052310'))
    if ($pending.Count -ne 1 -or $pending[0] -cne '3586216562') { throw 'Existing Workshop skip test failed.' }
    Write-Host '[PASS] Already configured Workshop IDs skipped' -ForegroundColor Green
    $oldMods='\Neat_Building'
    $draftMods=$oldMods+';3586216562\REORDER_CONTAINERS;3586216562\EURY_CONTAINERS'
    $candidates=@(Get-NewModCandidates $oldMods $draftMods @('3536052310') @('3536052310','3586216562'))
    $selected=@(Select-ModVariantEntries $candidates '2')
    if ($candidates.Count -ne 2 -or $selected.Count -ne 1 -or $selected[0] -cne '3586216562\EURY_CONTAINERS') {
        throw 'Explicit variant selection test failed.'
    }
    if (@(Select-ModVariantEntries $candidates '1, 2').Count -ne 2) { throw 'Multiple selected variants test failed.' }
    foreach ($bad in @('','0','3','1,1','1,abc')) {
        $blocked=$false
        try { $null=Select-ModVariantEntries $candidates $bad } catch { $blocked=$true }
        if (!$blocked) { throw 'Invalid variant selection accepted.' }
    }
    Write-Host '[PASS] Build-specific alternatives require explicit valid selection' -ForegroundColor Green
    $blocked=$false
    try { $null=Get-NewModCandidates $oldMods ($oldMods+';3536052310\Neat_Building_UIOnly') @('3536052310') @('3536052310') }
    catch { $blocked=$true }
    if (!$blocked) { throw 'New variant of existing Workshop item accepted.' }
    $blocked=$false
    try { $null=Get-NewModCandidates $oldMods ($oldMods+';\Unmapped') @('3536052310') @('3536052310','3586216562') }
    catch { $blocked=$true }
    if (!$blocked) { throw 'Unmapped new Mod ID accepted.' }
    Write-Host '[PASS] Existing selections and unknown Workshop providers protected' -ForegroundColor Green
    return
}
. (Join-Path $PSScriptRoot 'ZomboidCTL-Config.ps1')
$config=Read-ZctlProfile $ConfigData
$mode=if ($PreviewOnly) {'Preview'} else {'Live'}
$report=New-ZctlOperationReport 'import' $mode $ReportId $config
$report.Details=[pscustomobject]@{RequestedItems=@(); AddedWorkshopItems=@(); SkippedExisting=0; OriginalWorkshopCount=$null; ProposedWorkshopCount=$null; ProposedModCount=$null}
try {
    $root=Get-ZctlServerRoot $config
    $container=$config.ContainerName
    $remote=$config.ContainerConfigRoot
    $name=$config.ServerIniName
    $report.Phase='DOCKER_CLI'
    $docker=Get-ZctlDockerExe $config
    $report.Phase='PZMOD'
    $pzmod=Get-ZctlPzmodExe $config
    # Log only operation labels/status, never raw output, API keys or configuration.
    $logDir = Join-Path $root 'Logs'
    New-Item -ItemType Directory -Force -Path $logDir | Out-Null
    $logPath = Join-Path $logDir ('zomboidctl-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + [guid]::NewGuid().ToString('N').Substring(0,8) + '.log')
    function Write-Operation([string]$message) {
        try { Add-Content -LiteralPath $logPath -Value ('{0:o} {1}' -f [DateTimeOffset]::Now,$message) -ErrorAction Stop }
        catch { Write-Warning 'Operation log could not be written.' }
    }
    function Invoke-Bounded([string]$exe,[string[]]$commandArgs,[int]$seconds,[string]$label) {
        Write-Operation "BEGIN $label"
        try { $result=Invoke-ZctlNative $exe $commandArgs $seconds $label }
        catch [TimeoutException] { Write-Operation "TIMEOUT $label"; throw }
        $out=$result.Out; $err=$result.Err
        if ($err) { Write-Host $err.TrimEnd() -ForegroundColor Yellow }
        Write-Operation "END $label exit=$($result.Code)"
        if ($result.Code -ne 0) {
            if ($out) { Write-Host $out.TrimEnd() }
            throw "$label failed (exit $($result.Code))."
        }
        # pzmod may return exit 0 despite an unresolved item or dependency.
        # Inspect both streams, because upstream may print diagnostics on either.
        if ($label -eq 'pzmod operation') {
            $diagnostic = "$out`n$err" -replace '\x1B\[[0-?]*[ -/]*[@-~]', ''
            if ($diagnostic -match '(?im)^\s*[1-9][0-9]*\s+error\(s\)') { throw 'pzmod validation reported errors. Live server unchanged.' }
            if ($diagnostic -match '(?im)^\s*(?:could not fetch\s*:|missing\s*:[ \t]*[^\s])') {
                if ($out) { Write-Host $out.TrimEnd() }
                Write-Operation 'IMPORT FAILED unresolved Workshop item or dependency'
                throw 'Import failed: pzmod reported an unresolved Workshop item or dependency. Live server unchanged.'
            }
        }
        if ($out) { $out.TrimEnd() }
    }
    function Run-Docker {
        $limit = $CommandTimeoutSeconds
        if ($args[0] -eq 'cp') { $limit = $BackupTimeoutSeconds }
        Invoke-Bounded $docker ([string[]]$args) $limit ('docker ' + $args[0])
    }
    function Run-Pzmod {
        Invoke-Bounded $pzmod ([string[]]$args) $CommandTimeoutSeconds 'pzmod operation'
    }
    function Read-Setting([string]$path, [string]$key) {
        $matchesFound = @([IO.File]::ReadAllLines($path) | Where-Object { $_ -match ('^' + [regex]::Escape($key) + '=') })
        if ($matchesFound.Count -ne 1) { throw "Expected exactly one $key= line in $path" }
        return $matchesFound[0].Substring($key.Length + 1)
    }
    function Split-Setting([string]$value) {
        $value -split ';' | ForEach-Object { $_.Trim() } | Where-Object { $_ }
    }
    function Assert-Preserved([string]$old, [string]$new, [string]$key) {
        foreach ($entry in @(Split-Setting (Read-Setting $old $key))) {
            if (@(Split-Setting (Read-Setting $new $key)) -cnotcontains $entry) {
                throw "Existing $key entry would change or disappear: $entry. Review staging manually."
            }
        }
    }
    $report.Phase='INPUT'
    Write-Host '=== ZomboidCTL v0.4.2 // Dynamic Workshop importer ===' -ForegroundColor Cyan
    Write-Host '1. Import text file'
    Write-Host '2. Paste Workshop links or numeric IDs'
    Write-Host 'Q. Exit'
    if (!$ListFile) {
        $choice = Read-Host 'Select'
        if ($choice -eq 'Q') { $report.Status='CANCELLED'; return }
        if ($choice -eq '1') { $ListFile = (Read-Host 'Full path to text file on the server').Trim('"') }
        elseif ($choice -eq '2') {
            Write-Host 'Paste one or more lines. Enter a blank line to finish.'
            $inputLines = @()
            while ($true) {
                $line = Read-Host
                if ([string]::IsNullOrWhiteSpace($line)) { break }
                $inputLines += $line
            }
            $raw = $inputLines -join "`n"
        } else { throw 'Invalid option.' }
    }
    if ($ListFile) { $raw = Get-Content -LiteralPath $ListFile -Raw }
    $ids = New-Object 'System.Collections.Generic.List[string]'
    foreach ($line in ($raw -split '\r?\n')) {
        foreach ($m in [regex]::Matches($line, 'https?://steamcommunity\.com/(?:sharedfiles|workshop)/filedetails/?\?(?:[^\s&#]*&)*id=(\d+)(?=$|[\s&#),>])', 'IgnoreCase')) {
            if (!$ids.Contains($m.Groups[1].Value)) { $ids.Add($m.Groups[1].Value) }
        }
        if ($line -match '^\s*\d+(?:[\s,;]+\d+)*\s*$') {
            foreach ($m in [regex]::Matches($line,'\d+')) {
                if (!$ids.Contains($m.Value)) { $ids.Add($m.Value) }
            }
        }
    }
    if ($ids.Count -eq 0) { throw 'No valid Workshop links or numeric IDs found.' }
    if ($ids.Count -gt 100) { throw 'Import limit: 100 items per run. Split larger lists into batches.' }
    foreach ($id in $ids) {
        $numeric = [uint64]0
        if (![uint64]::TryParse($id,[ref]$numeric) -or $numeric -eq 0) { throw "Invalid Workshop ID: $id" }
    }
    $report.Details.RequestedItems=@($ids.ToArray())
    $report.Phase='LOCK'
    Write-Host "Found $($ids.Count) unique Workshop items."
    New-Item -ItemType Directory -Force -Path $root | Out-Null
    $lock=Enter-ZctlDeploymentLock $root
    try {
        Assert-ZctlServerBinding $config $root
        $report.Phase='STAGING'
        Write-Operation "LOCK acquired; importing $($ids.Count) item(s)"
        Write-Host "Operation log: $logPath"
        $runId = (Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + [guid]::NewGuid().ToString('N').Substring(0,8)
        $stage = Join-Path $root "Staging\$runId"
        New-Item -ItemType Directory -Force -Path $stage | Out-Null
        $before = Join-Path $stage 'original.ini'
        $draft = Join-Path $stage $name
        Run-Docker cp "${container}:${remote}/Server/$name" $before
        Copy-Item -LiteralPath $before -Destination $draft
        $oldItems=@(Split-Setting (Read-Setting $before 'WorkshopItems'))
        foreach ($id in $ids) {
            if ($oldItems -ccontains $id) { Write-Host "Skipping already configured Workshop item $id" -ForegroundColor Cyan }
        }
        $pending=@(Get-PendingWorkshopItems $ids $oldItems)
        $report.Details.OriginalWorkshopCount=$oldItems.Count
        $report.Details.SkippedExisting=$ids.Count-$pending.Count
        if (!$pending.Count) {
            Write-Host 'All requested Workshop items are already configured. No changes needed.'
            Write-Operation 'NOOP all items already configured'
            $report.Status='NO_CHANGES'
            return
        }
        $stagingProfile = "zctl-$runId"
        Run-Pzmod profile add --name $stagingProfile --file $draft --build b42
        foreach ($id in $pending) {
            if (@(Split-Setting (Read-Setting $draft 'WorkshopItems')) -ccontains $id) {
                Write-Host "Skipping Workshop item $id (already resolved as a dependency)" -ForegroundColor Cyan
                continue
            }
            Write-Host "`nResolving Workshop item $id" -ForegroundColor Cyan
            Run-Pzmod --profile $stagingProfile mods show $id
            Run-Pzmod --profile $stagingProfile mods add $id --resolve-deps
            if (@(Split-Setting (Read-Setting $draft 'WorkshopItems')) -cnotcontains $id) {
                Write-Operation "IMPORT FAILED Workshop item $id not in staging configuration"
                throw "Import failed: Workshop item $id was not added or already present. Collections are not supported by this importer. Live server unchanged."
            }
            Start-Sleep -Milliseconds 750
        }
        Write-Host "`nReview all proposed Mod IDs; a Workshop item may contain mutually exclusive variants." -ForegroundColor Yellow
        Write-Host 'For example, do not enable full Neat Building together with its modular variants.'
        Write-Host "Staging profile: $stagingProfile"
        Write-Host "Staging file: $draft"
        Write-Host ('Mods=' + (Read-Setting $draft 'Mods'))
        Write-Host ('WorkshopItems=' + (Read-Setting $draft 'WorkshopItems'))
        Write-Host ('Map=' + (Read-Setting $draft 'Map'))
        Write-Host 'New multi-variant Workshop items will require explicit Mod ID selection before validation.'
        if (!$PreviewOnly -and ((Read-Host 'Open staging profile in pzmod for manual review? [y/N]') -match '^[Yy]$')) {
            & $pzmod --profile $stagingProfile
            if ($LASTEXITCODE -ne 0) { throw 'Interactive review failed. No server changes.' }
        }
        $report.Phase='PRESERVATION_CHECK'
        Assert-Preserved $before $draft 'Mods'
        Assert-Preserved $before $draft 'WorkshopItems'
        $report.Phase='MAP_GUARD'
        if ((Read-Setting $before 'Map') -cne (Read-Setting $draft 'Map')) {
            throw 'Map changes detected. This importer does not deploy map mods; review separately.'
        }
        $newItems = Read-Setting $draft 'WorkshopItems'
        $rawMods = Read-Setting $draft 'Mods'
        $originalMods = Read-Setting $before 'Mods'
        # Validate provider prefixes and duplicate logical IDs before showing choices.
        $null = Normalize-NewMods $originalMods $rawMods $newItems
        $report.Phase='VARIANT_SELECTION'
        $candidates=@(Get-NewModCandidates $originalMods $rawMods $oldItems @(Split-Setting $newItems))
        $excluded=New-Object 'System.Collections.Generic.List[string]'
        foreach ($group in @($candidates | Group-Object WorkshopId)) {
            $choices=@($group.Group)
            if ($choices.Count -le 1) { continue }
            Write-Host "`nWorkshop $($group.Name) | Game build $($config.GameVersion)" -ForegroundColor Cyan
            Write-Warning 'Multiple Mod IDs found. Check the Workshop author instructions and select compatible IDs.'
            for ($i=0; $i -lt $choices.Count; $i++) { Write-Host "[$($i+1)] $($choices[$i].ModId)" }
            $answer=(Read-Host 'Enable number(s), comma-separated (0 cancels import)').Trim()
            if ($answer -eq '0') { $report.Status='CANCELLED'; Write-Host 'Import cancelled. No live changes.'; return }
            $selected=@(Select-ModVariantEntries $choices $answer)
            foreach ($entry in $choices) {
                if ($selected -cnotcontains $entry.Entry) { $excluded.Add($entry.Entry) }
            }
        }
        if ($excluded.Count) {
            $rawMods=(@($rawMods -split ';' | Where-Object { $_ -and !$excluded.Contains($_) }) -join ';')
            $lines=@([IO.File]::ReadAllLines($draft) | ForEach-Object {
                if ($_ -match '^Mods=') { "Mods=$rawMods" } else { $_ }
            })
            [IO.File]::WriteAllLines($draft,[string[]]$lines,[Text.UTF8Encoding]::new($false))
        }
        $report.Phase='VALIDATION'
        $validation = @(Run-Pzmod --profile $stagingProfile validate)
        $validation | Write-Host
        if (($validation -join "`n") -match '(?im)^\s*[1-9][0-9]*\s+error\(s\)') {
            throw 'Validation reported errors. Live server unchanged.'
        }
        if ((Read-Setting $draft 'Mods') -cne $rawMods -or (Read-Setting $draft 'WorkshopItems') -cne $newItems -or
            (Read-Setting $draft 'Map') -cne (Read-Setting $before 'Map')) {
            throw 'Staging settings changed during validation. No live changes.'
        }
        $newMods = Normalize-NewMods (Read-Setting $before 'Mods') $rawMods $newItems
        if ($newMods -cne $rawMods) {
            Write-Host 'Normalized newly imported Mod IDs for Build 42.' -ForegroundColor Cyan
            Write-Operation 'NORMALIZE new Mod IDs'
        }
        $logicalMods = @(Split-Setting $newMods | ForEach-Object { ($_ -split '\\')[-1] })
        Assert-KnownModConflicts $logicalMods
        $report.Details.ProposedWorkshopCount=@(Split-Setting $newItems).Count
        $report.Details.AddedWorkshopItems=@(Split-Setting $newItems | Where-Object { $_ -match '^\d{1,20}$' -and $oldItems -cnotcontains $_ })
        $report.Details.ProposedModCount=$logicalMods.Count
        if ($newMods -ceq (Read-Setting $before 'Mods') -and $newItems -ceq (Read-Setting $before 'WorkshopItems')) {
            Write-Host 'No changes needed; server left untouched.'
            Write-Operation 'NOOP'
            $report.Status='NO_CHANGES'
            return
        }
        Write-Host "`nFinal proposed mod lists:" -ForegroundColor Cyan
        Write-Host "Mods=$newMods"
        Write-Host "WorkshopItems=$newItems"
        if ($PreviewOnly) { $report.Status='PREVIEW'; $report.Phase='FINISHED'; Write-Host 'Preview only. No server changes.'; Write-Operation 'PREVIEW completed'; return }
        Write-Warning 'Validation is not proof of multiplayer compatibility. Review variants, dependencies and Workshop availability.'
        $report.Phase='CONFIRMATION'
        if ((Read-Host 'Disconnect all players. Type APPLY to back up and deploy') -cne 'APPLY') { $report.Status='CANCELLED'; Write-Host 'Staging retained. No live changes.'; return }
        $state=[string](Run-Docker inspect --format '{{.State.Running}}' $container)
        if ($state -cnotin @('true','false')) { throw 'Unexpected Docker running state; deployment cancelled.' }
        $running=$state -ceq 'true'
        $backup = Join-Path $root "Backups\$runId"
        New-Item -ItemType Directory -Force -Path (Split-Path $backup) | Out-Null
        $touched = $false
        $stopped = $false
        $original = $null
        $destination="${container}:${remote}/Server/$name"
        $copy={param($from,$to) Run-Docker cp $from $to}
        $start={ Run-Docker start $container }
        try {
            if ($running) {
                $report.Phase='STOP'; $report.ContainerAction='STOP_REQUESTED'
                Run-Docker stop -t 60 $container; $stopped=$true
                $report.ContainerAction='STOPPED'
            } else { $report.ContainerAction='ALREADY_STOPPED' }
            $report.Phase='BACKUP'; $report.BackupId=$runId
            Run-Docker cp "${container}:$remote" $backup
            $original = Join-Path $backup "Server\$name"
            if (!(Test-Path -LiteralPath $original -PathType Leaf)) { throw 'Backup verification failed.' }
            foreach ($key in 'Mods','WorkshopItems','Map') {
                if ((Read-Setting $original $key) -cne (Read-Setting $before $key)) {
                    throw "Live $key changed during staging. Run a fresh import."
                }
            }
            $report.BackupSettingsVerified=$true
            $report.Phase='WRITE'
            # Apply only the two mod values to the fresh backup; retain all other live settings.
            $out = Join-Path $stage 'deploy.ini'
            $lines = @([IO.File]::ReadAllLines($original) | ForEach-Object {
                if ($_ -match '^Mods=') { "Mods=$newMods" }
                elseif ($_ -match '^WorkshopItems=') { "WorkshopItems=$newItems" }
                else { $_ }
            })
            [IO.File]::WriteAllLines($out,[string[]]$lines,(New-Object System.Text.UTF8Encoding($false)))
            $touched = $true
            $report.ConfigurationWrite='UNVERIFIED'
            Copy-ZctlVerifiedIni $out $destination (Join-Path $stage 'verify.ini') $copy
            $report.ConfigurationWrite='VERIFIED'
            Write-Host "Configuration verified. Backup: $backup" -ForegroundColor Green
        } catch {
            $failure = $_
            Write-Operation 'DEPLOY failed'
            if ($failure.Exception -is [System.TimeoutException]) {
                Write-Warning "Docker operation may still be pending. Do not retry blindly; inspect Portainer. Backup location: $backup"
                throw $failure
            }
            try {
                $report.Phase='RECOVERY'
                if ($touched) { $report.ConfigurationWrite='RECOVERY_UNVERIFIED' }
                if ($stopped) { $report.ContainerAction='RECOVERY_START_PENDING' }
                Restore-ZctlFailedDeployment $touched $stopped $original $destination (Join-Path $stage 'undo-verify.ini') $copy $start
                if ($touched) { $report.ConfigurationWrite='RESTORED_VERIFIED' }
                if ($stopped) { $report.ContainerAction='RECOVERY_START_COMMAND_SUCCEEDED' }
            } catch { Write-Warning "Recovery or startup failed. Inspect Portainer and backup at $backup; do not start blindly." }
            throw $failure
        }
        $report.Phase='START_CONFIRMATION'
        $startAnswer=Read-Host 'Start server now? [y/N]'
        if ($startAnswer -match '^[Yy]$') {
            $report.Phase='START'; $report.ContainerAction='START_REQUESTED'
            Run-Docker start $container
            $report.ContainerAction='START_COMMAND_SUCCEEDED'
            Write-Host 'Startup requested; verify downloads and multiplayer in logs.'
            $report.Status='APPLIED'; $report.Phase='FINISHED'
            if ((Read-Host 'Follow logs? [y/N]') -match '^[Yy]$') { & $docker logs -f $container }
        }
        $report.Status='APPLIED'; $report.Phase='FINISHED'
        Write-Host "Done. Keep recovery backup: $backup"
        Write-Operation 'DEPLOY verified; server start requested only if approved'
    } finally {
        Exit-ZctlDeploymentLock $lock
        Write-Operation 'LOCK released'
    }
} catch {
    $report.Status='FAILED'
    $report.ErrorType=$_.Exception.GetType().Name
    throw
} finally {
    Complete-ZctlOperationReport $report $config
}
