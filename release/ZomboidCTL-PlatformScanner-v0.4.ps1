# ZomboidCTL // Platform Compatibility v0.4
# Read-only static inspection of installed Workshop items (PowerShell 5.1).
[CmdletBinding()]
param(
    [ValidateSet('Client','Server')][string]$Mode='Client',
    [string]$WorkshopId,
    [string]$ConfigData,
    [string]$WorkshopRoot,
    [version]$GameVersion,
    [ValidateRange(1,2000)][int]$MaxXmlFiles=300,
    [string]$ReportDirectory,
    [switch]$SelfTest
)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'ZomboidCTL-Native.ps1')
function New-PathIndex([string[]]$Paths) {
    $exact=[System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $folded=[System.Collections.Generic.Dictionary[string,object]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($path in $Paths) {
        if (!$exact.Add($path)) { continue }
        if (!$folded.ContainsKey($path)) { $folded[$path]=New-Object 'System.Collections.Generic.List[string]' }
        $folded[$path].Add($path)
    }
    [pscustomobject]@{ Exact=$exact; Folded=$folded }
}
function Resolve-RelativeAsset([string]$Source,[string]$Reference) {
    $ref=$Reference.Replace('\','/')
    if ($ref -notmatch '\.xml$' -or $ref -match '^(?:/|[A-Za-z]:)' -or $ref -match '[\x00-\x1f\x7f:?*]') { return }
    $parts=New-Object 'System.Collections.Generic.List[string]'
    foreach ($part in (($Source.Substring(0,$Source.LastIndexOf('/'))+'/'+$ref) -split '/')) {
        if (!$part -or $part -eq '.') { continue }
        if ($part -eq '..') {
            if (!$parts.Count) { return }
            $parts.RemoveAt($parts.Count-1)
        } else { $parts.Add($part) }
    }
    if ($parts.Count -lt 2 -or $parts[0] -cne 'mods') { return }
    $parts -join '/'
}
function Get-XmlReferences([string]$Text) {
    # Never process a DTD or fetch external entities.
    $settings=New-Object System.Xml.XmlReaderSettings
    $settings.DtdProcessing=[System.Xml.DtdProcessing]::Prohibit
    $settings.XmlResolver=$null
    $settings.MaxCharactersInDocument=2097152
    $settings.MaxCharactersFromEntities=0
    $sr=New-Object System.IO.StringReader($Text)
    $reader=$null
    try {
        $reader=[System.Xml.XmlReader]::Create($sr,$settings)
        while ($reader.Read()) {
            if ($reader.NodeType -eq [System.Xml.XmlNodeType]::Element) {
                $ref=$reader.GetAttribute('x_extends')
                if ($ref) { $ref.Trim() }
            }
        }
    } finally { if ($reader) { $reader.Dispose() }; $sr.Dispose() }
}
function Find-AssetIssue($Index,[string]$Source,[string]$Reference) {
    $requested=Resolve-RelativeAsset $Source $Reference
    if (!$requested) { return [pscustomobject]@{Code='UNSUPPORTED_REFERENCE'; Severity='Review'; Requested=$Reference; Found=@()} }
    if (!$Index.Exact.Contains($requested)) {
        if ($Index.Folded.ContainsKey($requested)) {
            return [pscustomobject]@{Code='PATH_CASE_MISMATCH'; Severity='Warning'; Requested=$requested; Found=@($Index.Folded[$requested].ToArray())}
        }
        return [pscustomobject]@{Code='LOCAL_REFERENCE_UNRESOLVED'; Severity='Review'; Requested=$requested; Found=@()}
    }
    $lower=$requested.ToLowerInvariant()
    if (!$Index.Exact.Contains($lower)) {
        return [pscustomobject]@{Code='LOWERCASE_LOOKUP_RISK'; Severity='Review'; Requested=$lower; Found=@($requested)}
    }
}
function Normalize-Version([version]$Version) {
    [version]::new($Version.Major,$Version.Minor,[Math]::Max(0,$Version.Build),[Math]::Max(0,$Version.Revision))
}
function Get-VersionIssues([string]$Text,[version]$Target) {
    $seen=@{}
    foreach ($line in ($Text -split '\r?\n')) {
        if ($line -match '^\s*(versionMin|versionMax)\s*=\s*(.*?)\s*$') {
            $key=$Matches[1]; $raw=$Matches[2]; $v=$null
            if ($seen.ContainsKey($key)) {
                [pscustomobject]@{Code='VERSION_BOUND_AMBIGUOUS'; Severity='Review'; Requested=$key; Found=@($raw)}
            }
            $seen[$key]=$true
            if (![version]::TryParse($raw,[ref]$v)) {
                [pscustomobject]@{Code='VERSION_BOUND_UNRECOGNIZED'; Severity='Review'; Requested=$key; Found=@($raw)}
                continue
            }
            # Treat 42.20 and 42.20.0 as equal; leave patch-level target explicit.
            $v=Normalize-Version $v
            $t=Normalize-Version $Target
            if (($key -eq 'versionMin' -and $t -lt $v) -or ($key -eq 'versionMax' -and $t -gt $v)) {
                [pscustomobject]@{Code='DECLARED_VERSION_BOUND'; Severity='Review'; Requested=$Target.ToString(); Found=@("$key=$raw")}
            }
        }
    }
}
# A newer same-ID version directory is evidence for a historical bound,
# not proof of the version selected by the running game.
function New-MetadataRecord([string]$Source,[string]$Text,[version]$Target) {
    $folder=$null; $folderVersion=$null; $modId=$null
    if ($Source -cmatch '^(mods/[^/]+)/(42(?:\.\d+){0,2})/mod\.info$') {
        $folder=$Matches[1]; $raw=$Matches[2]
        if ($raw -eq '42') { $raw='42.0' }
        $parsed=$null
        if ([version]::TryParse($raw,[ref]$parsed)) { $folderVersion=Normalize-Version $parsed }
    }
    $ids=@(foreach ($line in ($Text -split '\r?\n')) {
        if ($line -match '^\s*id\s*=\s*(.*?)\s*$') { $Matches[1] }
    })
    if ($ids.Count -eq 1 -and $ids[0]) { $modId=$ids[0] }
    [pscustomobject]@{
        Source=$Source; ModFolder=$folder; FolderVersion=$folderVersion; ModId=$modId
        Findings=@(Get-VersionIssues $Text $Target)
    }
}
function Get-MetadataFindings($Records,[version]$Target,[switch]$Incomplete) {
    $targetVersion=Normalize-Version $Target
    foreach ($record in $Records) {
        if (!$record.Findings.Count) { continue }
        $candidate=$null
        if (!$Incomplete -and $record.ModId -and $record.FolderVersion -and
            $record.Findings.Count -eq 1 -and
            $record.Findings[0].Code -eq 'DECLARED_VERSION_BOUND' -and
            $record.Findings[0].Found[0] -match '^versionMax=') {
            $eligible=@($Records | Where-Object {
                $_.ModFolder -ceq $record.ModFolder -and $_.FolderVersion -and
                $_.FolderVersion -le $targetVersion
            } | Sort-Object FolderVersion -Descending)
            if ($eligible.Count) {
                $latest=$eligible[0]
                # Do not downgrade a warning if the latest candidate is ambiguous,
                # has a different ID, or has any unresolved version declaration.
                $latestCount=@($eligible | Where-Object { $_.FolderVersion -eq $latest.FolderVersion }).Count
                if ($latestCount -eq 1 -and $latest.FolderVersion -gt $record.FolderVersion -and
                    $latest.ModId -ceq $record.ModId -and !$latest.Findings.Count) {
                    $candidate=$latest.Source
                }
            }
        }
        foreach ($finding in $record.Findings) {
            [pscustomobject]@{
                Source=$record.Source; Code=$finding.Code
                Severity=$(if ($candidate) {'Info'} else {$finding.Severity})
                Classification=$(if ($candidate) {'Historical'} else {'Review'})
                Requested=$finding.Requested; Found=@($finding.Found)
                CandidateSource=$candidate
            }
        }
    }
}
if ($SelfTest) {
    $source='mods/Tactical Flashlight Animation/42/media/AnimSets/player/maskingleft/aimhandguntorchleft.xml'
    $target='mods/Tactical Flashlight Animation/42/media/AnimSets/player/maskingleft/holdingTacticalTorchLeft.xml'
    $idx=New-PathIndex @($source,$target)
    $refs=@(Get-XmlReferences '<animNode x_extends="holdingTacticalTorchLeft.xml"/>')
    if ($refs.Count -ne 1) { throw 'XML inheritance parser failed' }
    $issue=Find-AssetIssue $idx $source $refs[0]
    if ($issue.Code -ne 'LOWERCASE_LOOKUP_RISK') { throw 'COMPAT-001 lowercase simulation failed' }
    Write-Host '[PASS] COMPAT-001: exact reference, lowercase lookup risk' -ForegroundColor Green
    if ((Find-AssetIssue $idx $source 'holdingtacticaltorchleft.xml').Code -ne 'PATH_CASE_MISMATCH') { throw 'Case mismatch test failed' }
    Write-Host '[PASS] Case mismatch distinguished from exact match' -ForegroundColor Green
    if ((Find-AssetIssue $idx $source 'missing.xml').Code -ne 'LOCAL_REFERENCE_UNRESOLVED') { throw 'Unresolved reference test failed' }
    Write-Host '[PASS] Unresolved local reference is advisory' -ForegroundColor Green
    $clean=New-PathIndex @('mods/item/42/media/animsets/sub/source.xml','mods/item/42/media/animsets/base.xml')
    if (Find-AssetIssue $clean 'mods/item/42/media/animsets/sub/source.xml' '../base.xml') { throw 'Clean relative path test failed' }
    Write-Host '[PASS] Valid relative reference does not trigger finding' -ForegroundColor Green
    try { $null=@(Get-XmlReferences '<!DOCTYPE a [<!ENTITY x SYSTEM "file:///secret">]><a>&x;</a>'); throw 'DTD accepted' } catch { if ($_.Exception.Message -eq 'DTD accepted') { throw } }
    Write-Host '[PASS] DTD/external entity processing blocked' -ForegroundColor Green
    if (@(Get-VersionIssues 'versionMin=42.20' ([version]'42.22.2')).Count -ne 0 -or @(Get-VersionIssues 'versionMin=43.0' ([version]'42.22.2')).Count -ne 1) { throw 'Version bounds test failed' }
    Write-Host '[PASS] Declared version bounds' -ForegroundColor Green
    $game=[version]'42.22.2'
    $old=New-MetadataRecord 'mods/Example/42.15/mod.info' "id=Example`nversionMax=42.21.99" $game
    $new=New-MetadataRecord 'mods/Example/42.22/mod.info' "id=Example`nversionMin=42.22" $game
    $history=@(Get-MetadataFindings @($old,$new) $game)
    if ($history.Count -ne 1 -or $history[0].Classification -ne 'Historical' -or $history[0].CandidateSource -cne $new.Source) {
        throw 'Historical version classification failed'
    }
    Write-Host '[PASS] Older bound with newer same-ID candidate is historical' -ForegroundColor Green
    $other=New-MetadataRecord 'mods/Example/42.22/mod.info' 'id=Other' $game
    $future=New-MetadataRecord 'mods/Example/42.23/mod.info' 'id=Example' $game
    $expired=New-MetadataRecord 'mods/Example/42.22/mod.info' "id=Example`nversionMax=42.22.1" $game
    $bad=New-MetadataRecord 'mods/Example/42.22/mod.info' "id=Example`nversionMin=unknown" $game
    $duplicate=New-MetadataRecord 'mods/Example/42.22/mod.info' "id=Example`nversionMin=42.0`nversionMin=42.1" $game
    $separate=New-MetadataRecord 'mods/Other/42.22/mod.info' 'id=Example' $game
    $missingId=New-MetadataRecord 'mods/Example/42.22/mod.info' 'name=Example' $game
    foreach ($replacement in @($other,$future,$expired,$bad,$duplicate,$separate,$missingId)) {
        $results=@(Get-MetadataFindings @($old,$replacement) $game)
        if (@($results | Where-Object Classification -eq 'Historical').Count) {
            throw "Warning downgraded without a valid successor: $($replacement.Source)"
        }
    }
    if (@(Get-MetadataFindings @($old) $game)[0].Classification -ne 'Review' -or
        @(Get-MetadataFindings @($old,$new) $game -Incomplete)[0].Classification -ne 'Review') {
        throw 'Missing or incomplete successor test failed'
    }
    $ambiguous=New-MetadataRecord 'mods/Example/42.22.0/mod.info' 'id=Example' $game
    if (@(Get-MetadataFindings @($old,$new,$ambiguous) $game)[0].Classification -ne 'Review') {
        throw 'Ambiguous successor test failed'
    }
    Write-Host '[PASS] Unproven, expired, future, ambiguous and unread successors retain review findings' -ForegroundColor Green
    $base=New-MetadataRecord 'mods/Base/42/mod.info' "id=Base`nversionMax=42.12.99" $game
    $current=New-MetadataRecord 'mods/Base/42.22/mod.info' 'id=Base' $game
    if (@(Get-MetadataFindings @($current,$base) $game)[0].Classification -ne 'Historical') {
        throw 'Base folder or order-independent classification failed'
    }
    Write-Host '[PASS] Base 42 folder and inventory order handled' -ForegroundColor Green
    # Reproduce a multi-mod item with four old bounds per mod.
    $variants=@(foreach ($id in @('Main','Railings','UI','Compatibility')) {
        New-MetadataRecord "mods/$id/42/mod.info" "id=$id`nversionMax=42.12.99" $game
        New-MetadataRecord "mods/$id/42.13/mod.info" "id=$id`nversionMax=42.13.99" $game
        New-MetadataRecord "mods/$id/42.14/mod.info" "id=$id`nversionMax=42.14.99" $game
        New-MetadataRecord "mods/$id/42.15/mod.info" "id=$id`nversionMax=42.21.99" $game
        New-MetadataRecord "mods/$id/42.22/mod.info" "id=$id`nversionMin=42.22" $game
    })
    $results=@(Get-MetadataFindings $variants $game)
    if ($results.Count -ne 16 -or @($results | Where-Object Classification -eq 'Historical').Count -ne 16) {
        throw 'Multi-mod historical bounds fixture failed'
    }
    Write-Host '[PASS] Multi-mod item retains all 16 historical findings' -ForegroundColor Green
    return
}
. (Join-Path $PSScriptRoot 'ZomboidCTL-Config.ps1')
$zctlConfig=Read-ZctlProfile $ConfigData
if (!$WorkshopRoot) { $WorkshopRoot=$zctlConfig.WorkshopRoot }
if (!$GameVersion) { $GameVersion=[version]$zctlConfig.GameVersion }
if (!$ReportDirectory) { $ReportDirectory=$zctlConfig.ReportDirectory }
$container=$zctlConfig.ContainerName
$configPath=$zctlConfig.ContainerConfigRoot+'/Server/'+$zctlConfig.ServerIniName
function Read-Docker([string[]]$Arguments) {
    $result=Invoke-ZctlNative $docker $Arguments 45 'Docker platform scan'
    if ($result.Code -ne 0) { throw "Docker read failed (exit $($result.Code))" }
    return $result.Out
}
Write-Host '=== ZomboidCTL // Platform Compatibility v0.4 ===' -ForegroundColor Cyan
Write-Host "Mode: $Mode | Target: Linux | Game version: $GameVersion"
if ($WorkshopId -and $WorkshopId -notmatch '^\d{1,20}$') { throw 'Workshop ID must be numeric.' }
$items=@()
if ($Mode -eq 'Client') {
    if (!$WorkshopId) { throw 'Client scans require one installed Workshop ID; use -WorkshopId.' }
    if (!(Test-Path -LiteralPath $WorkshopRoot -PathType Container)) { throw 'Client Workshop folder not found.' }
    $items=@($WorkshopId)
} else {
    $docker=Get-ZctlDockerExe $zctlConfig
    $WorkshopRoot=$zctlConfig.ServerWorkshopRoot
    if ($WorkshopId) { $items=@($WorkshopId) }
    else {
        $line=(Read-Docker @('exec',$container,'grep','^WorkshopItems=',$configPath)).Trim()
        if ($line -notmatch '^WorkshopItems=(?:\d+(?:;\d+)*)?;?$') { throw 'Invalid or ambiguous WorkshopItems configuration.' }
        $items=@($line.Substring(14) -split ';' | Where-Object { $_ } | Select-Object -Unique)
    }
}
if (!$items.Count) { throw 'No Workshop items selected.' }
$findings=New-Object 'System.Collections.Generic.List[object]'
$issues=New-Object 'System.Collections.Generic.List[string]'
$filesScanned=0; $referencesScanned=0; $metadataScanned=0; $itemCount=0
$clock=[Diagnostics.Stopwatch]::StartNew()
function Add-Finding([string]$Item,[string]$Source,$Finding) {
    $classification=if ($Finding.Classification) {$Finding.Classification} else {'Review'}
    $findings.Add([pscustomobject]@{
        WorkshopId=$Item; Source=$Source; Code=$Finding.Code; Severity=$Finding.Severity
        Classification=$classification; Requested=$Finding.Requested; Found=@($Finding.Found)
        CandidateSource=$Finding.CandidateSource
    })
}
foreach ($item in $items) {
    $itemCount++
    Write-Host "[$itemCount/$($items.Count)] Workshop $item" -ForegroundColor Cyan
    $metadata=New-Object 'System.Collections.Generic.List[object]'
    $issueStart=$issues.Count
    try {
        $inventory=@()
        if ($Mode -eq 'Client') {
            $base=Join-Path $WorkshopRoot $item
            $mods=Join-Path $base 'mods'
            if (!(Test-Path -LiteralPath $mods -PathType Container)) { throw 'Installed mods directory not found.' }
            $inventory=@(Get-ChildItem -LiteralPath $mods -Recurse -File | ForEach-Object {
                [pscustomobject]@{Relative=$_.FullName.Substring($base.Length+1).Replace('\','/'); Full=$_.FullName; Bytes=$_.Length}
            })
        } else {
            $base="$WorkshopRoot/$item"
            # Find runs on Linux so original capitalization is preserved.
            $listing=Read-Docker @('exec',$container,'find',"$base/mods",'-type','f','-printf','%s\t%p\n')
            $inventory=@(foreach ($line in ($listing -split '\r?\n')) {
                if (!$line) { continue }
                if ($line -notmatch '^(\d+)\t(.+)$') { throw 'Unrecognized file listing.' }
                $size=[long]$Matches[1]; $full=$Matches[2]
                if (!$full.StartsWith("$base/mods/",[StringComparison]::Ordinal)) { throw 'Invalid inventory path.' }
                [pscustomobject]@{Relative=$full.Substring($base.Length+1); Full=$full; Bytes=$size}
            })
        }
        if (!$inventory.Count) { throw 'No installed files found.' }
        if (@($inventory | Where-Object { $_.Relative -match '[\x00-\x1f\x7f]' }).Count) { throw 'Inventory contains unsupported control characters in paths.' }
        $idx=New-PathIndex @($inventory | Select-Object -ExpandProperty Relative)
        foreach ($file in $inventory) {
            # Scan version 42/common/unknown directories, not explicit 41 folders.
            if ($file.Relative -match '^mods/[^/]+/41(?:\.\d+)*/') { continue }
            $isMeta=$file.Relative -match '/mod\.info$'
            $isXml=$file.Relative -match '/AnimSets/.+\.xml$'
            if (!$isMeta -and !$isXml) { continue }
            if ($isXml -and $filesScanned -ge $MaxXmlFiles) {
                if (!$issues.Contains('XML scan limit reached; increase MaxXmlFiles for coverage.')) { $issues.Add('XML scan limit reached; increase MaxXmlFiles for coverage.') }
                continue
            }
            if ($file.Bytes -gt 2097152) { $issues.Add("Oversized metadata/XML skipped: $item/$($file.Relative)"); continue }
            try {
                $content=if ($Mode -eq 'Client') { [IO.File]::ReadAllText($file.Full) } else { Read-Docker @('exec',$container,'cat',$file.Full) }
                if ($isMeta) {
                    $metadataScanned++
                    $metadata.Add((New-MetadataRecord $file.Relative $content $GameVersion))
                } else {
                    $filesScanned++
                    try { $refs=@(Get-XmlReferences $content) }
                    catch {
                        Add-Finding $item $file.Relative ([pscustomobject]@{Code='INVALID_OR_UNSAFE_XML'; Severity='Warning'; Requested=''; Found=@()})
                        continue
                    }
                    foreach ($ref in $refs) {
                        $referencesScanned++
                        $finding=Find-AssetIssue $idx $file.Relative $ref
                        if ($finding) { Add-Finding $item $file.Relative $finding }
                    }
                }
            } catch { $issues.Add("Read failed: $item/$($file.Relative)") }
        }
    } catch { $issues.Add("Item $item could not be fully scanned: $($_.Exception.Message)") }
    foreach ($finding in @(Get-MetadataFindings ($metadata.ToArray()) $GameVersion -Incomplete:($issues.Count -gt $issueStart))) {
        Add-Finding $item $finding.Source $finding
    }
}
$status=if ($issues.Count) {'INCOMPLETE'} elseif ($findings.Count) {'FINDINGS_REPORTED'} else {'NO_FINDINGS_IN_SCOPE'}
Write-Host "`nItems: $itemCount | Metadata: $metadataScanned | Animation XML: $filesScanned | References: $referencesScanned"
$review=@($findings | Where-Object Classification -eq 'Review')
$historical=@($findings | Where-Object Classification -eq 'Historical')
$groups=@($findings | Group-Object WorkshopId | Sort-Object -Property {
    @($_.Group | Where-Object Classification -eq 'Review').Count
} -Descending)
Write-Host "Workshop items with findings: $($groups.Count) | Review: $($review.Count) | Historical bounds: $($historical.Count)"
$shown=0
foreach ($group in $groups) {
    $itemReview=@($group.Group | Where-Object Classification -eq 'Review')
    $itemHistory=@($group.Group | Where-Object Classification -eq 'Historical')
    Write-Host "`nWorkshop $($group.Name) | Review: $($itemReview.Count) | Historical: $($itemHistory.Count)" -ForegroundColor Cyan
    foreach ($code in @($itemReview | Group-Object Code | Sort-Object Name)) {
        Write-Host "  [$($code.Name)] $($code.Count)" -ForegroundColor Yellow
    }
    foreach ($finding in $itemReview) {
        if ($shown -ge 15) { break }
        Write-Host "  $($finding.Code): $($finding.Source)" -ForegroundColor Yellow
        if ($finding.Requested) { Write-Host "    Requested: $($finding.Requested)" }
        foreach ($path in $finding.Found) { Write-Host "    Found: $(if ([string]::IsNullOrWhiteSpace($path)) {'<empty>'} else {$path})" }
        $shown++
    }
    if ($itemHistory.Count) {
        Write-Host "  [INFO] $($itemHistory.Count) older bounds; newer same-ID candidates found."
    }
}
if ($review.Count -gt $shown -or $historical.Count) { Write-Host 'Full finding details and candidate paths are in the JSON report.' }
if ($historical.Count) { Write-Host 'Historical classification is static evidence, not confirmation of the loaded mod version.' }
foreach ($issue in @($issues | Select-Object -First 10)) { Write-Warning $issue }
New-Item -ItemType Directory -Force -Path $ReportDirectory | Out-Null
$report=Join-Path $ReportDirectory ('platform-'+$Mode+'-'+(Get-Date -Format yyyyMMdd-HHmmss)+'-'+[guid]::NewGuid().ToString('N').Substring(0,8)+'.json')
[pscustomobject]@{
    SchemaVersion=1; TimestampUtc=[DateTime]::UtcNow.ToString('o'); Mode=$Mode; Target='Linux'
    GameVersion=$GameVersion.ToString(); Status=$status; WorkshopItems=$items; ItemsScanned=$itemCount
    XmlFilesScanned=$filesScanned; ReferencesScanned=$referencesScanned; MetadataScanned=$metadataScanned
    MaxXmlFiles=$MaxXmlFiles; ElapsedSeconds=[Math]::Round($clock.Elapsed.TotalSeconds,2)
    Scope='Installed Workshop variants; animation XML x_extends and mod.info version bounds. Historical bounds have a newer same-ID candidate; actual game selection is not verified. Local references may be resolved elsewhere.'
    ReviewFindings=$review.Count; HistoricalVersionBounds=$historical.Count; WorkshopItemsWithFindings=$groups.Count
    Findings=$findings.ToArray(); ScanIssues=$issues.ToArray()
} | ConvertTo-Json -Depth 7 | Set-Content -LiteralPath $report -Encoding UTF8
Write-Host "Result: $status | Report: $report" -ForegroundColor Cyan
Write-Host 'Read-only. No Workshop files, game settings or server state modified.'
if ($issues.Count) { exit 1 }; if ($findings.Count) { exit 2 }; exit 0
