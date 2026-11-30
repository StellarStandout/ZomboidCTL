# One-time migration from a legacy project folder / command wrapper.
$ErrorActionPreference='Stop'
try {
    . (Join-Path $PSScriptRoot 'ZomboidCTL-Updater.ps1')
    $path=Install-ZctlRelease $PSScriptRoot -Extracted
    if (!$path) { exit 0 }
    $bin=Join-Path (Get-ZctlRoot) 'bin'
    # Only new installations lacking this entry are offered the user-PATH change.
    try {
        $userPath=[Environment]::GetEnvironmentVariable('Path','User')
        $entries=@($userPath -split ';' | ForEach-Object { [Environment]::ExpandEnvironmentVariables($_.Trim().TrimEnd('\')) })
        if ($entries -notcontains $bin -and ($env:Path -split ';') -notcontains $bin) {
            if ((Read-Host 'Add zomboidctl to your user PATH for new PowerShell windows? [y/N]') -match '^[Yy]$') {
                $newPath=if ([string]::IsNullOrWhiteSpace($userPath)) { $bin } else { $userPath.TrimEnd(';')+';'+$bin }
                [Environment]::SetEnvironmentVariable('Path',$newPath,'User')
                Write-Host 'PATH updated. Open a fresh PowerShell to use zomboidctl.'
            } else { Write-Host "You can launch the command directly from $bin." }
        }
    } catch { Write-Warning 'PATH was not changed; the installed launcher can still be opened directly.' }
    Write-Host 'Opening the new installation...' -ForegroundColor Cyan
    & (Join-Path $PSHOME 'powershell.exe') -NoProfile -ExecutionPolicy Bypass -File (Join-Path $bin 'ZomboidCTL-Launch.ps1')
    exit $LASTEXITCODE
} catch { Write-Host "Installation failed: $($_.Exception.Message)" -ForegroundColor Red; exit 1 }
