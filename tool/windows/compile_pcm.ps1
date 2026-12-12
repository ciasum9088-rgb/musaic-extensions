param(
    [Parameter(Mandatory)][string]$Installation,
    [Parameter(Mandatory)][string]$OutputDirectory,
    [Parameter(Mandatory)][string]$Source
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $Installation 'Common7\Tools\Microsoft.VisualStudio.DevShell.dll')
Enter-VsDevShell -VsInstallPath $Installation -SkipAutomaticLocation -DevCmdArguments '-arch=x64 -host_arch=x64'
Set-Location -LiteralPath $OutputDirectory
& cl.exe /nologo /EHsc /std:c++17 $Source mf.lib mfplat.lib mfreadwrite.lib mfuuid.lib shlwapi.lib ole32.lib
exit $LASTEXITCODE
