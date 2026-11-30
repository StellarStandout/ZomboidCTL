# Build only after syntactic validation, self-tests and static analysis succeed.
[CmdletBinding()]
param()
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
$source=Join-Path $root 'release'
$dist=Join-Path $root 'dist'
$stage=Join-Path ([IO.Path]::GetTempPath()) ('zctl-build-'+[guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $stage | Out-Null
try {
    . (Join-Path $source 'ZomboidCTL-Updater.ps1')
    $old=Get-Content -LiteralPath (Join-Path $source 'manifest.json') -Raw | ConvertFrom-Json
    $version=[string]$old.Version
    if ($version -cnotmatch '^\d+\.\d+\.\d+$') { throw 'Invalid release version.' }
    $entry='ZomboidCTL-v'+$version+'.ps1'
    $files=@(foreach ($file in @(Get-ChildItem -LiteralPath $source -Force -File | Where-Object Name -ne 'manifest.json' | Sort-Object Name)) {
        Assert-ZctlFileName $file.Name
        if ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Build inputs must be regular files.' }
        Copy-Item -LiteralPath $file.FullName -Destination $stage
        [pscustomobject]@{Name=$file.Name; SHA256=(Get-FileHash -LiteralPath (Join-Path $stage $file.Name) -Algorithm SHA256).Hash}
    })
    if (@(Get-ChildItem -LiteralPath $source -Directory -Force).Count) { throw 'Release source must be flat.' }
    [pscustomobject]@{SchemaVersion=1; Product='ZomboidCTL'; Version=$version; EntryPoint=$entry; Files=$files} |
        ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $stage 'manifest.json') -Encoding UTF8
    & (Join-Path $PSScriptRoot 'Test-Release.ps1') -SourceDirectory $stage
    New-Item -ItemType Directory -Path $dist -Force | Out-Null
    $zip=Join-Path $dist ("ZomboidCTL-v$version-portable-release.zip")
    if (Test-Path -LiteralPath $zip) { throw 'Release ZIP already exists; move it before rebuilding.' }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [IO.Compression.ZipFile]::CreateFromDirectory($stage,$zip)
    Write-Host "Built $zip" -ForegroundColor Green
    Get-FileHash -LiteralPath $zip -Algorithm SHA256
} finally { Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue }
