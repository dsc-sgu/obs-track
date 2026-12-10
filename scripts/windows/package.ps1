[CmdletBinding()]
param([ValidateRange(1,2147483647)][int]$Revision = 1)
. (Join-Path $PSScriptRoot 'windows-bundle.ps1')
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$stage = Join-Path $root 'stage'
$payload = Join-Path $stage $TrackZipName
if (!(Test-Path -LiteralPath $payload -PathType Leaf)) { throw "Run scripts/windows/Build.cmd first. Missing $payload" }
$project = Get-Content -LiteralPath (Join-Path $root 'CMakeLists.txt') -Raw
if ($project -notmatch 'project\(\s*obs-track-filter\s+VERSION\s+([\d.]+)\s') {
    throw 'Cannot determine plugin version from CMakeLists.txt.'
}
$name = "obs-track-filter_$($Matches[1])-${Revision}_win64"
$dist = Join-Path $root 'dist'
$work = New-TrackTempDirectory $dist
try {
    $release = Join-Path $work $name
    $null = [IO.Directory]::CreateDirectory((Join-Path $release 'scripts/windows'))
    foreach ($rel in 'scripts/windows/Install.cmd','scripts/windows/Uninstall.cmd','scripts/windows/install.ps1',
            'scripts/windows/uninstall.ps1','scripts/windows/windows-bundle.ps1') {
        [IO.File]::Copy((Join-Path $root $rel),(Join-Path $release $rel))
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
