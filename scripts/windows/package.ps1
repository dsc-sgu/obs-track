[CmdletBinding()]
param([ValidateRange(1,2147483647)][int]$Revision = 1,
      [ValidateSet('both','x64','arm64')][string]$Architecture = 'both')
. (Join-Path $PSScriptRoot 'windows-tools.ps1')
if ($Architecture -eq 'both') {
    Invoke-TrackBothArchitectures $PSCommandPath $PSBoundParameters
    return
}
. (Join-Path $PSScriptRoot 'windows-bundle.ps1') $Architecture
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$stage = Join-Path $root $TrackStage
$payload = Join-Path $stage $TrackZipName
if (!(Test-Path -LiteralPath $payload -PathType Leaf)) { throw "Run scripts/windows/Build.cmd first. Missing $payload" }
$project = Get-Content -LiteralPath (Join-Path $root 'CMakeLists.txt') -Raw
if ($project -notmatch 'project\(\s*obs-track-filter\s+([\d.]+)\s') {
    throw 'Cannot determine plugin version from CMakeLists.txt.'
}
$suffix = if ($TrackArchitecture -eq 'arm64') { 'win-arm64' } else { 'win64' }
$name = "obs-track-filter-${Revision}_$suffix"
$dist = Join-Path $root 'dist'
$work = New-TrackTempDirectory $dist
try {
    $release = Join-Path $work $name
    $releaseScripts = Join-Path $release 'scripts'
    $null = [IO.Directory]::CreateDirectory($releaseScripts)
    foreach ($file in 'Install.cmd','Uninstall.cmd','install.ps1',
            'uninstall.ps1','windows-bundle.ps1') {
        [IO.File]::Copy((Join-Path $PSScriptRoot $file),(Join-Path $releaseScripts $file))
    }
    $inner = Join-Path $release $TrackZipName
    [IO.File]::Copy($payload,$inner)
    $bundle = Expand-TrackZip $inner (Join-Path $work 'verify')
    $built = Join-Path $stage $TrackName
    foreach ($rel in $TrackFiles) {
        $stagedHash = (Get-FileHash -LiteralPath (Join-Path $built $rel) -Algorithm SHA256).Hash
        if ((Get-FileHash -LiteralPath (Join-Path $bundle $rel) -Algorithm SHA256).Hash -ne $stagedHash) {
            throw "Staged files differ from ZIP. Rebuild before packaging: $rel"
        }
    }
    $zip = Join-Path $work "$name.zip"
    [IO.Compression.ZipFile]::CreateFromDirectory($release, $zip,
        [IO.Compression.CompressionLevel]::Fastest, $true)
    $destination = Join-Path $dist "$name.zip"
    Publish-TrackFile $zip $destination
    Write-Host "Release: $destination" -ForegroundColor Green
} finally {
    Remove-Item -LiteralPath $work -Recurse -Force
}
