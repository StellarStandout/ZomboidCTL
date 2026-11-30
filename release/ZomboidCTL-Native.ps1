# Native process boundary. Windows PowerShell 5.1 / .NET Framework.
# No shell execution, no automatic retry of failed or timed-out commands.
function ConvertTo-ZctlNativeArgument([string]$Value) {
    if ($Value -ne '' -and $Value -notmatch '[\s"]') { return $Value }
    $Value=[regex]::Replace($Value,'(\\*)"','$1$1\"')
    $Value=[regex]::Replace($Value,'(\\+)$','$1$1')
    '"'+$Value+'"'
}
function Wait-ZctlNativeStreams([Threading.Tasks.Task[]]$Tasks,[int]$RemainingMilliseconds,[string]$Label) {
    if (![Threading.Tasks.Task]::WaitAll($Tasks,$RemainingMilliseconds)) {
        throw [TimeoutException]::new("$Label output did not close before timeout.")
    }
}
function Invoke-ZctlNative {
    param(
        [Parameter(Mandatory)][string]$Exe,
        [Parameter(Mandatory)][AllowEmptyCollection()][AllowEmptyString()][string[]]$Arguments,
        [ValidateRange(1,7200)][int]$TimeoutSeconds=45,
        [string]$Label='Native command'
    )
    $info=[Diagnostics.ProcessStartInfo]::new()
    $info.FileName=$Exe
    $info.Arguments=($Arguments | ForEach-Object { ConvertTo-ZctlNativeArgument $_ }) -join ' '
    $info.UseShellExecute=$false
    $info.RedirectStandardOutput=$true
    $info.RedirectStandardError=$true
    $process=[Diagnostics.Process]::new()
    $process.StartInfo=$info
    $clock=[Diagnostics.Stopwatch]::StartNew()
    $limit=$TimeoutSeconds*1000
    try {
        if (!$process.Start()) { throw "$Label failed to start." }
        $stdout=$process.StandardOutput.ReadToEndAsync()
        $stderr=$process.StandardError.ReadToEndAsync()
        if (!$process.WaitForExit($limit)) {
            try { $process.Kill() } catch { Write-Verbose "$Label process termination could not be confirmed." }
            throw [TimeoutException]::new("$Label timed out; external operation state may be uncertain.")
        }
        # A descendant can inherit a pipe even after the direct process exits.
        # Bound the stream drain as well as the process wait.
        $remaining=[Math]::Max(0,[int]($limit-$clock.ElapsedMilliseconds))
        Wait-ZctlNativeStreams -Tasks @($stdout,$stderr) -RemainingMilliseconds $remaining -Label $Label
        [pscustomobject]@{
            Code=$process.ExitCode
            Out=$stdout.GetAwaiter().GetResult()
            Err=$stderr.GetAwaiter().GetResult()
        }
    } finally { $process.Dispose() }
}
function Test-ZctlNative {
    if ((ConvertTo-ZctlNativeArgument '') -cne '""' -or
        (ConvertTo-ZctlNativeArgument 'plain') -cne 'plain' -or
        (ConvertTo-ZctlNativeArgument 'C:\space path\') -cne '"C:\space path\\"' -or
        (ConvertTo-ZctlNativeArgument 'a"b') -cne '"a\"b"') { throw 'Native argument quoting failed.' }
    Write-Host '[PASS] Windows native argument quoting' -ForegroundColor Green
    $exe=Join-Path $PSHOME 'powershell.exe'
    $code='[Console]::Out.WriteLine("stdout"); [Console]::Error.WriteLine("stderr"); exit 7'
    $encoded=[Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($code))
    $r=Invoke-ZctlNative $exe @('-NoProfile','-NonInteractive','-EncodedCommand',$encoded) 15 'Native test'
    if ($r.Code -ne 7 -or $r.Out.Trim() -cne 'stdout' -or $r.Err.Trim() -cne 'stderr') { throw 'Native output/exit capture failed.' }
    Write-Host '[PASS] Native exit status and both streams captured' -ForegroundColor Green
    $encoded=[Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes('Start-Sleep -Seconds 8'))
    $timedOut=$false
    try { $null=Invoke-ZctlNative $exe @('-NoProfile','-NonInteractive','-EncodedCommand',$encoded) 1 'Timeout fixture' }
    catch [TimeoutException] { $timedOut=$true }
    if (!$timedOut) { throw 'Native timeout fixture did not time out.' }
    Write-Host '[PASS] Native timeout fails closed' -ForegroundColor Green
    # Deterministic fixture for an output stream still open after process exit.
    $complete=[Threading.Tasks.TaskCompletionSource[string]]::new()
    $pending=[Threading.Tasks.TaskCompletionSource[string]]::new()
    $complete.SetResult('closed')
    $timedOut=$false
    try {
        Wait-ZctlNativeStreams -Tasks @($complete.Task,$pending.Task) -RemainingMilliseconds 0 -Label 'Stream fixture'
    } catch [TimeoutException] { $timedOut=$true }
    if (!$timedOut) { throw 'Unclosed output stream was accepted.' }
    $pending.SetResult('closed')
    Wait-ZctlNativeStreams -Tasks @($complete.Task,$pending.Task) -RemainingMilliseconds 0 -Label 'Stream fixture'
    Write-Host '[PASS] Native stream drain obeys remaining deadline' -ForegroundColor Green
}
