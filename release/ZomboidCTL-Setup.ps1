# Setup wizard and remote versioned module provisioning. Dot-sourced by launcher.
function Read-ZctlText([string]$Label,[string]$Default,[switch]$AllowClear) {
    $suffix=if ($Default) { " [$Default]" } else { '' }
    if ($AllowClear) { $suffix+=' (enter - to clear)' }
    $answer=(Read-Host ($Label+$suffix)).Trim()
    if ($AllowClear -and $answer -eq '-') { return '' }
    if (!$answer) { return $Default }
    return $answer.Trim('"')
}
function Read-ZctlPort([string]$Label,[int]$Default) {
    $answer=Read-ZctlText $Label ([string]$Default)
    $number=0
    if (![int]::TryParse($answer,[ref]$number) -or $number -lt 1 -or $number -gt 65535) { throw "Invalid $Label." }
    return $number
}
function Show-ZctlProfile($Config) {
    Write-Host "Role: $($Config.Role)"
    if ($Config.Role -eq 'Client') { Write-Host "SSH target: $($Config.SshTarget) | port $($Config.SshPort)" }
    Write-Host "Server working directory: $($Config.ServerRoot) (relative to server user home)"
    Write-Host "Container: $($Config.ContainerName)"
    Write-Host "Server INI: $($Config.ContainerConfigRoot)/Server/$($Config.ServerIniName)"
    Write-Host "Server Workshop: $($Config.ServerWorkshopRoot)"
    Write-Host "Local Workshop: $($Config.WorkshopRoot)"
    Write-Host "Reports: $($Config.ReportDirectory)"
    Write-Host "Game version: $($Config.GameVersion) | ports $($Config.GamePort), $($Config.QueryPort)"
    Write-Host "Docker override: $(if ($Config.DockerExe) {$Config.DockerExe} else {'automatic'})"
    Write-Host "pzmod override: $(if ($Config.PzmodExe) {$Config.PzmodExe} else {'automatic'})"
}
function Invoke-ZctlWizard($Existing) {
    $c=if ($Existing) { Read-ZctlProfile (ConvertTo-ZctlConfigData $Existing) } else { New-ZctlProfile }
    if (!$Existing) { $c.WorkshopRoot=Find-ZctlWorkshopRoot; if ($initialRole) { $c.Role=$initialRole } }
    Write-Host "`n=== ZomboidCTL // Setup Wizard ===" -ForegroundColor Cyan
    Write-Host 'Enter accepts the displayed value. No passwords or Steam API keys are requested.'
    Write-Host 'A server working directory must belong to only one server/configuration.'
    $roleAnswer=Read-ZctlText 'Role (1=Client over SSH, 2=Server local, 0=Cancel)' $(if ($c.Role -eq 'Server') {'2'} else {'1'})
    switch ($roleAnswer) { '1' { $c.Role='Client' }; '2' { $c.Role='Server' }; '0' { return }; default { throw 'Invalid role.' } }
    if ($c.Role -eq 'Client') {
        $c.SshTarget=Read-ZctlText 'SSH username@host' $c.SshTarget
        $c.SshPort=Read-ZctlPort 'SSH port' $c.SshPort
    } else { $c.SshTarget='' }
    $c.WorkshopRoot=Read-ZctlText 'Local Steam Workshop folder (108600)' $c.WorkshopRoot
    $c.ContainerName=Read-ZctlText 'Docker container name' $c.ContainerName
    $c.ServerIniName=Read-ZctlText 'Server INI filename' $c.ServerIniName
    $c.ServerRoot=Read-ZctlText 'Server working directory (relative to SSH user home)' $c.ServerRoot
    $c.ContainerConfigRoot=Read-ZctlText 'Container configuration root' $c.ContainerConfigRoot
    $c.ServerWorkshopRoot=Read-ZctlText 'Container Workshop folder' $c.ServerWorkshopRoot
    $c.DockerExe=Read-ZctlText 'Server Docker executable override (blank=auto)' $c.DockerExe -AllowClear
    $c.PzmodExe=Read-ZctlText 'Server pzmod executable override (blank=auto)' $c.PzmodExe -AllowClear
    $c.GameVersion=Read-ZctlText 'Project Zomboid Build 42 version' $c.GameVersion
    $c.GamePort=Read-ZctlPort 'Game port' $c.GamePort
    $c.QueryPort=Read-ZctlPort 'Second game port' $c.QueryPort
    $c.ReportDirectory=Read-ZctlText 'Local report directory' $c.ReportDirectory
    if ($initialRole -and $initialRole -ne $c.Role) { throw 'Exit and relaunch without the role override to change roles.' }
    Assert-ZctlProfile $c
    Write-Host "`nReview configuration:" -ForegroundColor Cyan
    Show-ZctlProfile $c
    if ($c.Role -eq 'Client' -and !(Test-Path -LiteralPath $c.WorkshopRoot -PathType Container)) { Write-Warning 'Local Workshop folder not found. You can save now and configure it later.' }
    if ((Read-Host 'Type SAVE to store profile (anything else cancels)') -cne 'SAVE') { Write-Host 'Profile unchanged.'; return }
    Save-ZctlProfile $c
    Write-Host 'Configuration saved.' -ForegroundColor Green
    return $c
}
function ConvertTo-ZctlLiteral([string]$Value) {
    return ("'"+$Value.Replace("'","''")+"'")
}
function Get-ZctlRemoteFiles {
    @('ZomboidCTL-Config.ps1','ZomboidCTL-Native.ps1','ZomboidCTL-Deployment.ps1','ZomboidCTL-Diagnostics.ps1','ZomboidCTL-Reports.ps1',$importer,$scanner,$rollbackModule,$platformModule,$doctorModule)
}
function New-ZctlHashCheck([string[]]$Files,[string]$DirectoryVariable) {
    # DirectoryVariable is a fixed internal PowerShell variable name, not user input.
    if ($DirectoryVariable -cnotin @('$bundle','$stage')) { throw 'Invalid bundle check variable.' }
    $lines=@()
    foreach ($file in $Files) {
        $hash=(Get-FileHash -LiteralPath (Join-Path $PSScriptRoot $file) -Algorithm SHA256).Hash
        $literal=ConvertTo-ZctlLiteral $file
        $lines+=('$f=Join-Path '+$DirectoryVariable+' '+$literal+'; if (!(Test-Path -LiteralPath $f -PathType Leaf) -or (Get-FileHash -LiteralPath $f -Algorithm SHA256).Hash -cne '+(ConvertTo-ZctlLiteral $hash)+') { throw "Missing or mismatched remote module. Run Setup > Install server modules." }')
    }
    $lines -join '; '
}
function New-ZctlRemoteModuleCommand([string]$File,[string[]]$Arguments) {
    if ($File -cnotin @($importer,$scanner,$rollbackModule,$platformModule,$doctorModule)) { throw 'Unknown remote module.' }
    $rootLiteral=ConvertTo-ZctlLiteral $remoteDir
    $bundleLiteral=ConvertTo-ZctlLiteral $remoteBundle
    $data=ConvertTo-ZctlLiteral (ConvertTo-ZctlConfigData $activeConfig)
    $quoted=@($Arguments | ForEach-Object { ConvertTo-ZctlLiteral $_ }) -join ' '
    $dependencies=@('ZomboidCTL-Config.ps1','ZomboidCTL-Native.ps1',$File)
    if ($File -in @($importer,$rollbackModule)) { $dependencies+='ZomboidCTL-Deployment.ps1' }
    if ($File -in @($importer,$rollbackModule,$doctorModule)) { $dependencies+='ZomboidCTL-Reports.ps1' }
    $checks=New-ZctlHashCheck $dependencies '$bundle'
    return ('$ErrorActionPreference=''Stop''; try { $root=Join-Path $HOME '+$rootLiteral+'; $bundle=Join-Path $root '+$bundleLiteral+'; '+$checks+'; Set-Location -LiteralPath $root } catch { [Console]::Out.WriteLine(''Remote module precheck failed. No module executed. Verify the server directory and run Setup > Install server modules.''); exit 1 }; & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $bundle '+(ConvertTo-ZctlLiteral $File)+') -ConfigData '+$data+' '+$quoted+'; $code=$LASTEXITCODE; [Console]::Out.WriteLine((''Remote module process exit code: ''+$code)); exit $code')
}
function Invoke-ZctlRemoteModule([string]$File,[string[]]$Arguments,[switch]$Interactive) {
    $command=New-ZctlRemoteModuleCommand $File $Arguments
    Invoke-Remote $command -Interactive:$Interactive
}
function Invoke-ZctlReportedModule {
    param([string]$File,[string]$Operation,[string]$Mode,[string[]]$Arguments,[switch]$Interactive,$ClientChecks)
    $id=New-ZctlReportId
    $name=Get-ZctlReportName $Operation $id
    $receipt=New-ZctlUnknownReport $Operation $Mode $id $activeConfig
    $receipt.ClientChecks=$ClientChecks
    $flags=@($Arguments)+@('-ReportId',$id)
    if ($Role -eq 'Server') {
        try { Invoke-Module $File $flags }
        finally {
            # The module normally writes directly to the configured local directory.
            if (![IO.File]::Exists([IO.Path]::Combine($reportDir,$name))) {
                Write-ZctlOperationReport $receipt $reportDir
            }
        }
        return
    }
    $temp=$null
    try {
        Invoke-ZctlRemoteModule $File $flags -Interactive:$Interactive
        $receipt.SSHExitCode=$script:RemoteExitCode
        Write-Host "SSH process exit code: $script:RemoteExitCode (not the operation result)"
        if ($script:RemoteExitCode -ne 0) { Write-Warning 'SSH process returned a nonzero exit. Review the server report and console.' }
        # Fetch one exact, run-specific file, including after a reported module failure.
        # A failed transport is not retried automatically.
        if ($script:RemoteExitCode -eq 255) { Write-Warning 'SSH connection failed; server report not confirmed.'; return }
        try {
            $temp=Join-Path ([IO.Path]::GetTempPath()) ('zctl-receive-'+[guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Path $temp | Out-Null
            & scp.exe -P $activeConfig.SshPort -o ConnectTimeout=10 -o ServerAliveInterval=15 -o ServerAliveCountMax=2 "${server}:${remoteDir}/Reports/$name" $temp
            if ($LASTEXITCODE -ne 0) { throw 'Report transfer failed.' }
            $received=Read-ZctlOperationReport (Join-Path $temp $name) $receipt
            $received.SSHExitCode=$receipt.SSHExitCode
            $received.ClientChecks=$ClientChecks
            $receipt=$received
        } catch {
            Write-Warning 'Server report unavailable or invalid. Do not retry a live operation blindly.'
        }
    } finally {
        $outcome=Get-ZctlRemoteOutcomeText $receipt
        if ($receipt.Source -ne 'MODULE' -or $receipt.Status -in @('FAILED','INCOMPLETE')) { Write-Warning $outcome }
        else { Write-Host $outcome -ForegroundColor Cyan }
        Write-ZctlOperationReport $receipt $reportDir
        if ($temp -and (Test-Path -LiteralPath $temp)) {
            Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}
function Install-ZctlServerModules {
    if ($Role -ne 'Client') { Write-Host 'Server-local mode already uses modules in this installed release.'; return }
    Write-Host "Target: $server | remote directory: $remoteDir/$remoteBundle" -ForegroundColor Cyan
    Write-Host 'Only versioned ZomboidCTL scripts will be uploaded. No Docker restart, mod changes, or configuration edits.'
    if ((Read-Host 'Type DEPLOY to install server modules') -cne 'DEPLOY') { return }
    $rootLit=ConvertTo-ZctlLiteral $remoteDir
    $bundleLit=ConvertTo-ZctlLiteral $remoteBundle
    $stageName='zctl-stage-'+[guid]::NewGuid().ToString('N')
    $stageLit=ConvertTo-ZctlLiteral $stageName
    $files=@(Get-ZctlRemoteFiles)
    $bundleChecks=New-ZctlHashCheck $files '$bundle'
    $stageChecks=New-ZctlHashCheck $files '$stage'
    $prefix='$ErrorActionPreference=''Stop''; $root=Join-Path $HOME '+$rootLit+'; $bundle=Join-Path $root '+$bundleLit+'; $stage=Join-Path $root '+$stageLit+'; '
    # An existing verified immutable bundle is already installed. Never overwrite it.
    $init=$prefix+'if (Test-Path -LiteralPath $bundle) { '+$bundleChecks+'; Write-Output ''ZCTL_BUNDLE_EXISTS''; exit 0 }; New-Item -ItemType Directory -Path $stage -Force | Out-Null; Write-Output ''ZCTL_STAGE_READY'''
    $result=@(Invoke-Remote $init)
    if ($script:RemoteExitCode -ne 0) { throw 'Could not prepare server module directory. Existing modules left untouched.' }
    if ($result -contains 'ZCTL_BUNDLE_EXISTS') { Write-Host 'Server module bundle already installed and verified.' -ForegroundColor Green; return }
    if ($result -notcontains 'ZCTL_STAGE_READY') { throw 'Unexpected server staging response.' }
    $sources=@($files | ForEach-Object { Join-Path $PSScriptRoot $_ })
    & scp.exe -P $activeConfig.SshPort -o ConnectTimeout=10 @sources "${server}:${remoteDir}/$stageName/"
    if ($LASTEXITCODE -ne 0) { throw "Module transfer failed. Incomplete staging directory retained: $stageName. Existing modules unchanged." }
    $finish=$prefix+$stageChecks+'; if (Test-Path -LiteralPath $bundle) { throw ''Bundle appeared during upload; existing bundle retained.'' }; [IO.Directory]::Move($stage,$bundle); Write-Output ''ZCTL_BUNDLE_INSTALLED'''
    $result=@(Invoke-Remote $finish)
    if ($script:RemoteExitCode -ne 0 -or $result -notcontains 'ZCTL_BUNDLE_INSTALLED') { throw "Server module installation did not complete; staging directory may remain: $stageName." }
    Write-Host 'Server module bundle installed and SHA-256 verified.' -ForegroundColor Green
}
function Invoke-ZctlDoctor {
    Write-Host "`n=== ZomboidCTL // Environment Check ===" -ForegroundColor Cyan
    if ($Role -eq 'Server') {
        Invoke-ZctlReportedModule $doctorModule 'environment' 'Check' @()
        return
    }
    $checks=[pscustomobject]@{SshClient=$false; ScpClient=$false; LocalWorkshop=$null; SshConnection=$null}
    try {
        $checks.SshClient=[bool](Get-Command ssh.exe -CommandType Application -ErrorAction SilentlyContinue)
        $checks.ScpClient=[bool](Get-Command scp.exe -CommandType Application -ErrorAction SilentlyContinue)
        if (!$checks.SshClient) { throw 'ssh.exe is missing. Install Windows OpenSSH Client.' }
        Write-Host '[PASS] ssh.exe found' -ForegroundColor Green
        if (!$checks.ScpClient) { throw 'scp.exe is missing. Install Windows OpenSSH Client.' }
        Write-Host '[PASS] scp.exe found' -ForegroundColor Green
        $checks.LocalWorkshop=Test-Path -LiteralPath $WorkshopRoot -PathType Container
        if ($checks.LocalWorkshop) { Write-Host '[PASS] Local Workshop directory found' -ForegroundColor Green }
        else { Write-Warning 'Local Workshop directory missing. Local Workshop scanning/comparison is unavailable; server checks can continue.' }
        $checks.SshConnection=$false
        $result=@(Invoke-Remote 'if ($PSVersionTable.PSVersion -lt [version]''5.1'') { exit 1 }; Write-Output ''ZCTL_SSH_OK''')
        if ($script:RemoteExitCode -ne 0 -or $result -notcontains 'ZCTL_SSH_OK') { throw 'SSH/remote PowerShell check failed.' }
        $checks.SshConnection=$true
        Write-Host '[PASS] SSH and remote PowerShell connection' -ForegroundColor Green
    } catch {
        $receipt=New-ZctlUnknownReport 'environment' 'Check' (New-ZctlReportId) $activeConfig
        $receipt.Status='INCOMPLETE'; $receipt.Phase='CLIENT_PRECHECK'
        $receipt.ConfigurationWrite='NOT_ATTEMPTED'; $receipt.ContainerAction='NOT_ATTEMPTED'
        $receipt.ClientChecks=$checks
        $receipt.ErrorType=$_.Exception.GetType().Name
        Write-ZctlOperationReport $receipt $reportDir
        throw
    }
    Invoke-ZctlReportedModule $doctorModule 'environment' 'Check' @() -ClientChecks $checks
}
function Test-ZctlSetup {
    if ((ConvertTo-ZctlLiteral "a'b") -cne "'a''b'") { throw 'Remote literal quoting failed.' }
    Write-Host '[PASS] Remote literal escaping' -ForegroundColor Green
    foreach ($padding in @('', ("#" + ('x' * 3000) + "`n"))) {
        foreach ($case in @(
            @{ Script='Write-Output ''ok'''; Expected=0 },
            @{ Script='throw ''deliberate test failure'''; Expected=1 },
            @{ Script='exit 7'; Expected=7 }
        )) {
            $encoded=ConvertTo-ZctlEncodedCommand ($padding+$case.Script)
            $result=Invoke-ZctlNative $ps @('-NoProfile','-EncodedCommand',$encoded) 15 'Remote command exit fixture'
            if ($result.Code -ne $case.Expected) { throw 'Remote command exit propagation fixture failed.' }
            if ($case.Expected -eq 1 -and ($result.Err.Trim() -cne 'Remote command failed. Check server configuration and module access.' -or $result.Out.Trim())) {
                throw 'Remote wrapper leaked exception details or produced unexpected output.'
            }
            if ($case.Expected -eq 0 -and $result.Out.Trim() -cne 'ok') { throw 'Remote wrapper altered successful output.' }
        }
    }
    Write-Host '[PASS] Remote wrapper propagates failure and explicit exit codes' -ForegroundColor Green
    Write-Host '[PASS] Plain and compressed remote failure output is concise and does not expose the script' -ForegroundColor Green
    $c=New-ZctlProfile; $c.SshTarget='test@server.example'
    $before=Get-ZctlTargetKey $c
    $c.WorkshopRoot='C:\Steam Library\steamapps\workshop\content\108600'
    if ((Get-ZctlTargetKey $c) -cne $before) { throw 'Workstation-only path changed server identity.' }
    $c.ContainerName='another-container'
    if ((Get-ZctlTargetKey $c) -ceq $before) { throw 'Server identity did not change.' }
    Write-Host '[PASS] Server report identity is bound to configured target' -ForegroundColor Green
    $activeConfig=$c
    $remoteDir=$c.ServerRoot
    $command=New-ZctlRemoteModuleCommand $scanner @('-Mode','Server','-Build','42','-ReportDirectory','.\scan-test')
    $tokens=$null; $errors=$null
    $null=[System.Management.Automation.Language.Parser]::ParseInput($command,[ref]$tokens,[ref]$errors)
    if (@($errors).Count -ne 0 -or $command -notmatch 'Get-FileHash' -or $command -notmatch '-ConfigData') { throw 'Remote module command safety test failed.' }
    Write-Host '[PASS] Verified remote module command parses with serialized configuration' -ForegroundColor Green
    $command=(New-ZctlRemoteContext)+'Invoke-ZctlReadinessProbe 0 (Get-ZctlDockerExe $c) $c.ContainerName $c.GamePort $c.QueryPort'
    $tokens=$null; $errors=$null
    $null=[System.Management.Automation.Language.Parser]::ParseInput($command,[ref]$tokens,[ref]$errors)
    if (@($errors).Count -or $command -notmatch 'Get-FileHash' -or $command -notmatch 'ZomboidCTL-Diagnostics.ps1' -or
        (Get-ZctlRemoteFiles) -notcontains 'ZomboidCTL-Diagnostics.ps1') { throw 'Remote diagnostics dependency verification failed.' }
    Write-Host '[PASS] Shared diagnostics module is included and verified remotely' -ForegroundColor Green
    # Both write modules must verify their new shared safety dependency.
    foreach ($module in @($importer,$rollbackModule)) {
        $command=New-ZctlRemoteModuleCommand $module @('-PreviewOnly','-ReportId',(New-ZctlReportId))
        $null=ConvertTo-ZctlEncodedCommand $command
        $tokens=$null; $errors=$null
        $null=[System.Management.Automation.Language.Parser]::ParseInput($command,[ref]$tokens,[ref]$errors)
        if (@($errors).Count -or $command -notmatch 'ZomboidCTL-Deployment.ps1' -or $command -notmatch 'ZomboidCTL-Native.ps1' -or $command -notmatch 'ZomboidCTL-Reports.ps1') {
            throw 'Remote writer dependency verification failed.'
        }
    }
    Write-Host '[PASS] Remote writer commands verify shared dependencies' -ForegroundColor Green
    $command=New-ZctlRemoteModuleCommand $doctorModule @('-ReportId',(New-ZctlReportId))
    $null=ConvertTo-ZctlEncodedCommand $command
    if ($command -notmatch 'ZomboidCTL-Reports.ps1' -or (Get-ZctlRemoteFiles) -notcontains 'ZomboidCTL-Reports.ps1') {
        throw 'Remote environment reporting dependency verification failed.'
    }
    Write-Host '[PASS] Remote operation reporting dependency is included and verified' -ForegroundColor Green
    $remoteDir='ZctlRemotePrecheckTest-'+[guid]::NewGuid().ToString('N')
    $fixtureRoot=Join-Path $HOME $remoteDir
    $fixtureBundle=Join-Path $fixtureRoot $remoteBundle
    if (Test-Path -LiteralPath $fixtureRoot) { throw 'Remote precheck fixture path already exists.' }
    try {
        $command=New-ZctlRemoteModuleCommand $scanner @('-SelfTest')
        $encoded=ConvertTo-ZctlEncodedCommand $command
        $expected='Remote module precheck failed. No module executed. Verify the server directory and run Setup > Install server modules.'
        $result=Invoke-ZctlNative $ps @('-NoProfile','-NonInteractive','-EncodedCommand',$encoded) 15 'Missing module precheck fixture'
        if ($result.Code -ne 1 -or $result.Out.Trim() -cne $expected -or $result.Err.Trim()) {
            throw 'Missing remote module precheck failed.'
        }
        $null=New-Item -ItemType Directory -Path $fixtureBundle -Force
        foreach ($name in @('ZomboidCTL-Config.ps1','ZomboidCTL-Native.ps1')) {
            Copy-Item -LiteralPath (Join-Path $PSScriptRoot $name) -Destination $fixtureBundle
        }
        [IO.File]::WriteAllText((Join-Path $fixtureBundle $scanner),'Write-Output "UNVERIFIED_MODULE_RAN"')
        $result=Invoke-ZctlNative $ps @('-NoProfile','-NonInteractive','-EncodedCommand',$encoded) 15 'Mismatched module precheck fixture'
        if ($result.Code -ne 1 -or $result.Out.Trim() -cne $expected -or $result.Err.Trim()) {
            throw 'Mismatched remote module did not fail closed.'
        }
        Write-Host '[PASS] Missing and mismatched remote modules fail without executing or exposing the wrapper' -ForegroundColor Green
    } finally {
        if (Test-Path -LiteralPath $fixtureRoot) { Remove-Item -LiteralPath $fixtureRoot -Recurse -Force }
        $remoteDir=$c.ServerRoot
    }
    $temp=Join-Path ([IO.Path]::GetTempPath()) ('zctl-binding-test-'+[guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $temp | Out-Null
    try {
        Assert-ZctlServerBinding $c $temp
        Assert-ZctlServerBinding $c $temp
        $c.ContainerName='different-container'
        $rejected=$false; try { Assert-ZctlServerBinding $c $temp } catch { $rejected=$true }
        if (!$rejected) { throw 'Cross-target backup root was accepted.' }
        Write-Host '[PASS] Backup/staging root cannot be reused for another server target' -ForegroundColor Green
    } finally { Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue }
}
function Test-ZctlReportModuleFailures {
    $temp=Join-Path ([IO.Path]::GetTempPath()) ('zctl-report-failure-'+[guid]::NewGuid().ToString('N'))
    try {
        $c=New-ZctlProfile
        $c.Role='Server'
        $c.ServerRoot='ZctlReportTest/'+[guid]::NewGuid().ToString('N')
        $c.ReportDirectory=$temp
        $c.DockerExe=Join-Path $temp 'missing-docker.exe'
        $c.PzmodExe=Join-Path $temp 'missing-pzmod.exe'
        $data=ConvertTo-ZctlConfigData $c
        foreach ($test in @(
            @{File=$importer;Operation='import';Mode='Preview';Flags=@('-PreviewOnly');Status='FAILED'},
            @{File=$rollbackModule;Operation='rollback';Mode='Preview';Flags=@('-PreviewOnly');Status='FAILED'},
            @{File=$doctorModule;Operation='environment';Mode='Check';Flags=@();Status='INCOMPLETE'}
        )) {
            $id=New-ZctlReportId
            $expected=New-ZctlOperationReport $test.Operation $test.Mode $id $c
            $cmd=@('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',(Join-Path $PSScriptRoot $test.File),
                '-ConfigData',$data,'-ReportId',$id)+$test.Flags
            $result=Invoke-ZctlNative $ps $cmd 25 'Missing dependency report fixture'
            $report=Read-ZctlOperationReport (Join-Path $temp (Get-ZctlReportName $test.Operation $id)) $expected
            if ($result.Code -eq 0 -or $report.Status -ne $test.Status -or $report.ConfigurationWrite -ne 'NOT_ATTEMPTED') {
                throw "Failure report fixture failed: $($test.Operation)."
            }
        }
        Write-Host '[PASS] Actual modules retain reports for missing dependency failures' -ForegroundColor Green
    } finally {
        if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Recurse -Force }
    }
}
function New-ZctlRemoteContext {
    $rootLiteral=ConvertTo-ZctlLiteral $remoteDir
    $bundleLiteral=ConvertTo-ZctlLiteral $remoteBundle
    $data=ConvertTo-ZctlLiteral (ConvertTo-ZctlConfigData $activeConfig)
    $checks=New-ZctlHashCheck @('ZomboidCTL-Config.ps1','ZomboidCTL-Native.ps1','ZomboidCTL-Diagnostics.ps1') '$bundle'
    return ('$ErrorActionPreference=''Stop''; $root=Join-Path $HOME '+$rootLiteral+'; $bundle=Join-Path $root '+$bundleLiteral+'; '+$checks+'; . (Join-Path $bundle ''ZomboidCTL-Config.ps1''); . (Join-Path $bundle ''ZomboidCTL-Native.ps1''); . (Join-Path $bundle ''ZomboidCTL-Diagnostics.ps1''); $c=Read-ZctlProfile '+$data+'; ')
}
