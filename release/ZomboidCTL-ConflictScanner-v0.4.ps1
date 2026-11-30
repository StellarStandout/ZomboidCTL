# ZomboidCTL // Conflict Detection v0.4
# Windows PowerShell 5.1+, read-only on Steam and Docker.
[CmdletBinding()]
param(
    [ValidateSet('Client','Server')][string]$Mode = 'Client',
    [string]$ConfigData,
    [string]$WorkshopRoot,
    [string]$ReportDirectory,
    [switch]$SelfTest,
    [ValidateSet('All','41','42')][string]$Build = 'All',
    [string]$ServerReport,
    [switch]$NoBanner,
    [switch]$NoProgress,
    [ConsoleColor]$BannerColor = 'White' 
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'ZomboidCTL-Native.ps1')
function Get-BuildHint([string]$RelativePath) {
    # Only classify the version directory directly under a mod folder.
    if ($RelativePath -match '^[^/\\]+[/\\](41|42)(?:\.\d+)*[/\\]') { return $Matches[1] }
    return 'UnknownOrShared'
}
function Get-ModRecord([string]$Text,[string]$Item,[string]$RelativePath = '') {
    foreach ($line in ($Text -split '\r?\n')) {
        if ($line -match '^\s*id\s*=\s*([^\r\n]+?)\s*$') {
            $id = $Matches[1].Trim()
            if ($id -and $id -notmatch '[\x00-\x1f\x7f;\\]') {
                [pscustomobject]@{ ModId = $id; WorkshopId = $Item; BuildHint = (Get-BuildHint $RelativePath) }
            }
        }
    }
}
function Find-Conflicts([object[]]$Records) {
    foreach ($group in @($Records | Group-Object -Property ModId)) {
        $ids = @($group.Group | Select-Object -ExpandProperty WorkshopId -Unique | Sort-Object)
        if ($ids.Count -gt 1) {
            [pscustomobject]@{
                Code = 'DUPLICATE_MOD_ID'
                Severity = 'Warning'
                ModId = $group.Name
                WorkshopIds = $ids
            }
        }
    }
}
function Compare-Provider([object[]]$providers,[object[]]$local) {
    if ($providers.Count -ne 1) { 'SERVER_PROVIDER_UNCERTAIN' }
            elseif ($local -notcontains $providers[0]) { 'EXPECTED_PROVIDER_MISSING' }
            elseif (@($local | Where-Object { $_ -ne $providers[0] }).Count) { 'ALTERNATE_PROVIDER_PRESENT' }
            else { 'EXPECTED_PROVIDER_PRESENT' }
}
if ($SelfTest) {
    $a = @(Get-ModRecord "name=Example`nid=ProximityInventory" '2847184718')
    $b = @(Get-ModRecord "id=ProximityInventory" '3669550831')
    $result = @(Find-Conflicts ($a + $b))
    if ($result.Count -ne 1 -or $result[0].WorkshopIds.Count -ne 2) { throw 'COMPAT-002 failed' }
    Write-Host '[PASS] Duplicate ID across different Workshop items' -ForegroundColor Green
    if (@(Find-Conflicts ($a + $a)).Count -ne 0) { throw 'Repeated metadata test failed' }
    Write-Host '[PASS] Repeated metadata in one Workshop item is not a conflict' -ForegroundColor Green
    $c = @(Get-ModRecord 'id=OtherMod' '12345')
    if (@(Find-Conflicts ($a + $c)).Count -ne 0) { throw 'Distinct IDs test failed' }
    Write-Host '[PASS] Unique IDs do not trigger conflicts' -ForegroundColor Green
    if (@(Get-ModRecord 'name=No ID' '12345').Count -ne 0) { throw 'Missing metadata test failed' }
    Write-Host '[PASS] Missing metadata is not invented' -ForegroundColor Green
    if ((Get-BuildHint 'Example/42.20/mod.info') -ne '42' -or (Get-BuildHint 'Example/common/mod.info') -ne 'UnknownOrShared') { throw 'Build hint test failed' }
    Write-Host '[PASS] Build folder classification' -ForegroundColor Green
    if ((Compare-Provider @('2847184718') @('3669550831')) -ne 'EXPECTED_PROVIDER_MISSING') { throw 'Provider mismatch test failed' }
    if ((Compare-Provider @('2847184718') @('2847184718','3669550831')) -ne 'ALTERNATE_PROVIDER_PRESENT') { throw 'Alternate provider test failed' }
    if ((Compare-Provider @('2847184718') @('2847184718')) -ne 'EXPECTED_PROVIDER_PRESENT') { throw 'Matching provider test failed' }
    Write-Host '[PASS] Server provider comparison' -ForegroundColor Green
    return
}

. (Join-Path $PSScriptRoot 'ZomboidCTL-Config.ps1')
$zctlConfig=Read-ZctlProfile $ConfigData
if (!$WorkshopRoot) { $WorkshopRoot=$zctlConfig.WorkshopRoot }
if (!$ReportDirectory) { $ReportDirectory=$zctlConfig.ReportDirectory }
if (!$NoBanner) {
    $banner = @'
  ____                _            _      _    ___   _____   _
 |_  /  ___   _ __   | |__   ___  (_)  __| |  / __| |_   _| | |
  / /  / _ \ | '  \  | '_ \ / _ \ | | / _` | | (__    | |   | |__
 /___| \___/ |_|_|_| |_.__/ \___/ |_| \__,_|  \___|   |_|   |____|
'@
    Write-Host $banner -ForegroundColor $BannerColor
}
$watch = [Diagnostics.Stopwatch]::StartNew()
$activeMods = @()
Write-Host '=== ZomboidCTL // Conflict Detection v0.4 ==='  -ForegroundColor Cyan
Write-Host "Mode: $Mode | Build filter: $Build"
if ($ServerReport -and $Mode -ne 'Client') { throw '-ServerReport is for Client mode.' }
$expected = $null
if ($ServerReport) {
    $expected = Get-Content -LiteralPath $ServerReport -Raw | ConvertFrom-Json
    if ($expected.Mode -ne 'Server' -or $expected.SchemaVersion -ne 2 -or $expected.Status -notin @('NO_DUPLICATE_IDS_FOUND','CONFLICTS_FOUND')) {
        throw 'Use a complete Server report for comparison.'
    }
    if ($expected.TargetKey -cne (Get-ZctlTargetKey $zctlConfig)) { throw 'Report belongs to another profile or predates v0.6. Generate a fresh server report.' }
    if ($expected.Build -ne $Build) { throw 'Client and server build filters must match.' }
}
$records = New-Object 'System.Collections.Generic.List[object]'
$issues = New-Object 'System.Collections.Generic.List[string]'
$scannedItems = 0
$metadataCount = 0
if ($Mode -eq 'Client') {
    if (!(Test-Path -LiteralPath $WorkshopRoot -PathType Container)) { throw "Workshop directory not found: $WorkshopRoot" }
    $items = @(Get-ChildItem -LiteralPath $WorkshopRoot -Directory | Where-Object { $_.Name -match '^\d+$' })
    foreach ($item in $items) {
        $scannedItems++
        if (!$NoProgress) { Write-Progress -Activity 'Scanning Workshop metadata' -Status "$scannedItems/$($items.Count) | $($watch.Elapsed.ToString('hh\:mm\:ss'))" -PercentComplete (100*$scannedItems/[Math]::Max(1,$items.Count)) }
        try {
            $mods = Join-Path $item.FullName 'mods'
            if (!(Test-Path -LiteralPath $mods -PathType Container)) { continue }
            foreach ($file in @(Get-ChildItem -LiteralPath $mods -Recurse -File -Filter 'mod.info')) {
                $metadataCount++
                try {
                    $found = @(Get-ModRecord ([IO.File]::ReadAllText($file.FullName)) $item.Name ($file.FullName.Substring($mods.Length).TrimStart([char]92,[char]47)))
                    if (!$found.Count) { $issues.Add("No readable ID in item $($item.Name): $($file.Name)") }
                    foreach ($record in $found) { $records.Add($record) }
                } catch { $issues.Add("Could not read metadata for item $($item.Name)") }
            }
        } catch { $issues.Add("Could not enumerate item $($item.Name)") }
    }
} else {
    $exe=Get-ZctlDockerExe $zctlConfig
    $container=$zctlConfig.ContainerName
    $config=$zctlConfig.ContainerConfigRoot+'/Server/'+$zctlConfig.ServerIniName
    $lineResult=Invoke-ZctlNative $exe @('exec',$container,'grep','^WorkshopItems=',$config) 45 'Read WorkshopItems'
    $line=@($lineResult.Out.TrimEnd([char[]]"`r`n") -split '\r?\n')
    if ($lineResult.Code -ne 0 -or $line.Count -ne 1 -or $line[0] -notmatch '^WorkshopItems=') { throw 'Unable to read active WorkshopItems from running container.' }
    $modsResult=Invoke-ZctlNative $exe @('exec',$container,'grep','^Mods=',$config) 45 'Read Mods'
    $modsLine=@($modsResult.Out.TrimEnd([char[]]"`r`n") -split '\r?\n')
    if ($modsResult.Code -ne 0 -or $modsLine.Count -ne 1 -or $modsLine[0] -notmatch '^Mods=') { throw 'Unable to read active Mods.' }
    $activeMods = @($modsLine[0].Substring(5) -split ';' | Where-Object { $_ } | ForEach-Object { ($_ -split '\\')[-1] })
    $items = @($line[0].Substring(14) -split ';' | Where-Object { $_ })
    foreach ($item in $items) {
        if ($item -notmatch '^\d+$') { $issues.Add('Invalid Workshop item in server configuration'); continue }
        $scannedItems++
        if (!$NoProgress) { Write-Progress -Activity 'Scanning Workshop metadata' -Status "$scannedItems/$($items.Count) | $($watch.Elapsed.ToString('hh\:mm\:ss'))" -PercentComplete (100*$scannedItems/[Math]::Max(1,$items.Count)) }
        $path = "$($zctlConfig.ServerWorkshopRoot)/$item/mods"
        try {
            $listing=Invoke-ZctlNative $exe @('exec',$container,'find',$path,'-type','f','-name','mod.info') 45 'Enumerate metadata'
            if ($listing.Code -ne 0) { throw 'Docker find failed.' }
            $files=@($listing.Out -split '\r?\n' | Where-Object { $_ })
        } catch { $issues.Add("Could not enumerate server item $item"); continue }
        if (!$files.Count) { $issues.Add("No mod.info found for server item $item") }
        foreach ($file in $files) {
            $metadataCount++
            if (!$file.StartsWith("$path/",[StringComparison]::Ordinal)) {
                $issues.Add("Unexpected metadata path for item $item"); continue
            }
            try {
                $read=Invoke-ZctlNative $exe @('exec',$container,'cat',$file) 45 'Read mod metadata'
                if ($read.Code -ne 0) { throw 'Docker cat failed.' }
                $content=$read.Out
            } catch { $issues.Add("Could not read server metadata for $item"); continue }
            $found = @(Get-ModRecord $content $item ($file.Substring($path.Length).TrimStart([char]47)))
            if (!$found.Count) { $issues.Add("No readable ID in server item $item") }
            foreach ($record in $found) { $records.Add($record) }
        }
    }
}
if (!$NoProgress) { Write-Progress -Activity 'Scanning Workshop metadata' -Completed }
$inventory = @($records.ToArray() | Where-Object { $Build -eq 'All' -or $_.BuildHint -eq $Build -or $_.BuildHint -eq 'UnknownOrShared' })
$conflicts = @(Find-Conflicts $inventory)
$comparison = @()
if ($expected) {
    foreach ($id in @($expected.ActiveMods)) {
        $providers = @($expected.Records | Where-Object ModId -eq $id | Select-Object -ExpandProperty WorkshopId -Unique)
        $local = @($inventory | Where-Object ModId -eq $id | Select-Object -ExpandProperty WorkshopId -Unique)
        $code = Compare-Provider $providers $local
        $comparison += [pscustomobject]@{ ModId=$id; Code=$code; ExpectedWorkshopIds=$providers; LocalWorkshopIds=$local }
    }
    Write-Host "`nServer-specific comparison:" -ForegroundColor Cyan
    foreach ($entry in $comparison) {
        Write-Host "[$($entry.Code)] $($entry.ModId)" -ForegroundColor $(if ($entry.Code -eq 'EXPECTED_PROVIDER_PRESENT') {'Green'} else {'Yellow'})
    }
}
Write-Host "Elapsed: $($watch.Elapsed.ToString('hh\:mm\:ss'))"
Write-Host "Duplicate groups: $($conflicts.Count)"
Write-Host "Workshop items scanned: $scannedItems"
Write-Host "Metadata files examined: $metadataCount"
foreach ($conflict in $conflicts) {
    Write-Host "`n[WARNING] $($conflict.Code)" -ForegroundColor Yellow
    Write-Host "Mod ID: $($conflict.ModId)"
    foreach ($id in $conflict.WorkshopIds) {
        Write-Host "Workshop item: $id"
        Write-Host "  https://steamcommunity.com/sharedfiles/filedetails/?id=$id"
    }
    Write-Host 'Risk: different Workshop versions may cause multiplayer checksum mismatches.'
}
foreach ($issue in $issues) { Write-Warning $issue }
if (!$inventory.Count) { $issues.Add('No readable Mod IDs matched the filter; scan is inconclusive.') }
$status = if ($issues.Count) { 'INCOMPLETE' } elseif ($conflicts.Count -or @($comparison | Where-Object Code -ne 'EXPECTED_PROVIDER_PRESENT').Count) { 'CONFLICTS_FOUND' } elseif (!$records.Count) { 'INCOMPLETE' } else { 'NO_DUPLICATE_IDS_FOUND' }
Write-Host "`nResult: $status" -ForegroundColor $(if ($status -eq 'NO_DUPLICATE_IDS_FOUND') {'Green'} else {'Yellow'})
New-Item -ItemType Directory -Force -Path $ReportDirectory | Out-Null
$report = Join-Path $ReportDirectory ("conflicts-$Mode-" + (Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + [guid]::NewGuid().ToString('N').Substring(0,8) + '.json')
[pscustomobject]@{
    SchemaVersion = 2
    TargetKey = (Get-ZctlTargetKey $zctlConfig)
    Build = $Build
    ActiveMods = $activeMods
    Comparison = $comparison
    ElapsedSeconds = [Math]::Round($watch.Elapsed.TotalSeconds, 2)
    TimestampUtc = [DateTime]::UtcNow.ToString('o')
    Mode = $Mode
    Status = $status
    ItemsScanned = $scannedItems
    MetadataFiles = $metadataCount
    Records = @($inventory | Sort-Object ModId,WorkshopId,BuildHint -Unique)
    Conflicts = $conflicts
    ScanIssues = $issues.ToArray()
} | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $report -Encoding UTF8
Write-Host "Report: $report"
Write-Host 'No Workshop files or server settings were modified.'
# 0 = no duplicates, 1 = incomplete scan, 2 = conflicts
if ($status -eq 'INCOMPLETE') { exit 1 }
if ($status -eq 'CONFLICTS_FOUND') { exit 2 }
exit 0
