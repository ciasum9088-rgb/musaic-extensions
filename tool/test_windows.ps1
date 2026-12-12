[CmdletBinding()]
param(
    [ValidateSet('bodian', 'netease', 'qq', 'kugou', 'qishui', 'spotify', 'ytm')]
    [string[]]$Ids = @('bodian', 'netease', 'qq', 'kugou', 'qishui', 'spotify', 'ytm'),
    [string]$Musaic = (Join-Path $PSScriptRoot '..\..\musaic'),
    [switch]$SystemProxy
)
$ErrorActionPreference = 'Stop'
$Musaic = (Resolve-Path -LiteralPath $Musaic).Path
$root = Split-Path -Parent $PSScriptRoot
$output = (New-Item -ItemType Directory -Force (Join-Path $root '.lab\windows')).FullName
$test = Join-Path $output 'installed_guest_test.dart'
# Use the host Flutter package configuration, without adding another Flutter
# dependency tree to the Dart SDK workspace.
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'windows\guest_test.dart.in') -Destination $test
$previous = @($env:MUSAIC_EXTENSIONS_ROOT, $env:MUSAIC_GUEST_IDS, $env:MUSAIC_TEST_SYSTEM_PROXY)
Push-Location -LiteralPath $Musaic
try {
    $env:MUSAIC_EXTENSIONS_ROOT = $root
    $env:MUSAIC_GUEST_IDS = $Ids -join ','
    $env:MUSAIC_TEST_SYSTEM_PROXY = if ($SystemProxy) { '1' } else { '0' }
    if ('bodian' -in $Ids) {
        $where = Join-Path ([Environment]::GetFolderPath('ProgramFilesX86')) 'Microsoft Visual Studio\Installer\vswhere.exe'
        $vs = & $where -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
        if (!$vs) { throw 'Install Visual Studio Desktop development with C++.' }
        $source = Join-Path $PSScriptRoot 'windows\pcm_check.cpp'
        # Keep compiler environment changes local to the child process.
        & (Get-Process -Id $PID).Path -NoProfile -NonInteractive -File (Join-Path $PSScriptRoot 'windows\compile_pcm.ps1') -Installation $vs -OutputDirectory $output -Source $source
        if ($LASTEXITCODE -ne 0) { throw 'Media Foundation checker build failed.' }
    }
    & mise exec -- flutter test --no-pub $test --reporter expanded
    if ($LASTEXITCODE -ne 0) { throw 'One or more guest checks failed. See the output above.' }
} finally {
    $env:MUSAIC_EXTENSIONS_ROOT, $env:MUSAIC_GUEST_IDS, $env:MUSAIC_TEST_SYSTEM_PROXY = $previous
    Pop-Location
}
