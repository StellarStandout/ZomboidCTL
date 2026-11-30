# Shared read-only log classification and readiness probe. No game state changes.
$script:ZctlLogTailLimit = 250000

function Read-ZctlLog {
    param(
        [System.Collections.IEnumerable]$Lines,
        [int]$GamePort,
        [int]$QueryPort,
        [switch]$CountOnly
    )
    $lineNumber = 0
    $timestampedLines = 0
    $portsListening = $false
    $events = New-Object 'System.Collections.Generic.List[object]'
    $pendingAnimation = $null
    foreach ($line in $Lines) {
        $lineNumber++
        if ($line -notmatch '^(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?Z)\s+(.*)$') {
            $pendingAnimation = $null
            continue
        }
        $timestampedLines++
        if ($CountOnly) { continue }
        $timestamp = $Matches[1]; $message = $Matches[2]

        # Only the immediately following exception line can establish this advisory.
        if ($pendingAnimation) {
            if ($message -match '^\s*java\.nio\.file\.NoSuchFileException:\s+.+[\\/](?:AnimSets|actiongroups)[\\/]?(?:\s+at\s+|$)') {
                $pendingAnimation.Code = 'ANIMATION_ASSET_DIRECTORY_MISSING'
            }
            $pendingAnimation = $null
        }
        if ($GamePort -gt 0 -and $QueryPort -gt 0 -and
            $message -match ('Server is listening on port '+$GamePort+'\b.*port '+$QueryPort+'\b')) {
            $portsListening = $true
        }

        $code = $null; $detail = ''
        switch -Regex ($message) {
            'version=([0-9.]+).*integrity=pending' { $code='STARTUP_ATTEMPT'; $detail=$Matches[1]; break }
            '\*\*\* SERVER STARTED' { $code='SERVER_STARTED'; break }
            'required mod "([^"]+)" not found' {
                $code='REQUIRED_MOD_MISSING'
                $candidate = $Matches[1]
                if ($candidate -match '^[A-Za-z0-9_.\\ -]{1,160}$') { $detail=$candidate }
                break
            }
            'AnimNode\.Parse> Exception thrown' { $code='ANIMATION_XML_ERROR'; break }
            'Lua/script checksums do not match' { $code='CHECKSUM_MISMATCH'; break }
            'invalid room metaID|duplicate RoomDef\.metaID' { $code='WORLD_METADATA_ERROR'; break }
            'Workshop: onItemDownloaded itemID=(\d+)' { $code='WORKSHOP_DOWNLOADED'; $detail=$Matches[1]; break }
            'Workshop:.*(?:onItemNotDownloaded|DownloadFailed|download failed)' { $code='WORKSHOP_DOWNLOAD_FAILED'; break }
            'Connected new client' { $code='CLIENT_CONNECTION'; break }
            'Shutdown handling (?:started|finished)' { $code='SHUTDOWN_EVENT'; break }
        }
        if (!$code -and $message -match '^ERROR:\s*') { $code = 'UNCLASSIFIED_ERROR' }
        if ($code) {
            $logEvent = [pscustomobject]@{ Timestamp=$timestamp; Code=$code; Detail=$detail; SourceLine=$lineNumber }
            $events.Add($logEvent)
            if ($code -eq 'UNCLASSIFIED_ERROR' -and $message -match 'AdvancedAnimator\$1\.visitFileFailed> Exception thrown') {
                $pendingAnimation = $logEvent
            }
        }
    }
    [pscustomobject]@{
        TimestampedLines=$timestampedLines
        LogLineLimitReached=($timestampedLines -ge $script:ZctlLogTailLimit)
        PortsListening=$portsListening
        Events=$events.ToArray()
    }
}

function Invoke-ZctlReadinessProbe {
    param([int]$WaitSeconds,[string]$DockerExe,[string]$Container,[int]$GamePort,[int]$QueryPort)
    $ErrorActionPreference='Stop'
    function Read-Docker([string[]]$Arguments) {
        Invoke-ZctlNative $DockerExe $Arguments 35 'Docker readiness query'
    }
    function Get-State {
        $result=Read-Docker @('inspect','--format','{{json .State}}',$Container)
        if ($result.Code -ne 0) { throw 'Docker inspect failed' }
        $result.Out | ConvertFrom-Json
    }
    function Get-Snapshot {
        $e=[pscustomobject]@{
            InspectOk=$false; Running=$false; Restarting=$false; Health='unknown'; StartedAt=$null
            AgeSeconds=0; LogsOk=$false; ChangedDuringProbe=$false; StartupMarker=$false; PortsListening=$false
            MissingMods=0; AnimationErrors=0; DownloadFailures=0; WorldMetadataErrors=0; ChecksumMismatches=0
            AnimationAssetDirectoriesMissing=0; UnclassifiedErrors=0
            TimestampedLines=0; LogLineLimitReached=$false
            LogTailLimit=$script:ZctlLogTailLimit; Problem=$null
        }
        try {
            $state=Get-State
            $e.InspectOk=$true; $e.Running=[bool]$state.Running; $e.Restarting=[bool]$state.Restarting
            $e.Health=if ($state.Health) { [string]$state.Health.Status } else { 'not-configured' }
            $e.StartedAt=[string]$state.StartedAt
            if (!$e.Running) { return $e }
            if ($e.StartedAt -notmatch '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?Z$') { throw 'Unexpected container start timestamp' }
            $parseable=$e.StartedAt -replace '(\.\d{7})\d+Z$','$1Z'
            $start=[DateTimeOffset]::Parse($parseable,[Globalization.CultureInfo]::InvariantCulture)
            $e.AgeSeconds=[Math]::Max(0,[int]([DateTimeOffset]::UtcNow-$start).TotalSeconds)
            $logs=Read-Docker @('logs','--since',$e.StartedAt,'--tail',([string]$script:ZctlLogTailLimit),'--timestamps',$Container)
            if ($logs.Code -ne 0) { throw 'Current-instance log query failed' }
            $e.LogsOk=$true
            $lines=($logs.Out + "`n" + $logs.Err) -split '\r?\n'
            $scan=Read-ZctlLog -Lines $lines -GamePort $GamePort -QueryPort $QueryPort
            $e.TimestampedLines=$scan.TimestampedLines
            $e.LogLineLimitReached=$scan.LogLineLimitReached
            $e.PortsListening=$scan.PortsListening
            foreach ($logEvent in $scan.Events) {
                switch ($logEvent.Code) {
                    'SERVER_STARTED' { $e.StartupMarker=$true }
                    'REQUIRED_MOD_MISSING' { $e.MissingMods++ }
                    'ANIMATION_XML_ERROR' { $e.AnimationErrors++ }
                    'WORKSHOP_DOWNLOAD_FAILED' { $e.DownloadFailures++ }
                    'WORLD_METADATA_ERROR' { $e.WorldMetadataErrors++ }
                    'CHECKSUM_MISMATCH' { $e.ChecksumMismatches++ }
                    'ANIMATION_ASSET_DIRECTORY_MISSING' { $e.AnimationAssetDirectoriesMissing++ }
                    'UNCLASSIFIED_ERROR' { $e.UnclassifiedErrors++ }
                }
            }
            $after=Get-State
            if ([string]$after.StartedAt -cne $e.StartedAt -or [bool]$after.Running -ne $e.Running -or [bool]$after.Restarting -ne $e.Restarting) { $e.ChangedDuringProbe=$true }
            if ($after.Health) { $e.Health=[string]$after.Health.Status }
        } catch {
            $e.Problem=$_.Exception.Message
            $e.LogsOk=$false
        }
        return $e
    }
    $clock=[Diagnostics.Stopwatch]::StartNew()
    $firstReady=$null
    $settled=$false
    do {
        $e=Get-Snapshot
        $candidate=$e.InspectOk -and $e.Running -and $e.LogsOk -and !$e.ChangedDuringProbe -and !$e.LogLineLimitReached -and $e.StartupMarker -and $e.PortsListening -and $e.Health -notin @('starting','unhealthy') -and ($e.MissingMods+$e.AnimationErrors+$e.DownloadFailures -eq 0)
        if ($candidate) {
            if ($null -eq $firstReady) { $firstReady=$clock.Elapsed.TotalSeconds }
            if ($clock.Elapsed.TotalSeconds-$firstReady -ge 10) { $settled=$true; break }
        } else { $firstReady=$null }
        if (!$e.InspectOk -or !$e.Running -or !$e.LogsOk -or $e.LogLineLimitReached -or $e.MissingMods -gt 0 -or $e.AnimationErrors -gt 0 -or $e.DownloadFailures -gt 0 -or $e.Health -eq 'unhealthy') { break }
        if ($WaitSeconds -eq 0 -or $clock.Elapsed.TotalSeconds -ge $WaitSeconds) { break }
        Start-Sleep -Seconds ([int][Math]::Min(5,[Math]::Max(1,$WaitSeconds-$clock.Elapsed.TotalSeconds)))
    } while ($true)
    [pscustomobject]@{ Evidence=$e; ElapsedSeconds=[Math]::Round($clock.Elapsed.TotalSeconds,2); WaitSeconds=$WaitSeconds; Settled=$settled } | ConvertTo-Json -Depth 5 -Compress
}
