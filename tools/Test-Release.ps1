# Run from any location with Windows PowerShell 5.1. No live server required.
[CmdletBinding()]
param(
    [string]$SourceDirectory,
    [string]$AnalyzerReportPath,
    [switch]$SkipAnalyzer
)
$ErrorActionPreference='Stop'
if ($PSVersionTable.PSEdition -ne 'Desktop' -or $PSVersionTable.PSVersion -lt [version]'5.1') {
    throw 'Run release validation in Windows PowerShell 5.1 (powershell.exe).'
}
if (!$SourceDirectory) { $SourceDirectory=Join-Path (Split-Path -Parent $PSScriptRoot) 'release' }
$source=(Resolve-Path -LiteralPath $SourceDirectory).Path
. (Join-Path $source 'ZomboidCTL-Updater.ps1')
$manifest=Read-ZctlPackage $source
Test-ZctlCandidate $source $manifest
if ($SkipAnalyzer) {
    Write-Warning 'Static analysis skipped; this is not a completed public release gate.'
    return
}
if (!(Get-Module -ListAvailable PSScriptAnalyzer)) {
    throw 'PSScriptAnalyzer is required. Install it for CurrentUser, then rerun validation.'
}
Import-Module PSScriptAnalyzer -ErrorAction Stop
$findings=@(Invoke-ScriptAnalyzer -Path $source -Recurse)
if ($AnalyzerReportPath) {
    $findings | Export-Csv -LiteralPath $AnalyzerReportPath -NoTypeInformation -Encoding UTF8
    Write-Host "Analyzer report: $AnalyzerReportPath"
}
if ($findings.Count) { $findings | Format-Table RuleName,Severity,ScriptName,Line,Message -AutoSize | Out-Host }
$securityRules=@('PSAvoidUsingInvokeExpression','PSAvoidUsingPlainTextForPassword','PSAvoidUsingConvertToSecureStringWithPlainText','PSAvoidUsingUsernameAndPasswordParams')
$blocking=@($findings | Where-Object { $_.Severity -in @('Error','ParseError') -or $_.RuleName -in $securityRules })
Write-Host "Analyzer findings: $($findings.Count) | Blocking: $($blocking.Count)"
if ($blocking.Count) { throw 'Static analysis gate failed.' }
if ($findings.Count) { Write-Warning 'Review remaining analyzer findings before public release.' }
Write-Host 'OFFLINE_VALIDATION_OK' -ForegroundColor Green
