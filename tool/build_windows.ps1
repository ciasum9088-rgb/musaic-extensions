[CmdletBinding()]
param(
    [string]$Lab = (Join-Path $PSScriptRoot '..\..\musaic\musaic_extension'),
    [string]$OutputDirectory = (Join-Path $PSScriptRoot '..\dist'),
    [hashtable]$RelayOrigins = @{},
    [ValidatePattern('^(token|[0-9a-f]{32})$')]
    [string]$SpotifyClientId = 'token',
    [string]$Dart = 'dart',
    [switch]$Offline
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$Lab = (Resolve-Path -LiteralPath $Lab).Path
if (!(Test-Path -LiteralPath (Join-Path $Lab 'bin\extension.dart'))) {
    throw "Musaic Lab CLI not found at $Lab"
}
$relays = @('netease', 'kugou', 'qq', 'qishui')
foreach ($id in $RelayOrigins.Keys) {
    if ($id -notin $relays) { throw "Unknown relay ID $id" }
}
$dist = (New-Item -Path $OutputDirectory -ItemType Directory -Force).FullName
$pub = @('pub', 'get')
if ($Offline) { $pub += '--offline' }

function Invoke-MusaicDart([string]$Directory, [string[]]$Arguments) {
    Push-Location -LiteralPath $Directory
    try {
        & $Dart @Arguments
        if ($LASTEXITCODE -ne 0) {
            throw "Dart exited with $LASTEXITCODE in $Directory"
        }
    } finally {
        Pop-Location
    }
}

if (!(Test-Path -LiteralPath (Join-Path $Lab '.dart_tool\package_config.json'))) {
    Invoke-MusaicDart $Lab $pub
}
foreach ($id in (@('bodian', 'spotify', 'ytm') + $relays)) {
    $project = Join-Path $root "extensions\$id"
    $package = Join-Path $dist "$id.musaic"
    Write-Host "Building $id"
    if ($id -eq 'ytm' -or ($id -eq 'qishui' -and !$RelayOrigins.ContainsKey($id))) {
        $source = if ($id -eq 'ytm') { 'source' } else { 'direct_source' }
        Invoke-MusaicDart $Lab @('run', 'bin/extension.dart', 'build', (Join-Path $project $source), $package)
    } else {
        Invoke-MusaicDart $project $pub
        if ($id -eq 'bodian') {
            Invoke-MusaicDart $project @('run', 'bin/extension.dart', $Lab, $package)
        } else {
            if ($id -eq 'spotify') {
                $option = $SpotifyClientId
            } elseif ($RelayOrigins.ContainsKey($id)) {
                $option = $RelayOrigins[$id]
            } else {
                $option = 'direct'
            }
            Invoke-MusaicDart $project @('run', 'bin/build.dart', $Lab, $option, $package)
        }
    }
    Invoke-MusaicDart $Lab @('run', 'bin/extension.dart', 'inspect', $package)
}
Write-Host "Verified all seven packages in $dist"
