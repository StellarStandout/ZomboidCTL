# Read-only server-side dependency and path checks.
[CmdletBinding()]
param([string]$ConfigData,[switch]$SelfTest,[string]$ReportId)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'ZomboidCTL-Config.ps1')
. (Join-Path $PSScriptRoot 'ZomboidCTL-Native.ps1')
. (Join-Path $PSScriptRoot 'ZomboidCTL-Reports.ps1')
function Get-DoctorStatus([bool]$ServerChecks,[bool]$PzmodFound) {
    if (!$ServerChecks) { return 'INCOMPLETE' }
    if (!$PzmodFound) { return 'PASS_LIMITED' }
    return 'PASS'
}
if ($SelfTest) {
    Test-ZctlConfig
    if ((Get-DoctorStatus $true $false) -ne 'PASS_LIMITED') { throw 'Missing pzmod must not fail server checks.' }
    if ((Get-DoctorStatus $false $true) -ne 'INCOMPLETE') { throw 'Missing server prerequisites must remain incomplete.' }
    if ((Get-DoctorStatus $true $true) -ne 'PASS') { throw 'Complete dependency check must pass.' }
    Write-Host '[PASS] Feature-specific dependency status'
    return
}
$c=Read-ZctlProfile $ConfigData
$report=New-ZctlOperationReport 'environment' 'Check' $ReportId $c
$report.Phase='DEPENDENCIES'
$report.Details=[pscustomobject]@{
    DockerCli=$false; Pzmod=$false; ContainerFound=$null
    ContainerRunning=$null; IniFound=$null; WorkshopFound=$null
}
try {
    function Invoke-Probe([string]$Exe,[string[]]$Arguments) {
        $result=Invoke-ZctlNative $Exe $Arguments 15 'Dependency probe'
        [pscustomobject]@{Code=$result.Code;Output=$result.Out.Trim()}
    }
    $okay=$true
    $pzmodFound=$false
    Write-Host '=== ZomboidCTL // Server Environment ===' -ForegroundColor Cyan
    try { $docker=Get-ZctlDockerExe $c; $report.Details.DockerCli=$true; Write-Host '[PASS] Docker CLI found' -ForegroundColor Green }
    catch { Write-Warning $_.Exception.Message; $okay=$false }
    try {
        $null=Get-ZctlPzmodExe $c
        $pzmodFound=$true
        $report.Details.Pzmod=$true
        Write-Host '[PASS] pzmod executable found (API configuration not tested)' -ForegroundColor Green
    } catch {
        Write-Host "[LIMITED] Mod importing requires pzmod: $($_.Exception.Message)" -ForegroundColor Yellow
    }
    if ($docker) {
        try {
            $report.Details.ContainerFound=$false
            $running=Invoke-Probe $docker @('inspect','--format','{{.State.Running}}',$c.ContainerName)
            if ($running.Code -ne 0) { throw 'Cannot inspect configured Docker container. Verify Docker access and container name.' }
            $report.Details.ContainerFound=$true
            if ($running.Output -cin @('true','false')) { $report.Details.ContainerRunning=($running.Output -ceq 'true') }
            Write-Host '[PASS] Container found' -ForegroundColor Green
            if ($running.Output -eq 'true') {
                $config=$c.ContainerConfigRoot+'/Server/'+$c.ServerIniName
                $report.Details.IniFound=$false
                if ((Invoke-Probe $docker @('exec',$c.ContainerName,'test','-f',$config)).Code -ne 0) { throw 'Configured INI not found in running container.' }
                $report.Details.IniFound=$true
                Write-Host '[PASS] Server INI found' -ForegroundColor Green
                $report.Details.WorkshopFound=$false
                if ((Invoke-Probe $docker @('exec',$c.ContainerName,'test','-d',$c.ServerWorkshopRoot)).Code -ne 0) { throw 'Configured Workshop directory not found in running container.' }
                $report.Details.WorkshopFound=$true
                Write-Host '[PASS] Server Workshop directory found' -ForegroundColor Green
            } else { Write-Warning 'Container is stopped; INI and Workshop paths cannot be checked without starting it.'; $okay=$false }
        } catch { Write-Warning $_.Exception.Message; $okay=$false }
    }
    $status=Get-DoctorStatus $okay $pzmodFound
    $report.Status=$status; $report.Phase='FINISHED'
    Write-Host ''
    switch ($status) {
        'PASS' {
            Write-Host '[PASS] Server prerequisites verified.' -ForegroundColor Green
            Write-Host 'Mod importing: pzmod detected; Steam API and live deployment not tested.'
        }
        'PASS_LIMITED' {
            Write-Host '[PASS] Server prerequisites verified.' -ForegroundColor Green
            Write-Host '[UNAVAILABLE] Mod importing (preview and live): pzmod not found or inaccessible.' -ForegroundColor Yellow
            Write-Host 'Docker-based diagnostics, log collection and Workshop scans remain available for testing.'
        }
        'INCOMPLETE' {
            Write-Host '[FAIL] Required server checks are incomplete. Review the warnings above.' -ForegroundColor Yellow
            Write-Host 'Feature availability depends on the individual prerequisites.'
        }
    }
    Write-Host 'Read-only checks. No server files or container state changed.'
    if ($status -eq 'INCOMPLETE') { exit 1 }
    exit 0
} catch {
    $report.Status='FAILED'
    $report.ErrorType=$_.Exception.GetType().Name
    throw
} finally {
    Complete-ZctlOperationReport $report $c
}
