# Shared write boundary for the importer and rollback.
# Both callers must hold the locks for the entire deployment.
function Enter-ZctlDeploymentLock([string]$Root,[string]$MutexName='Global\ZomboidCTL.ServerDeployment.v1') {
    $mutex=$null; $file=$null; $held=$false
    try {
        # Intentionally serialize all writes on one Windows host. A per-root
        # lock alone does not coordinate two accounts or different work roots.
        $mutex=[Threading.Mutex]::new($false,$MutexName)
        try { $held=$mutex.WaitOne(0) }
        catch [Threading.AbandonedMutexException] {
            $held=$true
            throw 'A previous deployment ended unexpectedly. Inspect server and backups before retrying.'
        }
        if (!$held) { throw 'Another ZomboidCTL deployment is active on this Windows host.' }
        $file=[IO.File]::Open((Join-Path $Root 'deployment.lock'),[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
        [pscustomobject]@{ Mutex=$mutex; File=$file }
    } catch {
        $reason=$_.Exception.Message
        try { if ($file) { $file.Dispose() } }
        finally {
            if ($mutex) {
                try { if ($held) { $mutex.ReleaseMutex() } }
                finally { $mutex.Dispose() }
            }
        }
        throw "Deployment lock unavailable. No server changes made. $reason"
    }
}
function Exit-ZctlDeploymentLock($Lock) {
    try { $Lock.File.Dispose() }
    finally {
        try { $Lock.Mutex.ReleaseMutex() }
        finally { $Lock.Mutex.Dispose() }
    }
}
function Copy-ZctlVerifiedIni {
    param([string]$Source,[string]$Destination,[string]$VerifyPath,[scriptblock]$Copy)
    if (Test-Path -LiteralPath $VerifyPath) { throw 'Verification destination already exists.' }
    $expected=(Get-FileHash -LiteralPath $Source -Algorithm SHA256).Hash
    & $Copy $Source $Destination | Out-Host
    & $Copy $Destination $VerifyPath | Out-Host
    if ((Get-FileHash -LiteralPath $VerifyPath -Algorithm SHA256).Hash -cne $expected) {
        throw 'INI_READBACK_MISMATCH: copied configuration does not match expected bytes.'
    }
}
function Restore-ZctlFailedDeployment {
    param(
        [bool]$Touched,[bool]$Stopped,[string]$Original,[string]$Destination,
        [string]$VerifyPath,[scriptblock]$Copy,[scriptblock]$Start
    )
    if ($Touched) {
        Copy-ZctlVerifiedIni $Original $Destination $VerifyPath $Copy
    }
    # A failed restore throws before this point. Never start unverified bytes.
    if ($Stopped) { & $Start | Out-Host }
}
function Test-ZctlDeployment {
    $temp=Join-Path ([IO.Path]::GetTempPath()) ('zctl-deploy-test-'+[guid]::NewGuid().ToString('N'))
    $a=Join-Path $temp 'a'; $b=Join-Path $temp 'b'
    New-Item -ItemType Directory -Path $temp | Out-Null
    try {
        New-Item -ItemType Directory -Path $a,$b | Out-Null
        $name='Global\ZomboidCTL.Test.'+[guid]::NewGuid().ToString('N')
        $lock=Enter-ZctlDeploymentLock $a $name
        try {
            # Use a separate PowerShell process: mutexes are reentrant on
            # the owner's thread, so an in-process test alone is insufficient.
            $helper=(Join-Path $PSScriptRoot 'ZomboidCTL-Deployment.ps1').Replace("'","''")
            $root=$b.Replace("'","''")
            $code=". '$helper'; try { `$l=Enter-ZctlDeploymentLock '$root' '$name'; Exit-ZctlDeploymentLock `$l; exit 9 } catch { if (`$_.Exception.Message -like 'Deployment lock unavailable*Another ZomboidCTL deployment*') { exit 0 }; exit 8 }"
            $encoded=[Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($code))
            $r=Invoke-ZctlNative (Join-Path $PSHOME 'powershell.exe') @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-EncodedCommand',$encoded) 15 'Deployment lock fixture'
            if ($r.Code -ne 0) { throw "Host lock did not block the second process (exit $($r.Code))." }
        } finally { Exit-ZctlDeploymentLock $lock }
        $lock=Enter-ZctlDeploymentLock $b $name
        Exit-ZctlDeploymentLock $lock
        Write-Host '[PASS] Host deployment lock blocks another process using a different work root' -ForegroundColor Green
        # If root lock acquisition fails, the host mutex must be released.
        $legacy=[IO.File]::Open((Join-Path $a 'deployment.lock'),[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
        try {
            $blocked=$false
            try { $unexpected=Enter-ZctlDeploymentLock $a $name; Exit-ZctlDeploymentLock $unexpected }
            catch { $blocked=$true }
            if (!$blocked) { throw 'Existing per-root lock was bypassed.' }
        } finally { $legacy.Dispose() }
        $r=Invoke-ZctlNative (Join-Path $PSHOME 'powershell.exe') @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-EncodedCommand',$encoded) 15 'Deployment lock release fixture'
        if ($r.Code -ne 9) { throw 'Host mutex was not released after root lock failure.' }
        Write-Host '[PASS] Legacy root lock retained and failed acquisition cleans up' -ForegroundColor Green
        $original=Join-Path $temp 'original.ini'
        $live=Join-Path $temp 'live.ini'
        $verify=Join-Path $temp 'verify.ini'
        $started=Join-Path $temp 'started.txt'
        [IO.File]::WriteAllText($original,"Mods=\A")
        [IO.File]::WriteAllText($live,"Mods=\B")
        $copy={param($from,$to) Copy-Item -LiteralPath $from -Destination $to -Force -ErrorAction Stop}
        $start={ [IO.File]::WriteAllText($started,'start') }
        Restore-ZctlFailedDeployment $true $true $original $live $verify $copy $start
        if ((Get-FileHash $original).Hash -cne (Get-FileHash $live).Hash -or !(Test-Path $started)) { throw 'Verified recovery fixture failed.' }
        Remove-Item -LiteralPath $started,$verify -Force
        $corrupt={param($from,$to) Copy-Item -LiteralPath $from -Destination $to -Force; if ($to -eq $verify) { Add-Content -LiteralPath $to -Value 'corrupted' }}
        $rejected=$false
        try { Restore-ZctlFailedDeployment $true $true $original $live $verify $corrupt $start }
        catch { if ($_.Exception.Message -notlike 'INI_READBACK_MISMATCH:*') { throw }; $rejected=$true }
        if (!$rejected -or (Test-Path $started)) { throw 'Unverified recovery allowed restart.' }
        Write-Host '[PASS] Recovery re-reads original bytes and blocks restart on hash mismatch' -ForegroundColor Green
        Remove-Item -LiteralPath $verify -Force
        $failed={param($from,$to) throw 'Synthetic copy failure'}
        $rejected=$false
        try { Restore-ZctlFailedDeployment $true $true $original $live $verify $failed $start }
        catch { if ($_.Exception.Message -ne 'Synthetic copy failure') { throw }; $rejected=$true }
        if (!$rejected -or (Test-Path $started)) { throw 'Failed copy allowed restart.' }
        Write-Host '[PASS] Recovery copy failure prevents restart' -ForegroundColor Green
        Restore-ZctlFailedDeployment $true $false $original $live $verify $copy $start
        if (Test-Path $started) { throw 'Originally stopped server was restarted.' }
        Write-Host '[PASS] Recovery leaves originally stopped server stopped' -ForegroundColor Green
    } finally { Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue }
}
