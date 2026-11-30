# Structured operation summaries. Never record raw INIs, credentials or interactive SSH input.
$script:ZctlReportVersion='0.7.6'

function New-ZctlReportId {
    (Get-Date -Format yyyyMMdd-HHmmss)+'-'+[guid]::NewGuid().ToString('N').Substring(0,12)
}
function Get-ZctlReportName([string]$Operation,[string]$Id) {
    if ($Operation -cnotin @('import','rollback','environment','regression') -or
        $Id -cnotmatch '^\d{8}-\d{6}-[a-f0-9]{12}$') { throw 'Invalid report identity.' }
    $ext=if ($Operation -ceq 'regression') {'txt'} else {'json'}
    "$Operation-$Id.$ext"
}
function New-ZctlOperationReport([string]$Operation,[string]$Mode,[string]$Id,$Config) {
    if (!$Id) { $Id=New-ZctlReportId }
    $null=Get-ZctlReportName $Operation $Id
    [pscustomobject][ordered]@{
        SchemaVersion=1
        Version=$script:ZctlReportVersion
        Id=$Id
        Operation=$Operation
        Mode=$Mode
        Computer=$env:COMPUTERNAME
        TargetKey=(Get-ZctlTargetKey $Config)
        StartedUtc=[DateTime]::UtcNow.ToString('o')
        CompletedUtc=$null
        Source='MODULE'
        Status='FAILED'
        Phase='PRECHECK'
        ConfigurationWrite='NOT_ATTEMPTED'
        ContainerAction='NOT_ATTEMPTED'
        BackupId=$null
        BackupSettingsVerified=$false
        ErrorType=$null
        SSHExitCode=$null
        ClientChecks=$null
        Details=[pscustomobject]@{}
    }
}
function Get-ZctlOperationDirectory($Config) {
    # Client-role server modules run over SSH with the same serialized profile.
    # Do not write into the client's absolute Windows path on the remote host.
    if ($Config.Role -eq 'Client') { return [IO.Path]::Combine((Get-ZctlServerRoot $Config),'Reports') }
    $Config.ReportDirectory
}
function Write-ZctlReportText([string]$Directory,[string]$Name,[string]$Content) {
    # Best-effort evidence only: a report failure must not change deployment outcome.
    $temp=$null
    try {
        $null=[IO.Directory]::CreateDirectory($Directory)
        $path=[IO.Path]::Combine($Directory,$Name)
        $temp=$path+'.'+[guid]::NewGuid().ToString('N')+'.tmp'
        [IO.File]::WriteAllText($temp,$Content,[Text.UTF8Encoding]::new($false))
        [IO.File]::Move($temp,$path)
        Write-Host "Report: $path" -ForegroundColor Cyan
    } catch { Write-Warning 'Could not save report. Review console results; no operation will be retried.' }
    finally {
        if ($temp -and [IO.File]::Exists($temp)) {
            try { [IO.File]::Delete($temp) } catch { Write-Warning 'Temporary report file retained.' }
        }
    }
}
function Write-ZctlOperationReport($Report,[string]$Directory) {
    try {
        if (!$Report.CompletedUtc) { $Report.CompletedUtc=[DateTime]::UtcNow.ToString('o') }
        $name=Get-ZctlReportName $Report.Operation $Report.Id
        Write-ZctlReportText $Directory $name ($Report | ConvertTo-Json -Depth 6)
    } catch { Write-Warning 'Could not serialize operation report.' }
}
function Complete-ZctlOperationReport($Report,$Config) {
    try { Write-ZctlOperationReport $Report (Get-ZctlOperationDirectory $Config) }
    catch { Write-Warning 'Could not resolve operation report directory.' }
}
function Read-ZctlOperationReport([string]$Path,$Expected) {
    $file=Get-Item -LiteralPath $Path -ErrorAction Stop
    if ($file.PSIsContainer -or $file.Length -gt 65536) { throw 'Invalid operation report size.' }
    $r=Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
    $allowedStatus=switch ($Expected.Operation) {
        'import' { 'FAILED','CANCELLED','NO_CHANGES','PREVIEW','APPLIED' }
        'rollback' { 'FAILED','CANCELLED','NO_CHANGES','PREVIEW','ROLLED_BACK' }
        'environment' { 'FAILED','PASS','PASS_LIMITED','INCOMPLETE' }
    }
    if ($r.SchemaVersion -ne 1 -or $r.Version -cne $script:ZctlReportVersion -or
        $r.Id -cne $Expected.Id -or $r.Operation -cne $Expected.Operation -or
        $r.Mode -cne $Expected.Mode -or $r.TargetKey -cne $Expected.TargetKey -or
        $r.Source -cne 'MODULE' -or !$r.CompletedUtc -or
        $r.Status -cnotin $allowedStatus) {
        throw 'Operation report identity or status is invalid.'
    }
    if ($Expected.Mode -ne 'Live' -and $r.ConfigurationWrite -ne 'NOT_ATTEMPTED') {
        throw 'Read-only report contains a write result.'
    }
    if ($r.Status -in @('APPLIED','ROLLED_BACK') -and
        ($Expected.Mode -ne 'Live' -or $r.ConfigurationWrite -ne 'VERIFIED' -or $r.BackupSettingsVerified -isnot [bool] -or !$r.BackupSettingsVerified)) {
        throw 'Unverified configuration report cannot claim success.'
    }
    $r
}
function New-ZctlUnknownReport([string]$Operation,[string]$Mode,[string]$Id,$Config) {
    $r=New-ZctlOperationReport $Operation $Mode $Id $Config
    $r.Source='CALLER'
    $r.Status='UNKNOWN'
    $r.Phase='RESULT_NOT_CONFIRMED'
    $r.ConfigurationWrite='UNKNOWN'
    $r.ContainerAction='UNKNOWN'
    $r.BackupSettingsVerified=$null
    $r
}
function Get-ZctlRemoteOutcomeText($Receipt) {
    # SSH process status can be unreliable under a Windows interactive PTY.
    # Only a validated, run-specific module report establishes the operation result.
    if ($Receipt.Source -cne 'MODULE') { return 'Operation result: UNKNOWN (server report not confirmed).' }
    return "Operation result: $($Receipt.Status) (validated server report)."
}
function Get-ZctlRegressionStatus($Result) {
    if (!$Result) { return 'INCOMPLETE' }
    if ($Result.Code -eq 0 -and $Result.Out -match '(?m)^ZCTL_RELEASE_CHECK_OK\s*$') { return 'PASS' }
    'FAILED'
}
function Test-ZctlReports {
    $temp=Join-Path ([IO.Path]::GetTempPath()) ('zctl-reports-'+[guid]::NewGuid().ToString('N'))
    try {
        $c=New-ZctlProfile; $c.Role='Server'; $c.ReportDirectory=$temp
        $r=New-ZctlOperationReport 'import' 'Preview' (New-ZctlReportId) $c
        $r.Status='PREVIEW'; $r.Phase='FINISHED'
        Write-ZctlOperationReport $r $temp 6>$null
        $path=Join-Path $temp (Get-ZctlReportName $r.Operation $r.Id)
        $read=Read-ZctlOperationReport $path $r
        if ($read.Status -ne 'PREVIEW' -or $read.ConfigurationWrite -ne 'NOT_ATTEMPTED' -or !$read.CompletedUtc) { throw 'Report roundtrip failed.' }
        $rejected=$false
        try { $null=Read-ZctlOperationReport $path (New-ZctlOperationReport 'import' 'Preview' (New-ZctlReportId) $c) }
        catch { $rejected=$true }
        if (!$rejected) { throw 'Mismatched report accepted.' }
        $rejected=$false
        try { $null=Get-ZctlReportName 'import' '../invalid' } catch { $rejected=$true }
        if (!$rejected) { throw 'Unsafe report filename accepted.' }
        $before=(Get-FileHash -LiteralPath $path).Hash
        Write-ZctlReportText $temp (Get-ZctlReportName $r.Operation $r.Id) 'replacement' 3>$null 6>$null
        if ((Get-FileHash -LiteralPath $path).Hash -cne $before) { throw 'Existing report was overwritten.' }
        Write-Host '[PASS] Operation reports roundtrip, refuse overwrite and reject mismatched IDs and unsafe names' -ForegroundColor Green
        $live=New-ZctlOperationReport 'rollback' 'Live' (New-ZctlReportId) $c
        $live.Status='ROLLED_BACK'
        Write-ZctlOperationReport $live $temp 6>$null
        $rejected=$false
        try { $null=Read-ZctlOperationReport (Join-Path $temp (Get-ZctlReportName $live.Operation $live.Id)) $live }
        catch { $rejected=$true }
        if (!$rejected) { throw 'Unverified rollback was accepted as success.' }
        Write-Host '[PASS] Report reader refuses unverified successful deployment' -ForegroundColor Green
        $unknown=New-ZctlUnknownReport 'rollback' 'Live' (New-ZctlReportId) $c
        if ($unknown.Status -ne 'UNKNOWN' -or $unknown.ConfigurationWrite -ne 'UNKNOWN' -or $unknown.Source -ne 'CALLER') {
            throw 'Missing report must not imply deployment success.'
        }
        Write-Host '[PASS] Missing operation report produces an unknown outcome' -ForegroundColor Green
        $unknown.SSHExitCode=0
        $failed=New-ZctlOperationReport 'import' 'Preview' (New-ZctlReportId) $c
        Write-ZctlOperationReport $failed $temp 6>$null
        $failed=Read-ZctlOperationReport (Join-Path $temp (Get-ZctlReportName $failed.Operation $failed.Id)) $failed
        $failed.SSHExitCode=0
        $restored=New-ZctlOperationReport 'rollback' 'Live' (New-ZctlReportId) $c
        $restored.Status='ROLLED_BACK'; $restored.Phase='FINISHED'
        $restored.ConfigurationWrite='VERIFIED'; $restored.BackupSettingsVerified=$true
        Write-ZctlOperationReport $restored $temp 6>$null
        $restored=Read-ZctlOperationReport (Join-Path $temp (Get-ZctlReportName $restored.Operation $restored.Id)) $restored
        $restored.SSHExitCode=1
        if ((Get-ZctlRemoteOutcomeText $unknown) -cne 'Operation result: UNKNOWN (server report not confirmed).' -or
            (Get-ZctlRemoteOutcomeText $failed) -cne 'Operation result: FAILED (validated server report).' -or
            (Get-ZctlRemoteOutcomeText $restored) -cne 'Operation result: ROLLED_BACK (validated server report).') {
            throw 'Remote operation result must not be inferred from SSH process status.'
        }
        Write-Host '[PASS] Remote outcome is determined by the validated receipt, not SSH process exit code' -ForegroundColor Green
        if ((Get-ZctlRegressionStatus @{Code=0;Out='ZCTL_RELEASE_CHECK_OK'}) -ne 'PASS' -or
            (Get-ZctlRegressionStatus @{Code=0;Out='no completion marker'}) -ne 'FAILED' -or
            (Get-ZctlRegressionStatus @{Code=1;Out='ZCTL_RELEASE_CHECK_OK'}) -ne 'FAILED' -or
            (Get-ZctlRegressionStatus $null) -ne 'INCOMPLETE') { throw 'Regression status fixture failed.' }
        Write-Host '[PASS] Regression report requires both successful exit and completion marker' -ForegroundColor Green
    } finally {
        if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Recurse -Force }
    }
}
