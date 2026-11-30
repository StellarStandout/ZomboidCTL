# ZomboidCTL configuration schema 1. No machine-specific defaults or secrets.
function New-ZctlProfile {
    $programPath=if (${env:ProgramFiles(x86)}) { ${env:ProgramFiles(x86)} } else { $env:ProgramFiles }
    [pscustomobject][ordered]@{
        SchemaVersion=1
        Role='Client'
        SshTarget=''
        SshPort=22
        ServerRoot='GameServers/ProjectZomboid'
        ContainerName='projectzomboid'
        ContainerConfigRoot='/project-zomboid-config'
        ServerIniName='servertest.ini'
        ServerWorkshopRoot='/project-zomboid/steamapps/workshop/content/108600'
        WorkshopRoot=(Join-Path $programPath 'Steam\steamapps\workshop\content\108600')
        ReportDirectory=(Join-Path $HOME 'Downloads\ZomboidLogs')
        GameVersion='42.22.2'
        GamePort=16261
        QueryPort=16262
        DockerExe=''
        PzmodExe=''
    }
}
function Assert-ZctlRelativeDirectory([string]$Value) {
    if ($Value.Length -gt 160 -or $Value -cnotmatch '^[A-Za-z0-9_-][A-Za-z0-9_.-]*(/[A-Za-z0-9_-][A-Za-z0-9_.-]*)*$') {
        throw 'Server working directory must be relative to the SSH user home, with safe directory names separated by /.'
    }
    foreach ($part in $Value.Split('/')) {
        if ($part.EndsWith('.') -or ($part.Split('.')[0] -match '^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])$')) { throw 'Invalid Windows directory segment.' }
    }
}
function Assert-ZctlLinuxPath([string]$Value) {
    if ($Value.Length -gt 180 -or $Value -cnotmatch '^/[A-Za-z0-9_-][A-Za-z0-9_.-]*(/[A-Za-z0-9_-][A-Za-z0-9_.-]*)*$') {
        throw 'Container paths must be absolute Linux paths without spaces, shell characters, or traversal segments.'
    }
}
function Assert-ZctlWindowsPath([string]$Value,[switch]$Optional) {
    if (!$Value -and $Optional) { return }
    if ($Value.Length -gt 240 -or $Value -notmatch '^[A-Za-z]:\\[^<>:"/|?*\x00-\x1f]+$' -or $Value.EndsWith('\') -or $Value -match '(?:^|\\)\.{1,2}(?:\\|$)') {
        throw 'Use an absolute Windows drive path without trailing slash or traversal (for example C:\SteamLibrary\steamapps\workshop\content\108600).'
    }
}
function Assert-ZctlProfile($Config) {
    if (!$Config -or $Config.SchemaVersion -ne 1) { throw 'Unsupported or missing configuration schema.' }
    $template=New-ZctlProfile
    foreach ($key in $template.PSObject.Properties.Name) {
        if (!$Config.PSObject.Properties[$key]) { throw "Profile field missing: $key" }
        if ($key -notin @('SchemaVersion','SshPort','GamePort','QueryPort') -and $Config.$key -isnot [string]) { throw "Invalid text field: $key" }
    }
    if ($Config.Role -cnotin @('Client','Server')) { throw 'Role must be Client or Server.' }
    if ($Config.Role -eq 'Client' -or $Config.SshTarget) {
        if ($Config.SshTarget.Length -gt 120 -or $Config.SshTarget -cnotmatch '^[A-Za-z0-9_][A-Za-z0-9_.-]*@[A-Za-z0-9][A-Za-z0-9.-]*$') {
            throw 'SSH target must be username@IPv4-or-hostname (no passwords or command options).'
        }
    }
    foreach ($key in @('SshPort','GamePort','QueryPort')) {
        if ($Config.$key -isnot [int] -or $Config.$key -lt 1 -or $Config.$key -gt 65535) { throw "Invalid port: $key" }
    }
    Assert-ZctlRelativeDirectory $Config.ServerRoot
    if ($Config.ContainerName -cnotmatch '^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}$') { throw 'Invalid Docker container name.' }
    Assert-ZctlLinuxPath $Config.ContainerConfigRoot
    Assert-ZctlLinuxPath $Config.ServerWorkshopRoot
    if ($Config.ServerIniName -cnotmatch '^[A-Za-z0-9][A-Za-z0-9_.-]{0,79}\.ini$' -or ($Config.ServerIniName.Split('.')[0] -match '^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])$')) { throw 'Invalid server INI filename.' }
    Assert-ZctlWindowsPath $Config.WorkshopRoot
    Assert-ZctlWindowsPath $Config.ReportDirectory
    Assert-ZctlWindowsPath $Config.DockerExe -Optional
    Assert-ZctlWindowsPath $Config.PzmodExe -Optional
    if ($Config.DockerExe -and $Config.DockerExe -notmatch '\.exe$') { throw 'Docker executable override must be an .exe path.' }
    if ($Config.PzmodExe -and $Config.PzmodExe -notmatch '\.exe$') { throw 'pzmod executable override must be an .exe path.' }
    if ($Config.GameVersion -notmatch '^42\.\d{1,4}(?:\.\d{1,4})?$') { throw 'This release supports Build 42 only.' }
}
function Get-ZctlProfilePath {
    Join-Path (Join-Path $env:LOCALAPPDATA 'ZomboidCTL') 'profile.json'
}
function Read-ZctlProfile([string]$ConfigData='') {
    if ($ConfigData) {
        if ($ConfigData.Length -gt 8192) { throw 'Oversized configuration payload.' }
        $json=[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($ConfigData))
    } else {
        $path=Get-ZctlProfilePath
        if (!(Test-Path -LiteralPath $path -PathType Leaf)) { throw 'No configuration found. Run ZomboidCTL Setup Wizard first.' }
        if ((Get-Item -LiteralPath $path).Length -gt 16384) { throw 'Oversized configuration file.' }
        $json=Get-Content -LiteralPath $path -Raw
    }
    $c=$json | ConvertFrom-Json -ErrorAction Stop
    Assert-ZctlProfile $c
    return $c
}
function ConvertTo-ZctlConfigData($Config) {
    Assert-ZctlProfile $Config
    # Copy only recognized settings; unknown fields, passwords and secrets are not transmitted.
    $known=[ordered]@{}
    foreach ($key in (New-ZctlProfile).PSObject.Properties.Name) { $known[$key]=$Config.$key }
    [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($known | ConvertTo-Json -Compress)))
}
function Save-ZctlProfile($Config) {
    Assert-ZctlProfile $Config
    $path=Get-ZctlProfilePath
    $dir=Split-Path $path
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $temp=Join-Path $dir ('profile-'+[guid]::NewGuid().ToString('N')+'.tmp')
    $backup=$temp+'.bak'
    try {
        $json=[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String((ConvertTo-ZctlConfigData $Config)))
        [IO.File]::WriteAllText($temp,$json,[Text.UTF8Encoding]::new($false))
        if ([IO.File]::Exists($path)) {
            [IO.File]::Replace($temp,$path,$backup)
            Remove-Item -LiteralPath $backup -Force -ErrorAction SilentlyContinue
        } else { [IO.File]::Move($temp,$path) }
    } finally { if ([IO.File]::Exists($temp)) { Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue } }
}
function Get-ZctlServerRoot($Config) {
    Join-Path $HOME ($Config.ServerRoot.Replace('/','\'))
}
function Get-ZctlDockerExe($Config) {
    if ($Config.DockerExe) {
        if (!(Test-Path -LiteralPath $Config.DockerExe -PathType Leaf)) { throw 'Configured Docker executable not found.' }
        return $Config.DockerExe
    }
    $found=Get-Command docker.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($found) { return $found.Source }
    foreach ($base in @($env:ProgramFiles,$env:LOCALAPPDATA)) {
        if ($base) {
            foreach ($relative in @('Docker\Docker\resources\bin\docker.exe','Programs\DockerDesktop\resources\bin\docker.exe')) {
                $path=Join-Path $base $relative
                if (Test-Path -LiteralPath $path -PathType Leaf) { return $path }
            }
        }
    }
    throw 'Docker CLI not found. Install Docker or configure the server Docker executable.'
}
function Get-ZctlPzmodExe($Config) {
    if ($Config.PzmodExe) {
        if (!(Test-Path -LiteralPath $Config.PzmodExe -PathType Leaf)) { throw 'Configured pzmod executable not found.' }
        return $Config.PzmodExe
    }
    $found=Get-Command pzmod.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($found) { return $found.Source }
    $fallback=Join-Path $env:LOCALAPPDATA 'pzmod\pzmod.exe'
    if (Test-Path -LiteralPath $fallback -PathType Leaf) { return $fallback }
    throw 'pzmod.exe not found. Install pzmod or configure its path on the server.'
}
function Find-ZctlWorkshopRoot {
    # Discover installed Steam libraries, then fall back to common local drive layouts.
    $steam=$null
    try { $steam=(Get-ItemProperty -LiteralPath 'HKCU:\Software\Valve\Steam' -ErrorAction Stop).SteamPath } catch {}
    $candidates=@()
    if ($steam) {
        try {
            $candidates+=[IO.Path]::Combine($steam,'steamapps\workshop\content\108600')
            $vdf=[IO.Path]::Combine($steam,'steamapps','libraryfolders.vdf')
            if (Test-Path -LiteralPath $vdf -PathType Leaf) {
                foreach ($line in [IO.File]::ReadLines($vdf)) {
                    if ($line -match '^\s*"path"\s+"([^"]+)"') {
                        $library=$Matches[1].Replace('\\','\')
                        if ($library -match '^[A-Za-z]:[\\/]') {
                            $candidates+=[IO.Path]::Combine($library,'steamapps\workshop\content\108600')
                        }
                    }
                }
            }
        } catch { Write-Warning 'Could not read Steam library metadata; enter the Workshop path manually if needed.' }
    }
    foreach ($drive in @(Get-PSDrive -PSProvider FileSystem)) {
        if ($drive.Root -match '^[A-Za-z]:\\$') { $candidates+=Join-Path $drive.Root 'SteamLibrary\steamapps\workshop\content\108600' }
    }
    $candidates+=(New-ZctlProfile).WorkshopRoot
    foreach ($path in $candidates) {
        if (Test-Path -LiteralPath $path -PathType Container -ErrorAction SilentlyContinue) { return ([IO.Path]::GetFullPath($path)) }
    }
    return (New-ZctlProfile).WorkshopRoot
}
function Test-ZctlConfig {
    $c=New-ZctlProfile
    $c.SshTarget='tester@server.example'
    Assert-ZctlProfile $c
    $roundtrip=Read-ZctlProfile (ConvertTo-ZctlConfigData $c)
    if ($roundtrip.SshTarget -cne $c.SshTarget -or $roundtrip.ServerIniName -cne $c.ServerIniName) { throw 'Profile roundtrip failed.' }
    Write-Host '[PASS] Configuration schema and serialization roundtrip' -ForegroundColor Green
    foreach ($bad in @('tester@host;whoami','-oProxyCommand=x','user:password@host','user@host /flag')) {
        $c.SshTarget=$bad
        $rejected=$false; try { Assert-ZctlProfile $c } catch { $rejected=$true }
        if (!$rejected) { throw 'Unsafe SSH target accepted.' }
    }
    $c.SshTarget='tester@server.example'
    Write-Host '[PASS] Unsafe SSH target and credential syntax rejected' -ForegroundColor Green
    foreach ($bad in @('../other','C:/other','one/../two','one/CON','one/a b')) {
        $rejected=$false; try { Assert-ZctlRelativeDirectory $bad } catch { $rejected=$true }
        if (!$rejected) { throw 'Unsafe relative directory accepted.' }
    }
    foreach ($bad in @('/','/tmp/../etc','/tmp;command','relative')) {
        $rejected=$false; try { Assert-ZctlLinuxPath $bad } catch { $rejected=$true }
        if (!$rejected) { throw 'Unsafe Linux path accepted.' }
    }
    Write-Host '[PASS] Unsafe remote paths and traversal rejected' -ForegroundColor Green
    $c.SshPort=0
    $rejected=$false; try { Assert-ZctlProfile $c } catch { $rejected=$true }
    if (!$rejected) { throw 'Invalid port accepted.' }
    $c.SshPort=22; $c.GameVersion='41.78.16'
    $rejected=$false; try { Assert-ZctlProfile $c } catch { $rejected=$true }
    if (!$rejected) { throw 'Unsupported build accepted.' }
    Write-Host '[PASS] Invalid ports and unsupported game builds rejected' -ForegroundColor Green
    $c.GameVersion='42.22.2'
    $c | Add-Member -NotePropertyName Password -NotePropertyValue 'fake-secret'
    $payload=[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String((ConvertTo-ZctlConfigData $c)))
    if ($payload -match 'fake-secret|Password') { throw 'Unknown property transmitted.' }
    Write-Host '[PASS] Configuration serialization excludes unrecognized fields' -ForegroundColor Green
}
function Get-ZctlTargetKey($Config) {
    $identity=@($Config.Role,$Config.SshTarget,$Config.SshPort,$Config.ServerRoot,$Config.ContainerName,$Config.ContainerConfigRoot,$Config.ServerIniName) -join '|'
    $sha=[Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($identity))).Replace('-','').ToLowerInvariant()) } finally { $sha.Dispose() }
}
function Get-ZctlLocalServerKey($Config) {
    # Same binding whether the modules were called over SSH or directly on the server.
    $identity=@($env:COMPUTERNAME,$Config.ContainerName,$Config.ContainerConfigRoot,$Config.ServerIniName) -join '|'
    $sha=[Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($identity))).Replace('-','').ToLowerInvariant()) } finally { $sha.Dispose() }
}
function Assert-ZctlServerBinding($Config,[string]$Root) {
    # Call only under the existing deployment lock; this prevents reuse of the
    # same backup/staging root for a different server configuration.
    $path=Join-Path $Root 'zctl-server-binding.txt'
    $key=Get-ZctlLocalServerKey $Config
    if (Test-Path -LiteralPath $path -PathType Leaf) {
        if ((Get-Content -LiteralPath $path -Raw).Trim() -cne $key) { throw 'Server working directory is bound to a different target. Choose a separate server working directory; do not reuse backups.' }
    } else {
        Write-Warning 'First use of this working directory. Ensure any existing backups belong to this exact server.'
        [IO.File]::WriteAllText($path,$key,[Text.Encoding]::ASCII)
    }
}
