# ZomboidCTL // local application release manager, package format 1 / Windows PowerShell 5.1
# Dot-source this file. No actions run at import time.
# Use the runner packaged with this updater, not code from a staged candidate.
. (Join-Path $PSScriptRoot 'ZomboidCTL-Native.ps1')
function Get-ZctlRoot {
    Join-Path $env:LOCALAPPDATA 'ZomboidCTL'
}
function Assert-ZctlFileName([string]$Name) {
    # Flat, ASCII, Windows-safe regular files only. Never pass paths supplied by ZIP entries to extraction APIs.
    if ($Name -cnotmatch '^[A-Za-z0-9][A-Za-z0-9_.-]{0,118}\.(ps1|cmd|txt|json)$' -or
        ($Name.Split('.')[0] -match '^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])$')) {
        throw "Unsafe or unsupported package filename: $Name"
    }
}
function Assert-ZctlReleaseId([string]$Id) {
    if ($Id -cnotmatch '^(0|[1-9][0-9]{0,4})\.(0|[1-9][0-9]{0,4})\.(0|[1-9][0-9]{0,4})-[a-f0-9]{12}$') {
        throw 'Invalid release identifier.'
    }
}
function Read-ZctlPackage([string]$Directory) {
    $manifest=Join-Path $Directory 'manifest.json'
    if (!(Test-Path -LiteralPath $manifest -PathType Leaf)) { throw 'Missing manifest.json. Download a complete ZomboidCTL release ZIP, not a legacy patch ZIP.' }
    $m=Get-Content -LiteralPath $manifest -Raw | ConvertFrom-Json -ErrorAction Stop
    if ($m.SchemaVersion -ne 1 -or $m.Product -cne 'ZomboidCTL' -or
        [string]$m.Version -cnotmatch '^(0|[1-9][0-9]{0,4})\.(0|[1-9][0-9]{0,4})\.(0|[1-9][0-9]{0,4})$') {
        throw 'Unsupported release manifest.'
    }
    $expectedEntry='ZomboidCTL-v'+$m.Version+'.ps1'
    if ($m.EntryPoint -cne $expectedEntry) { throw 'Invalid release entry point.' }
    $expected=New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    [void]$expected.Add('manifest.json')
    $files=@($m.Files)
    if ($files.Count -lt 4 -or $files.Count -gt 63) { throw 'Invalid package file count.' }
    foreach ($f in $files) {
        $name=[string]$f.Name
        Assert-ZctlFileName $name
        if (!$expected.Add($name)) { throw "Duplicate manifest filename: $name" }
        if ([string]$f.SHA256 -notmatch '^[a-fA-F0-9]{64}$') { throw "Invalid file hash: $name" }
        $path=Join-Path $Directory $name
        if (!(Test-Path -LiteralPath $path -PathType Leaf)) { throw "Missing file: $name" }
        $item=Get-Item -LiteralPath $path -Force
        if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0 -or $item.Length -gt 8MB) { throw "Unsafe file: $name" }
        if ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ine [string]$f.SHA256) { throw "SHA256 mismatch: $name" }
        if ($name.EndsWith('.ps1',[StringComparison]::OrdinalIgnoreCase)) {
            $tokens=$null; $errors=$null
            $null=[System.Management.Automation.Language.Parser]::ParseFile($path,[ref]$tokens,[ref]$errors)
            if (@($errors).Count -gt 0) { throw "PowerShell syntax error in $name : $($errors[0].Message)" }
        }
    }
    foreach ($required in @($expectedEntry,'ZomboidCTL-Updater.ps1','ZomboidCTL-Launch.ps1','Install-ZomboidCTL.ps1','Install-ZomboidCTL.cmd')) {
        if (!$expected.Contains($required)) { throw "Required file missing from manifest: $required" }
    }
    foreach ($item in @(Get-ChildItem -LiteralPath $Directory -Force)) {
        if ($item.PSIsContainer -or !$expected.Contains($item.Name)) { throw "Unexpected package entry: $($item.Name)" }
        if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw 'Package links are not allowed.' }
    }
    return $m
}
function Expand-ZctlPackage([string]$ZipPath,[string]$Destination) {
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip=Get-Item -LiteralPath $ZipPath -ErrorAction Stop
    if ($zip.PSIsContainer -or $zip.Extension -ine '.zip' -or $zip.Length -gt 25MB) { throw 'Choose a release ZIP under 25 MB.' }
    $archive=[IO.Compression.ZipFile]::OpenRead($zip.FullName)
    try {
        if ($archive.Entries.Count -lt 1 -or $archive.Entries.Count -gt 64) { throw 'Invalid ZIP entry count.' }
        $names=New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
        $total=[long]0
        # Validate every entry before creating files.
        foreach ($entry in $archive.Entries) {
            Assert-ZctlFileName $entry.FullName
            if (!$names.Add($entry.FullName)) { throw "Duplicate ZIP entry: $($entry.FullName)" }
            if ($entry.Length -lt 0 -or $entry.Length -gt 8MB) { throw 'ZIP entry exceeds 8 MB.' }
            $total+=$entry.Length
            if ($total -gt 25MB) { throw 'Expanded release exceeds 25 MB.' }
        }
        foreach ($entry in $archive.Entries) {
            $source=$entry.Open()
            try {
                $path=Join-Path $Destination $entry.FullName
                $output=[IO.File]::Open($path,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
                try {
                    $buffer=New-Object byte[] 65536
                    $count=[long]0
                    while (($read=$source.Read($buffer,0,$buffer.Length)) -gt 0) {
                        $count+=$read
                        if ($count -gt $entry.Length -or $count -gt 8MB) { throw 'ZIP entry length mismatch.' }
                        $output.Write($buffer,0,$read)
                    }
                    if ($count -ne $entry.Length) { throw 'ZIP entry length mismatch.' }
                } finally { $output.Dispose() }
            } finally { $source.Dispose() }
        }
    } finally { $archive.Dispose() }
}
function Copy-ZctlPackage([string]$SourceDirectory,[string]$Destination) {
    $items=@(Get-ChildItem -LiteralPath $SourceDirectory -Force)
    if ($items.Count -gt 64) { throw 'Too many package files.' }
    $total=[long]0
    foreach ($item in $items) {
        Assert-ZctlFileName $item.Name
        if ($item.PSIsContainer -or (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) -or $item.Length -gt 8MB) { throw 'Package must contain only regular, bounded files.' }
        $total+=$item.Length
        if ($total -gt 25MB) { throw 'Package exceeds 25 MB.' }
        Copy-Item -LiteralPath $item.FullName -Destination (Join-Path $Destination $item.Name) -ErrorAction Stop
    }
}
function Get-ZctlState([string]$Root) {
    $path=Join-Path $Root 'active-release.json'
    if (!(Test-Path -LiteralPath $path)) { return $null }
    $state=Get-Content -LiteralPath $path -Raw | ConvertFrom-Json -ErrorAction Stop
    if ($state.SchemaVersion -ne 1) { throw 'Unknown application update state.' }
    Assert-ZctlReleaseId ([string]$state.Active)
    if ($state.Previous) { Assert-ZctlReleaseId ([string]$state.Previous) }
    return $state
}
function Set-ZctlState([string]$Root,[string]$Active,[string]$Previous) {
    Assert-ZctlReleaseId $Active
    if ($Previous) { Assert-ZctlReleaseId $Previous }
    $path=Join-Path $Root 'active-release.json'
    $temp=Join-Path $Root ('state-'+[guid]::NewGuid().ToString('N')+'.tmp')
    $backup=$temp+'.bak'
    $committed=$false
    try {
        $json=[pscustomobject]@{SchemaVersion=1;Active=$Active;Previous=$Previous} | ConvertTo-Json -Compress
        [IO.File]::WriteAllText($temp,$json,[Text.UTF8Encoding]::new($false))
        if ([IO.File]::Exists($path)) { [IO.File]::Replace($temp,$path,$backup) }
        else { [IO.File]::Move($temp,$path) }
        $committed=$true
    } finally {
        if ([IO.File]::Exists($temp)) { Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue }
        if ($committed -and [IO.File]::Exists($backup)) { Remove-Item -LiteralPath $backup -Force -ErrorAction SilentlyContinue }
    }
}
function Test-ZctlCandidate([string]$Directory,[object]$Manifest,[ValidateRange(1,120)][int]$TimeoutSeconds=120) {
    # The user confirmed this package is trusted BEFORE this function executes its code.
    $entry=Join-Path $Directory $Manifest.EntryPoint
    try {
        $result=Invoke-ZctlNative -Exe (Join-Path $PSHOME 'powershell.exe') -Arguments @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',$entry,'-ReleaseCheck') -TimeoutSeconds $TimeoutSeconds -Label 'Release validation'
    } catch [TimeoutException] {
        throw [TimeoutException]::new('Release validation timed out; activation cancelled.', $_.Exception)
    }
    if ($result.Out) { Write-Host $result.Out.TrimEnd() }
    if ($result.Err) { Write-Host $result.Err.TrimEnd() -ForegroundColor Yellow }
    if ($result.Code -ne 0 -or $result.Out -notmatch '(?m)^ZCTL_RELEASE_CHECK_OK\s*$') { throw 'Candidate release did not pass validation.' }
}
function Initialize-ZctlCommand([string]$Root,[string]$Directory) {
    # First install only. Future updates replace the state file, never the running CMD wrapper.
    $bin=Join-Path $Root 'bin'
    New-Item -ItemType Directory -Path $bin -Force | Out-Null
    $dispatcher=Join-Path $bin 'ZomboidCTL-Launch.ps1'
    $cmd=Join-Path $bin 'zomboidctl.cmd'
    $legacy=Join-Path $bin ('zomboidctl-legacy-'+[guid]::NewGuid().ToString('N').Substring(0,8)+'.cmd')
    $temp=Join-Path $bin ('shim-'+[guid]::NewGuid().ToString('N')+'.tmp')
    # Stable wrapper uses its own directory, not a hard-coded path to a version.
    Copy-Item -LiteralPath (Join-Path $Directory 'ZomboidCTL-Launch.ps1') -Destination $dispatcher -Force
    try {
        $wrapper=@('@echo off','"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0ZomboidCTL-Launch.ps1" %*','exit /b %ERRORLEVEL%','') -join "`r`n"
        [IO.File]::WriteAllText($temp,$wrapper,[Text.Encoding]::ASCII)
        if ([IO.File]::Exists($cmd)) {
            [IO.File]::Replace($temp,$cmd,$legacy)
            Write-Host "Prior command preserved: $legacy"
        } else { [IO.File]::Move($temp,$cmd) }
    } finally { if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) } }
}
function Assert-ZctlNewVersion([string]$NewVersion,[string]$ActiveVersion) {
    if ([version]$NewVersion -le [version]$ActiveVersion) { throw "Release $NewVersion is not newer than active $ActiveVersion. Use application rollback instead." }
}
function Install-ZctlRelease([string]$Source,[switch]$Extracted) {
    $root=Get-ZctlRoot
    $releases=Join-Path $root 'releases'
    New-Item -ItemType Directory -Path $releases -Force | Out-Null
    $lockPath=Join-Path $root 'app-update.lock'
    $lock=$null; $stage=$null
    try {
        try { $lock=[IO.File]::Open($lockPath,[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None) }
        catch { throw 'Another ZomboidCTL update is in progress.' }
        $state=Get-ZctlState $root
        $stage=Join-Path $releases ('staging-'+[guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $stage | Out-Null
        if ($Extracted) { Copy-ZctlPackage $Source $stage }
        else { Expand-ZctlPackage $Source $stage }
        $m=Read-ZctlPackage $stage
        if ($state) {
            $oldVersion=($state.Active -split '-')[0]
            Assert-ZctlNewVersion $m.Version $oldVersion
            if (!(Test-Path -LiteralPath (Join-Path $root 'bin\ZomboidCTL-Launch.ps1') -PathType Leaf)) { throw 'Managed launcher is missing. Repair it before updating.' }
        }
        Write-Host "Package: ZomboidCTL $($m.Version)" -ForegroundColor Cyan
        Write-Host "Verified $(@($m.Files).Count) files: size, SHA256, PowerShell syntax."
        Write-Host 'Only install ZIPs you trust. Manifest hashes detect corruption, not publisher authenticity.' -ForegroundColor Yellow
        Write-Host 'No Steam, Docker, SSH, server configuration or settings changes.'
        if ((Read-Host 'Type INSTALL to run offline tests and activate') -cne 'INSTALL') {
            Write-Host 'Update cancelled; active release unchanged.'
            return
        }
        Test-ZctlCandidate $stage $m
        # Ensure tests did not change package contents.
        $null=Read-ZctlPackage $stage
        $id=$m.Version+'-'+[guid]::NewGuid().ToString('N').Substring(0,12)
        $destination=Join-Path $releases $id
        [IO.Directory]::Move($stage,$destination)
        $stage=$null
        if (!$state) {
            # Pointer first: the old launcher stays usable if wrapper setup is interrupted.
            Set-ZctlState $root $id ''
            try { Initialize-ZctlCommand $root $destination }
            catch {
                # Only remove the pointer this first installation just created.
                [IO.File]::Delete((Join-Path $root 'active-release.json'))
                throw
            }
        } else { Set-ZctlState $root $id $state.Active }
        Write-Host "Installed and activated ZomboidCTL $($m.Version)." -ForegroundColor Green
        return (Join-Path $destination $m.EntryPoint)
    } finally {
        if ($stage -and (Test-Path -LiteralPath $stage)) { Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue }
        if ($lock) { $lock.Dispose() }
    }
}
function Restore-ZctlRelease {
    $root=Get-ZctlRoot
    $lock=$null
    try {
        $lock=[IO.File]::Open((Join-Path $root 'app-update.lock'),[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
        $state=Get-ZctlState $root
        if (!$state -or !$state.Previous) { throw 'No previous managed release yet. Your original project folder and legacy command remain available.' }
        $directory=Join-Path (Join-Path $root 'releases') $state.Previous
        $m=Read-ZctlPackage $directory
        if ($m.Version -cne ($state.Previous -split '-')[0]) { throw 'Previous release version mismatch.' }
        Write-Host "Restore ZomboidCTL $($m.Version)? Server and mods will not change."
        if ((Read-Host 'Type RESTORE to confirm') -cne 'RESTORE') { return }
        Test-ZctlCandidate $directory $m
        $null=Read-ZctlPackage $directory
        Set-ZctlState $root $state.Previous $state.Active
        Write-Host "Restored ZomboidCTL $($m.Version)." -ForegroundColor Green
        return (Join-Path $directory $m.EntryPoint)
    } finally { if ($lock) { $lock.Dispose() } }
}
function Select-ZctlZip {
    $downloads=Join-Path $HOME 'Downloads'
    $zips=@()
    if (Test-Path -LiteralPath $downloads -PathType Container) {
        $zips=@(Get-ChildItem -LiteralPath $downloads -File -Filter 'ZomboidCTL*.zip' | Sort-Object LastWriteTime -Descending | Select-Object -First 8)
    }
    for ($i=0;$i -lt $zips.Count;$i++) { Write-Host ('[{0}] {1}' -f ($i+1),$zips[$i].Name) }
    Write-Host '[P] Enter another ZIP path'
    Write-Host '[0] Cancel'
    $choice=Read-Host 'Select ZIP'
    if ($choice -eq '0') { return }
    if ($choice -ieq 'P') {
        $path=(Read-Host 'Full ZIP path (drag and drop is OK)').Trim().Trim('"')
        if ($path) { return $path }
        return
    }
    $n=0
    if (![int]::TryParse($choice,[ref]$n) -or $n -lt 1 -or $n -gt $zips.Count) { throw 'Invalid ZIP selection.' }
    return $zips[$n-1].FullName
}
function Test-ZctlUpdater {
    $temp=Join-Path ([IO.Path]::GetTempPath()) ('zctl-updater-test-'+[guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $temp | Out-Null
    try {
        foreach ($name in @('../escape.ps1','C:/evil.ps1','a/b.ps1','CON.ps1','alias.ps1:evil','file.ps1.')) {
            try { Assert-ZctlFileName $name; throw 'Expected unsafe filename rejection' }
            catch { if ($_.Exception.Message -notlike 'Unsafe or unsupported*') { throw } }
        }
        Assert-ZctlFileName 'ZomboidCTL-v0.5.1.ps1'
        Write-Host '[PASS] Update filename safety / traversal rejection' -ForegroundColor Green
        $a='0.5.1-123456abcdef'; $b='0.5.2-abcdef123456'
        Set-ZctlState $temp $a ''
        if ((Get-ZctlState $temp).Active -cne $a) { throw 'Initial pointer test failed.' }
        Set-ZctlState $temp $b $a
        $state=Get-ZctlState $temp
        if ($state.Active -cne $b -or $state.Previous -cne $a) { throw 'Pointer replacement test failed.' }
        Write-Host '[PASS] Atomic activation / previous release tracking' -ForegroundColor Green
        Set-ZctlState $temp $state.Previous $state.Active
        if ((Get-ZctlState $temp).Active -cne $a) { throw 'Rollback pointer test failed.' }
        Write-Host '[PASS] Application rollback pointer swap' -ForegroundColor Green
        $fixture=Join-Path $temp 'missing'
        New-Item -ItemType Directory -Path $fixture | Out-Null
        try { $null=Read-ZctlPackage $fixture; throw 'Expected missing manifest rejection' }
        catch { if ($_.Exception.Message -notlike 'Missing manifest.json*') { throw } }
        Write-Host '[PASS] Legacy or incomplete package rejected' -ForegroundColor Green
        # Exercise the actual archive reader using small synthetic ZIPs.
        Add-Type -AssemblyName System.IO.Compression
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $z=Join-Path $temp 'unsafe.zip'
        $arc=[IO.Compression.ZipFile]::Open($z,[IO.Compression.ZipArchiveMode]::Create)
        try { $null=$arc.CreateEntry('../escape.ps1') } finally { $arc.Dispose() }
        try { Expand-ZctlPackage $z $fixture; throw 'Expected traversal ZIP rejection' }
        catch { if ($_.Exception.Message -notlike 'Unsafe or unsupported*') { throw } }
        if (Test-Path -LiteralPath (Join-Path $temp 'escape.ps1')) { throw 'ZIP wrote outside staging.' }
        Write-Host '[PASS] Unsafe ZIP blocked before extraction' -ForegroundColor Green
        $z=Join-Path $temp 'duplicate.zip'
        $arc=[IO.Compression.ZipFile]::Open($z,[IO.Compression.ZipArchiveMode]::Create)
        try { $null=$arc.CreateEntry('file.ps1'); $null=$arc.CreateEntry('FILE.ps1') } finally { $arc.Dispose() }
        try { Expand-ZctlPackage $z $fixture; throw 'Expected duplicate ZIP rejection' }
        catch { if ($_.Exception.Message -notlike 'Duplicate ZIP entry*') { throw } }
        Write-Host '[PASS] Case-insensitive duplicate ZIP entries rejected' -ForegroundColor Green
        $names=@('ZomboidCTL-v0.5.2.ps1','ZomboidCTL-Updater.ps1','ZomboidCTL-Launch.ps1','Install-ZomboidCTL.ps1','Install-ZomboidCTL.cmd')
        $files=@(foreach ($name in $names) {
            $path=Join-Path $fixture $name
            if ($name.EndsWith('.cmd')) { Set-Content -LiteralPath $path -Value '@echo off' -Encoding ASCII }
            else { Set-Content -LiteralPath $path -Value 'Write-Output "fixture"' -Encoding ASCII }
            [pscustomobject]@{ Name=$name; SHA256=(Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash }
        })
        $manifest=[pscustomobject]@{ SchemaVersion=1; Product='ZomboidCTL'; Version='0.5.2'; EntryPoint=$names[0]; Files=$files }
        $manifest | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $fixture 'manifest.json') -Encoding UTF8
        $valid=Join-Path $temp 'valid.zip'
        [IO.Compression.ZipFile]::CreateFromDirectory($fixture,$valid)
        $expanded=Join-Path $temp 'expanded'
        New-Item -ItemType Directory -Path $expanded | Out-Null
        Expand-ZctlPackage $valid $expanded
        if ((Read-ZctlPackage $expanded).Version -cne '0.5.2') { throw 'Valid package test failed.' }
        Write-Host '[PASS] Valid ZIP extraction and manifest verification' -ForegroundColor Green
        Add-Content -LiteralPath (Join-Path $expanded $names[0]) -Value '# deliberate corruption'
        try { $null=Read-ZctlPackage $expanded; throw 'Expected hash rejection' }
        catch { if ($_.Exception.Message -notlike 'SHA256 mismatch*') { throw } }
        Write-Host '[PASS] Altered package file rejected' -ForegroundColor Green
        Assert-ZctlNewVersion '0.5.2' '0.5.1'
        foreach ($version in @('0.5.1','0.5.0')) {
            try { Assert-ZctlNewVersion $version '0.5.1'; throw 'Expected version rejection' }
            catch { if ($_.Exception.Message -notlike 'Release * is not newer*') { throw } }
        }
        Write-Host '[PASS] Same version and downgrade rejected' -ForegroundColor Green
        $lockPath=Join-Path $temp 'test.lock'
        $first=[IO.File]::Open($lockPath,[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
        try {
            $blocked=$false
            try {
                $second=[IO.File]::Open($lockPath,[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
                $second.Dispose()
            } catch { $blocked=$true }
            if (!$blocked) { throw 'Exclusive update lock failed.' }
        } finally { $first.Dispose() }
        Write-Host '[PASS] Concurrent update lock' -ForegroundColor Green
        # Exercise the actual candidate runner with a disposable script, not a real install.
        $candidateDir=Join-Path $temp 'candidate with spaces'
        New-Item -ItemType Directory -Path $candidateDir | Out-Null
        $candidate=Join-Path $candidateDir 'fixture.ps1'
        $fixtureManifest=[pscustomobject]@{EntryPoint='fixture.ps1'}
        Set-Content -LiteralPath $candidate -Value 'param([switch]$ReleaseCheck); if (!$ReleaseCheck) { exit 8 }; Write-Output ''ZCTL_RELEASE_CHECK_OK''; exit 0' -Encoding ASCII
        Test-ZctlCandidate -Directory $candidateDir -Manifest $fixtureManifest -TimeoutSeconds 15 6>$null
        Write-Host '[PASS] Candidate runner accepts a successful check from a path with spaces' -ForegroundColor Green
        foreach ($body in @("Write-Output 'ZCTL_RELEASE_CHECK_OK'; exit 7","Write-Output 'incomplete'; exit 0")) {
            Set-Content -LiteralPath $candidate -Value ('param([switch]$ReleaseCheck); '+$body) -Encoding ASCII
            $rejected=$false
            try { Test-ZctlCandidate -Directory $candidateDir -Manifest $fixtureManifest -TimeoutSeconds 15 6>$null }
            catch { if ($_.Exception.Message -ne 'Candidate release did not pass validation.') { throw }; $rejected=$true }
            if (!$rejected) { throw 'Candidate runner accepted incomplete validation.' }
        }
        Write-Host '[PASS] Candidate runner requires both exit zero and the success marker' -ForegroundColor Green
        Set-Content -LiteralPath $candidate -Value 'param([switch]$ReleaseCheck); Start-Sleep -Seconds 8; Write-Output ''ZCTL_RELEASE_CHECK_OK''' -Encoding ASCII
        $timedOut=$false
        try { Test-ZctlCandidate -Directory $candidateDir -Manifest $fixtureManifest -TimeoutSeconds 1 6>$null }
        catch [TimeoutException] { $timedOut=$true }
        if (!$timedOut) { throw 'Candidate runner accepted a timed-out check.' }
        Write-Host '[PASS] Candidate validation timeout cancels activation' -ForegroundColor Green
    } finally { Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue }
}
