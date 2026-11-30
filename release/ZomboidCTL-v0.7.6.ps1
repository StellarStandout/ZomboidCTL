# ZomboidCTL v0.7.6 unified launcher (Windows PowerShell 5.1)
[CmdletBinding()]
param(
    [ValidateSet('Client','Server')][string]$Role,
    [string]$WorkshopRoot,
    [switch]$NoBanner,
    [switch]$ReleaseCheck,
    [switch]$ManagedLaunch
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'ZomboidCTL-Updater.ps1')
. (Join-Path $PSScriptRoot 'ZomboidCTL-Config.ps1')
. (Join-Path $PSScriptRoot 'ZomboidCTL-Native.ps1')
. (Join-Path $PSScriptRoot 'ZomboidCTL-Diagnostics.ps1')
. (Join-Path $PSScriptRoot 'ZomboidCTL-Deployment.ps1')
. (Join-Path $PSScriptRoot 'ZomboidCTL-Reports.ps1')
. (Join-Path $PSScriptRoot 'ZomboidCTL-Setup.ps1')
$initialRole=$Role
$initialWorkshopRoot=$WorkshopRoot
$activeConfig=$null
$remoteBundle='zctl-modules-0.7.6'
$importer='ZomboidCTL-Importer-v0.4.2.ps1'
$scanner='ZomboidCTL-ConflictScanner-v0.4.ps1'
$rollbackModule='ZomboidCTL-Rollback-v0.3.2.ps1'
$platformModule='ZomboidCTL-PlatformScanner-v0.4.ps1'
$doctorModule='ZomboidCTL-Doctor.ps1'
$ps = Join-Path $PSHOME 'powershell.exe'
$entryPoint=$PSCommandPath
$reportDir = Join-Path $HOME 'Downloads\ZomboidLogs'
$settingsDir = Join-Path $env:LOCALAPPDATA 'ZomboidCTL'
$settingsPath = Join-Path $settingsDir 'settings.json'
$settings = [pscustomobject]@{ AutoCollectLogs=$false; BannerColor='White'; LogMinutes=15 }
if (Test-Path -LiteralPath $settingsPath) {
    try {
        $saved = Get-Content -LiteralPath $settingsPath -Raw | ConvertFrom-Json
        if ($saved.AutoCollectLogs -is [bool]) { $settings.AutoCollectLogs=$saved.AutoCollectLogs }
        if ($saved.BannerColor -in [Enum]::GetNames([ConsoleColor])) { $settings.BannerColor=$saved.BannerColor }
        if ($saved.LogMinutes -is [int] -and $saved.LogMinutes -ge 1 -and $saved.LogMinutes -le 1440) { $settings.LogMinutes=$saved.LogMinutes }
    } catch { Write-Warning 'Invalid settings file; using safe defaults.' }
}
function Save-Settings {
    New-Item -ItemType Directory -Force -Path $settingsDir | Out-Null
    $settings | ConvertTo-Json | Set-Content -LiteralPath $settingsPath -Encoding UTF8
}
function Show-Banner {
    if (!$NoBanner) {
        $banner = @'
  ____                _            _      _    ___   _____   _
 |_  /  ___   _ __   | |__   ___  (_)  __| |  / __| |_   _| | |
  / /  / _ \ | '  \  | '_ \ / _ \ | | / _` | | (__    | |   | |__
 /___| \___/ |_|_|_| |_.__/ \___/ |_| \__,_|  \___|   |_|   |____|
'@
        Write-Host $banner -ForegroundColor $settings.BannerColor
    }
    Write-Host "ZomboidCTL v0.7.6 | $env:COMPUTERNAME | $(if ($activeConfig) {$Role} else {'Not configured'})" -ForegroundColor Cyan
    Write-Host "Automatic log capture after live import attempts: $($settings.AutoCollectLogs)"
    Write-Host ('=' * 66)
}
function Invoke-Module([string]$File,[string[]]$Arguments,[switch]$RequireSuccess) {
    $path = Join-Path $PSScriptRoot $File
    if (!(Test-Path -LiteralPath $path -PathType Leaf)) { throw "Missing module: $File" }
    if ($Arguments -notcontains '-SelfTest') {
        if (!$activeConfig) { throw 'Run Setup Wizard first.' }
        $Arguments=@($Arguments)+@('-ConfigData',(ConvertTo-ZctlConfigData $activeConfig))
    }
    & $ps -NoProfile -ExecutionPolicy Bypass -File $path @Arguments
    $moduleCode=$LASTEXITCODE
    Write-Host "Module exit code: $moduleCode"
    if ($RequireSuccess -and $moduleCode -ne 0) { throw "Regression tests failed: $File (exit $moduleCode)" }
}
function ConvertTo-ZctlEncodedCommand([string]$Script) {
    # Explicitly return a nonzero exit on a terminating remote error.
    $Script = '$ErrorActionPreference=''Stop''; $ProgressPreference=''SilentlyContinue''; try {' + "`n" + $Script + "`n" + 'exit 0 } catch { if ($_.Exception.Message -ceq ''Missing or mismatched remote module. Run Setup > Install server modules.'') { [Console]::Error.WriteLine($_.Exception.Message) } else { [Console]::Error.WriteLine(''Remote command failed. Check server configuration and module access.'') }; exit 1 }'
    $encoded=[Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($Script))
    if ($encoded.Length -gt 6800) {
        # Compress only locally constructed code. Config strings are serialized, not evaluated.
        $bytes=[Text.Encoding]::UTF8.GetBytes($Script)
        $memory=New-Object IO.MemoryStream
        $gzip=[IO.Compression.GZipStream]::new($memory,[IO.Compression.CompressionMode]::Compress,$true)
        try { $gzip.Write($bytes,0,$bytes.Length) } finally { $gzip.Dispose() }
        $payload=[Convert]::ToBase64String($memory.ToArray()); $memory.Dispose()
        $wrapper="try { `$m=[IO.MemoryStream]::new([Convert]::FromBase64String('$payload'));`$g=[IO.Compression.GZipStream]::new(`$m,[IO.Compression.CompressionMode]::Decompress);`$r=[IO.StreamReader]::new(`$g); `$global:LASTEXITCODE=0; & ([scriptblock]::Create(`$r.ReadToEnd())); exit `$LASTEXITCODE } catch { [Console]::Error.WriteLine('Remote command wrapper failed. Check server access.'); exit 1 }"
        $encoded=[Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($wrapper))
    }
    if ($encoded.Length -gt 7500) { throw 'Remote command exceeds the Windows SSH command length limit. Shorten configured paths.' }
    return $encoded
}
function Invoke-Remote([string]$Script,[switch]$Interactive) {
    $script:RemoteExitCode=1
    if (!$activeConfig -or $Role -ne 'Client') { throw 'A Client profile is required.' }
    $encoded=ConvertTo-ZctlEncodedCommand $Script
    $sshArgs=@('-p',[string]$activeConfig.SshPort,'-o','ConnectTimeout=10','-o','ServerAliveInterval=15','-o','ServerAliveCountMax=2')
    if ($Interactive) { $sshArgs+='-t' }
    $sshArgs+=@($server,"powershell.exe -NoProfile -ExecutionPolicy Bypass -EncodedCommand $encoded")
    & ssh.exe @sshArgs
    $script:RemoteExitCode=$LASTEXITCODE
}
function Collect-Logs {
    $script:LastLogPath = $null
    New-Item -ItemType Directory -Force -Path $reportDir | Out-Null
    $file = Join-Path $reportDir ("ZomboidCTL-server-" + (Get-Date -Format yyyyMMdd-HHmmss) + '-' + [guid]::NewGuid().ToString('N').Substring(0,8) + '.txt')
    $minutes = $settings.LogMinutes
    Write-Host "Collecting the last $minutes minutes (up to $script:ZctlLogTailLimit lines)."
    if ($Role -eq 'Client') {
        $duration=ConvertTo-ZctlLiteral ("${minutes}m")
        $remoteScript=(New-ZctlRemoteContext)+'$r=Invoke-ZctlNative (Get-ZctlDockerExe $c) @(''logs'',''--since'','+$duration+',''--tail'',([string]$script:ZctlLogTailLimit),''--timestamps'',$c.ContainerName) 120 ''Docker log collection''; if ($r.Out) { Write-Output $r.Out }; if ($r.Err) { Write-Output $r.Err }; exit $r.Code'
        $oldPreference=$ErrorActionPreference
        try {
            $ErrorActionPreference='Continue'
            Invoke-Remote $remoteScript 2>&1 | Out-File -LiteralPath $file -Encoding UTF8 -ErrorAction Stop
            $code=$script:RemoteExitCode
        } finally { $ErrorActionPreference=$oldPreference }
    } else {
        $exe=Get-ZctlDockerExe $activeConfig
        $r=Invoke-ZctlNative $exe @('logs','--since',"${minutes}m",'--tail',([string]$script:ZctlLogTailLimit),'--timestamps',$activeConfig.ContainerName) 120 'Docker log collection'
        $logText=$r.Out
        if ($r.Err) { $logText+="`r`n"+$r.Err }
        [IO.File]::WriteAllText($file,$logText,[Text.UTF8Encoding]::new($true))
        $code=$r.Code
    }
    if ($code -ne 0) { throw "Log collection failed (exit $code). Partial output: $file" }
    $script:LastLogPath = $file
    $scan = Read-ZctlLog -Lines ([IO.File]::ReadLines($file)) -CountOnly
    if ($scan.TimestampedLines -eq 0) { Write-Warning 'EMPTY_LOG: no timestamped entries returned for this time window.' }
    if ($scan.LogLineLimitReached) { Write-Warning 'LOG_LINE_LIMIT: 250000-line limit reached; older entries may be omitted.' }
    Write-Host "Logs saved: $file" -ForegroundColor Green
}
function Run-Import([bool]$Preview) {
    $flags = @()
    if ($Preview) { $flags += '-PreviewOnly' }
    try {
        $mode=if ($Preview) {'Preview'} else {'Live'}
        Invoke-ZctlReportedModule $importer 'import' $mode $flags -Interactive
    } finally {
        if (!$Preview -and $settings.AutoCollectLogs) {
            try { Collect-Logs } catch { Write-Warning $_.Exception.Message }
        }
    }
    if (!$Preview -and (Read-Host 'Run readiness check after import attempt? [y/N]') -match '^[Yy]$') { Invoke-Readiness }
}
function Get-ServerReport {
    $script:FreshReportPath = $null
    if ($Role -eq 'Server') { Invoke-Module $scanner @('-Mode','Server','-Build','42'); return }
    New-Item -ItemType Directory -Force -Path $reportDir | Out-Null
    $run = 'scan-' + [guid]::NewGuid().ToString('N')
    Invoke-ZctlRemoteModule $scanner @('-Mode','Server','-Build','42','-NoProgress','-ReportDirectory',('.\'+$run))
    $code = $script:RemoteExitCode
    if ($code -notin @(0,1,2)) { throw "Remote scan failed (exit $code)." }
    $dest = Join-Path $reportDir $run
    New-Item -ItemType Directory -Force -Path $dest | Out-Null
    & scp.exe -P $activeConfig.SshPort -o ConnectTimeout=10 "${server}:${remoteDir}/$run/*.json" $dest
    if ($LASTEXITCODE -ne 0) { throw 'Report transfer failed.' }
    $reports = @(Get-ChildItem -LiteralPath $dest -File -Filter '*.json')
    if ($reports.Count -ne 1) { throw 'Expected exactly one server report.' }
    $script:FreshReportPath = $reports[0].FullName
    Write-Host "Server report: $($reports[0].FullName)" -ForegroundColor Green
}
function Read-UsableServerReport([string]$Path) {
    if ([string]::IsNullOrWhiteSpace($Path) -or !(Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw 'Report file not found. Enter a file path, not a PowerShell command.'
    }
    $data = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
    if ($data.SchemaVersion -ne 2 -or $data.Mode -ne 'Server' -or $data.Build -ne '42' -or $data.Status -notin @('NO_DUPLICATE_IDS_FOUND','CONFLICTS_FOUND')) {
        throw 'Report must be a complete Build 42 server report.'
    }
    if ($data.TargetKey -cne (Get-ZctlTargetKey $activeConfig)) { throw 'Report is from another profile or an older release; generate a fresh report.' }
    return $data
}
function Find-LatestServerReport {
    if (!(Test-Path -LiteralPath $reportDir -PathType Container)) { return }
    foreach ($file in @(Get-ChildItem -LiteralPath $reportDir -Recurse -File -Filter 'conflicts-Server-*.json' | Sort-Object LastWriteTimeUtc -Descending)) {
        try {
            $data = Read-UsableServerReport $file.FullName
            return [pscustomobject]@{ Path=$file.FullName; Name=$file.Name; Timestamp=$data.TimestampUtc }
        } catch { Write-Host "Skipping unusable report: $($file.Name)" -ForegroundColor Yellow }
    }
}
function Select-ServerReport {
    $latest = Find-LatestServerReport
    Write-Host "`nZomboidCTL // Client-Server Comparison" -ForegroundColor Cyan
    if ($latest) {
        Write-Host "Latest usable report: $($latest.Name)"
        Write-Host "Scan timestamp (UTC): $($latest.Timestamp)"
        Write-Host '[1] Use latest report (may be stale)'
    } else { Write-Host 'No usable local server report found.' -ForegroundColor Yellow }
    Write-Host '[2] Generate fresh server report'
    Write-Host '[3] Enter report path'
    Write-Host '[0] Return to menu'
    $selection = Read-Host 'Select'
    switch ($selection) {
        '1' {
            if (!$latest) { throw 'No usable server report; choose option 2 or 3.' }
            return $latest.Path
        }
        '2' {
            # Existing helper writes its messages to the host. Discard incidental native stdout.
            Get-ServerReport | Out-Host
            if (!$script:FreshReportPath) { throw 'No fresh report was downloaded.' }
            $null = Read-UsableServerReport $script:FreshReportPath
            return $script:FreshReportPath
        }
        '3' {
            $path = (Read-Host 'Full path to server JSON report').Trim().Trim('"')
            $null = Read-UsableServerReport $path
            return $path
        }
        '0' { return }
        default { throw 'Unknown selection.' }
    }
}
function Get-LogSummary([object[]]$Events) {
    # Docker stderr and stdout may be interleaved out of chronological order.
    $sessions = New-Object 'System.Collections.Generic.List[object]'
    $current = [pscustomobject]@{ StartUtc=$null; GameVersion=$null; Started=$false; Events=(New-Object 'System.Collections.Generic.List[object]') }
    foreach ($logEvent in @($Events | Sort-Object Timestamp,SourceLine)) {
        if ($logEvent.Code -eq 'STARTUP_ATTEMPT') {
            if ($current.Events.Count) { $sessions.Add($current) }
            $current = [pscustomobject]@{ StartUtc=$logEvent.Timestamp; GameVersion=$logEvent.Detail; Started=$false; Events=(New-Object 'System.Collections.Generic.List[object]') }
        }
        $current.Events.Add($logEvent)
        if ($logEvent.Code -eq 'SERVER_STARTED') { $current.Started=$true }
    }
    if ($current.Events.Count) { $sessions.Add($current) }
    foreach ($session in $sessions) {
        [pscustomobject]@{
            StartUtc=$session.StartUtc
            GameVersion=$session.GameVersion
            StartupMarkerObserved=$session.Started
            Counts=@($session.Events | Group-Object Code | Sort-Object Name | ForEach-Object { [pscustomobject]@{ Code=$_.Name; Count=$_.Count } })
            Events=$session.Events.ToArray()
        }
    }
}
function Invoke-LogAnalysis([string]$Path) {
    if (!(Test-Path -LiteralPath $Path -PathType Leaf)) { throw 'Log file not found.' }
    $file = Get-Item -LiteralPath $Path
    if ($file.Length -eq 0) { Write-Warning 'EMPTY_LOG: no data. Increase the collection window.' }
    Write-Host "Analyzing $($file.Name)..." -ForegroundColor Cyan
    $scan = Read-ZctlLog -Lines ([IO.File]::ReadLines($file.FullName))
    $events = $scan.Events
    $unclassified = @($events | Where-Object Code -eq 'UNCLASSIFIED_ERROR').Count
    $recognized = $events.Count - $unclassified
    if ($scan.LogLineLimitReached) { Write-Warning 'LOG_LINE_LIMIT: source is at or above 250000 timestamped lines; older entries may be omitted.' }
    $sessions = @(Get-LogSummary $events)
    $guidance = @{
        REQUIRED_MOD_MISSING='Verify Mods= against the installed mod.info; review Workshop IDs and dependencies.'
        ANIMATION_XML_ERROR='Inspect XML and case-sensitive asset paths; missing files and engine path handling are possible.'
        ANIMATION_ASSET_DIRECTORY_MISSING='Animation asset directory was absent during scanning. Advisory; inspect the mod layout if animation problems occur.'
        UNCLASSIFIED_ERROR='Error record not matched by a known rule. Review the source log; severity is not established.'
        CHECKSUM_MISMATCH='Compare client/server Workshop providers and file integrity; retain checksum enforcement.'
        WORLD_METADATA_ERROR='Investigate separately; preserve the world and compare with baseline logs.'
        WORKSHOP_DOWNLOAD_FAILED='Check Workshop availability, connectivity and Steam download logs.'
    }
    Write-Host "Timestamped lines: $($scan.TimestampedLines)"
    Write-Host "Recognized events: $recognized | Unclassified errors: $unclassified | Startup attempts: $(@($events | Where-Object Code -eq 'STARTUP_ATTEMPT').Count)"
    foreach ($session in $sessions) {
        $heading = if ($session.StartUtc) { $session.StartUtc } else { 'Partial history (start not captured)' }
        Write-Host "`nStartup/time group: $heading" -ForegroundColor Cyan
        Write-Host "SERVER STARTED marker observed: $($session.StartupMarkerObserved)"
        foreach ($count in $session.Counts) {
            $color = if ($guidance.ContainsKey($count.Code)) {'Yellow'} else {'Gray'}
            Write-Host "  $($count.Code): $($count.Count)" -ForegroundColor $color
            if ($guidance.ContainsKey($count.Code)) { Write-Host "    $($guidance[$count.Code])" }
        }
        foreach ($detail in @($session.Events | Where-Object { $_.Code -eq 'REQUIRED_MOD_MISSING' -and $_.Detail } | Select-Object -ExpandProperty Detail -Unique)) { Write-Host "  Missing Mod ID: $detail" -ForegroundColor Yellow }
    }
    if (!$events.Count) { Write-Warning 'No recognized events or error records. This is not evidence of a healthy server.' }
    New-Item -ItemType Directory -Force -Path $reportDir | Out-Null
    $output = Join-Path $reportDir ('diagnostic-' + (Get-Date -Format yyyyMMdd-HHmmss) + '-' + [guid]::NewGuid().ToString('N').Substring(0,8) + '.json')
    [pscustomobject]@{
        SchemaVersion=1; SourceFile=$file.Name; Bytes=$file.Length
        AnalyzedUtc=[DateTime]::UtcNow.ToString('o'); RecognizedEvents=$recognized
        UnclassifiedErrors=$unclassified; TimestampedLines=$scan.TimestampedLines
        LogLineLimitReached=$scan.LogLineLimitReached
        StartupGroups=$sessions; Guidance=$guidance
        Status=$(if (!$events.Count) {'INCONCLUSIVE'} else {'EVENTS_REPORTED'})
    } | ConvertTo-Json -Depth 9 | Set-Content -LiteralPath $output -Encoding UTF8
    Write-Host "`nDiagnostic report: $output" -ForegroundColor Green
    Write-Host 'Historical analysis only. Startup markers do not prove current readiness or playability.'
}
function Select-LogAnalysis {
    $latest = Get-ChildItem -LiteralPath $reportDir -File -Filter '*.txt' -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^(?:ZomboidCTL-server-|[^-]+-PZ-)' } | Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1
    if ($latest) { Write-Host "Latest log: $($latest.Name) ($($latest.Length) bytes)" }
    Write-Host '[1] Analyze latest downloaded log'
    Write-Host '[2] Collect fresh logs and analyze'
    Write-Host '[3] Enter log file path'
    Write-Host '[0] Return'
    switch (Read-Host 'Select') {
        '1' { if (!$latest) { throw 'No downloaded logs found.' }; Invoke-LogAnalysis $latest.FullName }
        '2' { $script:LastLogPath=$null; Collect-Logs; if (!$script:LastLogPath) { throw 'No fresh log collected.' }; Invoke-LogAnalysis $script:LastLogPath }
        '3' { Invoke-LogAnalysis ((Read-Host 'Full log file path').Trim().Trim('"')) }
        '0' { return }
        default { throw 'Invalid option.' }
    }
}
function Test-LogAnalyzer {
    $temp = [IO.Path]::GetTempFileName()
    try {
        @(
            '2026-11-27T19:12:22.000000000Z ERROR: General > AnimNode.Parse> Exception thrown',
            '2026-11-27T19:11:04.000000000Z LOG : General > version=42.22.2 abc integrity=pending',
            '2026-11-27T19:11:13.000000000Z WARN : Mod > required mod "3786120850TacticalFlashlightAnimationB42" not found',
            '2026-11-27T19:12:20.000000000Z LOG : Network > *** SERVER STARTED ****',
            '2026-11-27T19:40:31.000000000Z LOG : General > version=42.22.2 abc integrity=pending',
            '2026-11-27T19:41:40.000000000Z LOG : Network > *** SERVER STARTED ****',
            '2026-11-27T19:48:34.000000000Z WARN : Multiplayer > Lua/script checksums do not match'
        ) | Set-Content -LiteralPath $temp -Encoding UTF8
        $events = @((Read-ZctlLog -Lines ([IO.File]::ReadLines($temp))).Events)
        if ($events.Count -ne 7) { throw 'Log classification test failed' }
        Write-Host '[PASS] Known log event recognition' -ForegroundColor Green
        $groups = @(Get-LogSummary $events)
        if ($groups.Count -ne 2 -or !$groups[0].StartupMarkerObserved -or !$groups[1].StartupMarkerObserved -or @($groups[0].Events | Where-Object Code -eq 'ANIMATION_XML_ERROR').Count -ne 1 -or @($groups[1].Events | Where-Object Code -eq 'ANIMATION_XML_ERROR').Count -ne 0) { throw 'Startup grouping test failed' }
        Write-Host '[PASS] Timestamp ordering and historical startup grouping' -ForegroundColor Green

        # Sanitized examples from the Build 42 server log.
        @(
            '2026-11-27T21:19:00.000000001Z ERROR: General > AdvancedAnimator$1.visitFileFailed> Exception thrown',
            '2026-11-27T21:19:00.000000002Z java.nio.file.NoSuchFileException: /workshop/mods/Sample/common/media/AnimSets at UnixException.translateToIOException(null:-1).',
            '2026-11-27T21:19:00.000000003Z ERROR: General > AdvancedAnimator$1.visitFileFailed> Exception thrown',
            '2026-11-27T21:19:00.000000004Z java.nio.file.NoSuchFileException: /workshop/mods/Sample/42/media/actiongroups at UnixException.translateToIOException(null:-1).',
            '2026-11-27T21:19:00.000000005Z ERROR: General > AdvancedAnimator$1.visitFileFailed> Exception thrown',
            '2026-11-27T21:19:00.000000006Z java.nio.file.AccessDeniedException: /workshop/mods/Sample/common/media/AnimSets',
            '2026-11-27T21:19:00.000000007Z ERROR: General > AdvancedAnimator$1.visitFileFailed> Exception thrown',
            '2026-11-27T21:19:00.000000008Z java.nio.file.NoSuchFileException: /workshop/mods/Sample/common/media/other.xml',
            '2026-11-27T21:19:00.000000009Z ERROR: General > AdvancedAnimator$1.visitFileFailed> Exception thrown',
            '2026-11-27T21:19:00.000000010Z LOG : General > unrelated line containing ERROR: text',
            '2026-11-27T21:19:00.000000011Z java.nio.file.NoSuchFileException: /workshop/mods/Sample/common/media/AnimSets',
            '2026-11-27T21:19:00.000000012Z ERROR: Sound > Missing ThumpSound Example',
            '2026-11-27T21:19:00.000000013Z ERROR: General > AnimNode.Parse> Exception thrown',
            '2026-11-27T21:19:00.000000014Z ERROR: General > invalid room metaID',
            '2026-11-27T21:19:00.000000015Z LOG : Network > Server is listening on port 16261 and port 16262'
        ) | Set-Content -LiteralPath $temp -Encoding UTF8
        $scan = Read-ZctlLog -Lines ([IO.File]::ReadLines($temp)) -GamePort 16261 -QueryPort 16262
        if ($scan.TimestampedLines -ne 15 -or !$scan.PortsListening -or $scan.Events.Count -ne 8 -or
            @($scan.Events | Where-Object Code -eq 'ANIMATION_ASSET_DIRECTORY_MISSING').Count -ne 2 -or
            @($scan.Events | Where-Object Code -eq 'UNCLASSIFIED_ERROR').Count -ne 4 -or
            @($scan.Events | Where-Object Code -eq 'ANIMATION_XML_ERROR').Count -ne 1 -or
            @($scan.Events | Where-Object Code -eq 'WORLD_METADATA_ERROR').Count -ne 1) { throw 'Animation and unclassified error fixture failed' }
        Write-Host '[PASS] Missing animation directories separated from XML and other errors' -ForegroundColor Green
        $groups = @(Get-LogSummary $scan.Events)
        if ($groups.Count -ne 1 -or $groups[0].StartUtc -or
            ($groups[0].Counts | Where-Object Code -eq 'UNCLASSIFIED_ERROR').Count -ne 4) { throw 'Unclassified historical count fixture failed' }
        Write-Host '[PASS] Unclassified errors counted in partial history' -ForegroundColor Green

        $line = '2026-11-27T21:19:00.000000000Z LOG : General > example'
        $below = Read-ZctlLog -Lines (@($line) * ($script:ZctlLogTailLimit - 1)) -CountOnly
        $atLimit = Read-ZctlLog -Lines (@($line) * $script:ZctlLogTailLimit) -CountOnly
        if ($below.LogLineLimitReached -or !$atLimit.LogLineLimitReached -or
            $atLimit.TimestampedLines -ne $script:ZctlLogTailLimit -or $atLimit.Events.Count -ne 0) { throw 'Log collection cap fixture failed' }
        Write-Host '[PASS] Log line limit boundary' -ForegroundColor Green
        Clear-Content -LiteralPath $temp
        if (@((Read-ZctlLog -Lines ([IO.File]::ReadLines($temp))).Events).Count -ne 0) { throw 'Empty log test failed' }
        Write-Host '[PASS] Empty logs produce no recognized events' -ForegroundColor Green
    } finally { Remove-Item -LiteralPath $temp -Force }
}
# Read-only evidence evaluation, executed locally or over SSH.
function Get-ReadinessState([object]$Evidence) {
    if (!$Evidence.InspectOk -or $Evidence.ChangedDuringProbe) { return 'UNKNOWN' }
    if ($Evidence.Restarting) { return 'INITIALIZING' }
    if (!$Evidence.Running) {
        return 'OFFLINE'
    }
    if (!$Evidence.LogsOk) { return 'UNKNOWN' }
    if ($Evidence.Health -eq 'unhealthy' -or $Evidence.MissingMods -gt 0 -or $Evidence.AnimationErrors -gt 0 -or $Evidence.DownloadFailures -gt 0) { return 'DEGRADED' }
    if ($Evidence.LogLineLimitReached) { return 'UNKNOWN' }
    if (!$Evidence.StartupMarker -or !$Evidence.PortsListening) {
        if ($Evidence.Health -eq 'starting' -or $Evidence.AgeSeconds -lt 180) { return 'INITIALIZING' }
        return 'UNKNOWN'
    }
    if ($Evidence.Health -eq 'starting') { return 'INITIALIZING' }
    return 'READY_FOR_TEST'
}
function Invoke-Readiness {
    Write-Host "`nZomboidCTL // Server Readiness" -ForegroundColor Cyan
    Write-Host '[1] Check current status (single snapshot)'
    Write-Host '[2] Wait for startup evidence (configurable timeout)'
    Write-Host '[0] Return'
    $wait=0
    switch (Read-Host 'Select') {
        '1' {}
        '2' {
            $value=Read-Host 'Maximum wait in seconds (15-600; default 120)'
            if (!$value) { $value='120' }
            if (![int]::TryParse($value,[ref]$wait) -or $wait -lt 15 -or $wait -gt 600) { throw 'Invalid wait duration.' }
        }
        '0' { return }
        default { throw 'Invalid option.' }
    }
    Write-Host 'Checking current container and current-instance logs...' -ForegroundColor Cyan
    if ($Role -eq 'Client') {
        $remoteScript=(New-ZctlRemoteContext)+'Invoke-ZctlReadinessProbe '+$wait+' (Get-ZctlDockerExe $c) $c.ContainerName $c.GamePort $c.QueryPort'
        $raw=@(Invoke-Remote $remoteScript)
        if ($script:RemoteExitCode -ne 0) { throw 'Remote readiness query failed; state UNKNOWN.' }
    } else { $raw=@(Invoke-ZctlReadinessProbe $wait (Get-ZctlDockerExe $activeConfig) $activeConfig.ContainerName $activeConfig.GamePort $activeConfig.QueryPort) }
    $result=($raw -join "`n") | ConvertFrom-Json
    $e=$result.Evidence
    if (!$e) { throw 'No readiness evidence returned.' }
    $status=Get-ReadinessState $e
    if ($wait -gt 0 -and $status -eq 'READY_FOR_TEST' -and !$result.Settled) { $status='UNKNOWN'; Write-Warning 'Startup evidence did not remain stable for the required observation window.' }
    Write-Host "Container running: $($e.Running) | Docker health: $($e.Health)"
    Write-Host "Container started (UTC): $($e.StartedAt)"
    Write-Host "Current-instance logs read: $($e.LogsOk)"
    Write-Host "Startup marker observed: $($e.StartupMarker)"
    Write-Host "Game port listening marker observed: $($e.PortsListening)"
    Write-Host "Missing mod errors: $($e.MissingMods) | Animation XML errors: $($e.AnimationErrors) | Workshop download failures: $($e.DownloadFailures)"
    Write-Host "Advisory: world metadata errors: $($e.WorldMetadataErrors) | Historical checksum mismatches during this instance: $($e.ChecksumMismatches)"
    Write-Host "Advisory: missing animation asset directories: $($e.AnimationAssetDirectoriesMissing) | Unclassified errors: $($e.UnclassifiedErrors)"
    if ($e.LogLineLimitReached) { Write-Warning 'LOG_LINE_LIMIT: current-instance history may be incomplete.' }
    if ($e.Problem) { Write-Warning 'One or more Docker queries failed; inspect server manually.' }
    Write-Host "Result: $status" -ForegroundColor $(if ($status -eq 'READY_FOR_TEST') {'Green'} elseif ($status -eq 'OFFLINE') {'Red'} else {'Yellow'})
    Write-Host 'This is evidence of startup, not proof that a player can connect. No changes made.'
    New-Item -ItemType Directory -Force -Path $reportDir | Out-Null
    $path=Join-Path $reportDir ('readiness-' + (Get-Date -Format yyyyMMdd-HHmmss) + '-' + [guid]::NewGuid().ToString('N').Substring(0,8) + '.json')
    [pscustomobject]@{ SchemaVersion=1; TimestampUtc=[DateTime]::UtcNow.ToString('o'); Status=$status; Evidence=$e; WaitSeconds=$wait; ElapsedSeconds=$result.ElapsedSeconds; Settled=$result.Settled } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $path -Encoding UTF8
    Write-Host "Report: $path"
}
function Test-Readiness {
    $e=[pscustomobject]@{ LogLineLimitReached=$false; AnimationAssetDirectoriesMissing=23; UnclassifiedErrors=48; InspectOk=$true; ChangedDuringProbe=$false; Running=$true; Restarting=$false; LogsOk=$true; Health='healthy'; MissingMods=0; AnimationErrors=0; DownloadFailures=0; StartupMarker=$true; PortsListening=$true; AgeSeconds=600 }
    if ((Get-ReadinessState $e) -ne 'READY_FOR_TEST') { throw 'Readiness fixture failed' }
    Write-Host '[PASS] Advisory and unclassified errors do not by themselves block readiness' -ForegroundColor Green
    $e.LogLineLimitReached=$true
    if ((Get-ReadinessState $e) -ne 'UNKNOWN') { throw 'Incomplete log coverage fixture failed' }
    $e.LogLineLimitReached=$false
    Write-Host '[PASS] Capped log history cannot establish readiness' -ForegroundColor Green
    $e.AnimationErrors=2
    if ((Get-ReadinessState $e) -ne 'DEGRADED') { throw 'Degraded fixture failed' }
    Write-Host '[PASS] Startup marker does not mask animation errors' -ForegroundColor Green
    $e.AnimationErrors=0; $e.Running=$false
    if ((Get-ReadinessState $e) -ne 'OFFLINE') { throw 'Offline fixture failed' }
    Write-Host '[PASS] Offline classification' -ForegroundColor Green
    $e.Running=$true; $e.StartupMarker=$false; $e.AgeSeconds=20
    if ((Get-ReadinessState $e) -ne 'INITIALIZING') { throw 'Initializing fixture failed' }
    $e.ChangedDuringProbe=$true
    if ((Get-ReadinessState $e) -ne 'UNKNOWN') { throw 'Changed instance fixture failed' }
    Write-Host '[PASS] Initializing and changed-instance classification' -ForegroundColor Green
}
function Invoke-RollbackMenu {
    Write-Host '[1] Preview rollback (read-only)'
    Write-Host '[2] Restore mod settings from backup (confirmation required)'
    Write-Host '[0] Return'
    $preview=$false
    switch (Read-Host 'Select') {
        '1' { $preview=$true }
        '2' {}
        '0' { return }
        default { throw 'Invalid choice.' }
    }
    $flags=@(); if ($preview) { $flags+='-PreviewOnly' }
    $mode=if ($preview) {'Preview'} else {'Live'}
    Invoke-ZctlReportedModule $rollbackModule 'rollback' $mode $flags -Interactive
    if (!$preview -and (Read-Host 'Run readiness check now? [y/N]') -match '^[Yy]$') { Invoke-Readiness }
}
function Invoke-PlatformMenu {
    Write-Host "`nZomboidCTL // Platform Compatibility" -ForegroundColor Cyan
    Write-Host '[1] Scan one installed local Workshop item (Linux preflight)'
    Write-Host '[2] Scan one installed server Workshop item'
    Write-Host '[3] Scan all configured server Workshop items'
    Write-Host '[0] Return'
    $choice=Read-Host 'Select'
    if ($choice -eq '0') { return }
    if ($choice -notin @('1','2','3')) { throw 'Invalid option.' }
    $file=$platformModule
    $id=$null
    if ($choice -in @('1','2')) {
        $id=(Read-Host 'Numeric Steam Workshop ID').Trim()
        if ($id -notmatch '^\d{1,20}$') { throw 'Enter a numeric Workshop ID.' }
    }
    if ($choice -eq '1') {
        if ($Role -ne 'Client') { throw 'Run the client preflight in Client mode.' }
        Invoke-Module $file @('-Mode','Client','-WorkshopId',$id,'-WorkshopRoot',$WorkshopRoot)
        return
    }
    if ($Role -eq 'Server') {
        $flags=@('-Mode','Server'); if ($id) { $flags+=@('-WorkshopId',$id) }
        Invoke-Module $file $flags
        return
    }
    New-Item -ItemType Directory -Force -Path $reportDir | Out-Null
    $run='platform-'+[guid]::NewGuid().ToString('N')
    $flags=@('-Mode','Server','-ReportDirectory',('.\'+$run))
    if ($id) { $flags+=@('-WorkshopId',$id) }
    Invoke-ZctlRemoteModule $file $flags
    $code=$script:RemoteExitCode
    if ($code -notin @(0,1,2)) { throw "Remote platform scan failed (exit $code)." }
    $dest=Join-Path $reportDir $run
    New-Item -ItemType Directory -Force -Path $dest | Out-Null
    & scp.exe -P $activeConfig.SshPort -o ConnectTimeout=10 "${server}:${remoteDir}/$run/*.json" $dest
    if ($LASTEXITCODE -ne 0) { throw 'Report transfer failed. The remote report may still exist.' }
    $reports=@(Get-ChildItem -LiteralPath $dest -File -Filter 'platform-Server-*.json')
    if ($reports.Count -ne 1) { throw 'Expected exactly one platform report.' }
    Write-Host "Platform report: $($reports[0].FullName)" -ForegroundColor Green
}
function Invoke-ZctlRegressionReport {
    $id=New-ZctlReportId
    $started=[DateTime]::UtcNow.ToString('o')
    $mode=if ($activeConfig) {$Role} else {'Not configured'}
    $result=$null; $errorType=$null
    Write-Host 'Running offline regression tests...' -ForegroundColor Cyan
    try {
        $result=Invoke-ZctlNative $ps @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',$entryPoint,'-ReleaseCheck') 120 'Regression suite'
        if ($result.Out) { Write-Host $result.Out.TrimEnd() }
        if ($result.Err) { Write-Host $result.Err.TrimEnd() -ForegroundColor Yellow }
    } catch {
        $errorType=$_.Exception.GetType().Name
        Write-Warning 'Regression suite could not complete; no success result is assumed.'
    }
    $status=Get-ZctlRegressionStatus $result
    $completed=[DateTime]::UtcNow.ToString('o')
    $count=if ($result) { [regex]::Matches($result.Out,'(?m)^\[PASS\]').Count } else {0}
    $exitCode=if ($result) {$result.Code} else {'Not available'}
    $log=@(
        "ZomboidCTL $script:ZctlReportVersion - regression report"
        "Computer: $env:COMPUTERNAME | Role: $mode"
        "Run: $id"
        "Started UTC: $started | Completed UTC: $completed"
        "Result: $status | Exit code: $exitCode | Passed checks: $count"
        "Error type: $errorType"
        ''
        '--- Test output ---'
        $(if ($result) {$result.Out} else {'No completed test output captured.'})
        '--- Error output ---'
        $(if ($result) {$result.Err} else {''})
    ) -join "`r`n"
    Write-ZctlReportText $reportDir (Get-ZctlReportName 'regression' $id) $log
    Write-Host "Regression result: $status ($count passed checks)" -ForegroundColor $(if ($status -eq 'PASS') {'Green'} else {'Yellow'})
}
function Test-CompleteRelease {
    Test-ZctlReports
    Test-ZctlReportModuleFailures
    Test-ZctlNative
    Test-ZctlDeployment
    foreach ($file in @($importer,$scanner,$rollbackModule,$platformModule,$doctorModule)) {
        Invoke-Module $file @('-SelfTest') -RequireSuccess
    }
    Test-LogAnalyzer
    Test-Readiness
    Test-ZctlUpdater
    Test-ZctlSetup
}
if ($ReleaseCheck) {
    Test-CompleteRelease
    Write-Output 'ZCTL_RELEASE_CHECK_OK'
    exit 0
}
function Activate-ZctlProfile($Config) {
    Assert-ZctlProfile $Config
    if ($initialRole -and $initialRole -ne $Config.Role) { throw 'Command-line role differs from stored profile. Use Setup Wizard to change roles.' }
    if ($initialWorkshopRoot) {
        $Config.WorkshopRoot=$initialWorkshopRoot
        Assert-ZctlProfile $Config
    }
    $script:activeConfig=$Config
    $script:Role=$Config.Role
    $script:WorkshopRoot=$Config.WorkshopRoot
    $script:server=$Config.SshTarget
    $script:remoteDir=$Config.ServerRoot
    $script:reportDir=$Config.ReportDirectory
}
function Invoke-SetupMenu {
    Write-Host "`nZomboidCTL // Setup and Configuration" -ForegroundColor Cyan
    Write-Host '[1] View current profile'
    Write-Host '[2] Run setup wizard / edit profile'
    Write-Host '[3] Install server modules (explicit confirmation)'
    Write-Host '[4] Environment and dependency check (read-only)'
    Write-Host '[0] Return'
    switch (Read-Host 'Select') {
        '1' { if (!$activeConfig) { Write-Host 'Not configured.' } else { Show-ZctlProfile $activeConfig } }
        '2' {
            $edited=Invoke-ZctlWizard $activeConfig
            if ($edited) { Activate-ZctlProfile $edited }
        }
        '3' { if (!$activeConfig) { throw 'Configure a profile first.' }; Install-ZctlServerModules }
        '4' { if (!$activeConfig) { throw 'Configure a profile first.' }; Invoke-ZctlDoctor }
        '0' { return }
        default { throw 'Invalid setup option.' }
    }
}
if (Test-Path -LiteralPath (Get-ZctlProfilePath)) {
    try { Activate-ZctlProfile (Read-ZctlProfile) } catch { Write-Warning "Profile not loaded: $($_.Exception.Message)" }
}
if (!$activeConfig) {
    Write-Host 'First run: no valid portable profile is loaded.' -ForegroundColor Yellow
    if ((Read-Host 'Run setup wizard now? [Y/n]') -notmatch '^[Nn]$') {
        try {
            $configured=Invoke-ZctlWizard $null
            if ($configured) { Activate-ZctlProfile $configured }
        } catch { Write-Warning $_.Exception.Message }
    }
}
function Invoke-AppUpdateMenu {
    Write-Host "`nZomboidCTL // Application Updates" -ForegroundColor Cyan
    Write-Host '[1] Install release ZIP from Downloads or another path'
    Write-Host '[2] Restore previous app release (not server mod settings)'
    Write-Host '[0] Return'
    switch (Read-Host 'Select') {
        '1' {
            $zip=Select-ZctlZip
            if ($zip) { Install-ZctlRelease $zip }
        }
        '2' { Restore-ZctlRelease }
        '0' { return }
        default { throw 'Invalid update menu option.' }
    }
}
function Restart-Zctl([string]$Entry) {
    if ($ManagedLaunch) { exit 75 }
    # For users who started this PS1 directly rather than through the stable dispatcher.
    $flags=@()
    if ($NoBanner) { $flags+='-NoBanner' }
    & $ps -NoProfile -ExecutionPolicy Bypass -File $Entry @flags
    exit $LASTEXITCODE
}
while ($true) {
    Show-Banner
    Write-Host '[01] Import Workshop mods (preview)'
    Write-Host '[02] Import Workshop mods (live; confirmation required)'
    Write-Host '[03] Conflict detection (this computer)'
    Write-Host '[04] Generate server conflict report'
    Write-Host '[05] Compare client with server report'
    Write-Host '[06] Collect server logs'
    Write-Host '[07] Run regression tests'
    Write-Host '[08] Settings'
    Write-Host '[09] Analyze server logs'
    Write-Host '[10] Server readiness verification'
    Write-Host '[11] Guarded rollback'
    Write-Host '[12] Platform compatibility scanner'
    Write-Host '[13] Setup and configuration'
    Write-Host '[00] Exit'
    $choice = Read-Host 'Select'
    if ($choice -in @('0','00','Q','q')) { break }
    try {
        if (!$activeConfig -and $choice -notmatch '^(0?[78]|13)$') { throw 'Configure ZomboidCTL through option 13 first.' }
        switch -Regex ($choice) {
            '^0?1$' { Run-Import $true }
            '^0?2$' { Run-Import $false }
            '^0?3$' {
                if ($Role -eq 'Client') { Invoke-Module $scanner @('-Mode','Client','-Build','42','-WorkshopRoot',$WorkshopRoot,'-NoBanner') }
                else { Invoke-Module $scanner @('-Mode','Server','-Build','42','-NoBanner') }
            }
            '^0?4$' { Get-ServerReport }
            '^0?5$' {
                if ($Role -ne 'Client') { throw 'Run client comparison in Client mode.' }
                $path = Select-ServerReport
                if (!$path) { break }
                Invoke-Module $scanner @('-Mode','Client','-Build','42','-WorkshopRoot',$WorkshopRoot,'-ServerReport',$path,'-NoBanner')
            }
            '^0?6$' { Collect-Logs }
            '^0?7$' { Invoke-ZctlRegressionReport }
            '^0?8$' {
                Write-Host "[1] Toggle automatic log collection ($($settings.AutoCollectLogs))"
                Write-Host "[2] Banner color ($($settings.BannerColor))"
                Write-Host "[3] Log window ($($settings.LogMinutes) minutes)"
                Write-Host '[4] Application updates'
                Write-Host '[0] Return'
                $setting = Read-Host 'Select setting'
                switch ($setting) {
                    '1' { $settings.AutoCollectLogs = !$settings.AutoCollectLogs; Save-Settings }
                    '2' { $color = Read-Host 'Console color (White, Cyan, Green, etc.)'; if ($color -notin [Enum]::GetNames([ConsoleColor])) { throw 'Invalid color.' }; $settings.BannerColor=$color; Save-Settings }
                    '3' { $n=0; if (![int]::TryParse((Read-Host 'Minutes (1-1440)'),[ref]$n) -or $n -lt 1 -or $n -gt 1440) { throw 'Invalid duration.' }; $settings.LogMinutes=$n; Save-Settings }
                    '4' { $entry=Invoke-AppUpdateMenu; if ($entry) { Restart-Zctl $entry } }
                    '0' {}
                }
            }
            '^0?9$' { Select-LogAnalysis }
            '^10$' { Invoke-Readiness }
            '^11$' { Invoke-RollbackMenu }
            '^12$' { Invoke-PlatformMenu }
            '^13$' { Invoke-SetupMenu }
            default { Write-Warning 'Unknown option.' }
        }
    } catch { Write-Warning $_.Exception.Message }
    $null = Read-Host 'Press Enter to return to menu'
}
