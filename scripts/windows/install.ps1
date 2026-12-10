[CmdletBinding(DefaultParameterSetName='Zip')]
param(
    [Parameter(ParameterSetName='Zip')][string]$Archive,
    [Parameter(ParameterSetName='Folder',Mandatory=$true)][string]$BundleRoot,
    [switch]$NoElevation
)
. (Join-Path $PSScriptRoot 'windows-bundle.ps1')

$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$work = $null
try {
    if ($BundleRoot) {
        # Keep compatibility with the earlier -BundleRoot entry point.
        $work = New-TrackTempDirectory ([IO.Path]::GetTempPath())
        $Archive = Join-Path $work $TrackZipName
        New-TrackZip (Resolve-Path -LiteralPath $BundleRoot).Path $Archive
    } elseif (!$Archive) {
        if (Test-Path -LiteralPath (Join-Path $root 'CMakeLists.txt')) {
            $root = Join-Path $root 'stage'
        }
        $Archive = Join-Path $root $TrackZipName
    }
    if (!(Test-Path -LiteralPath $Archive -PathType Leaf)) {
        throw "Missing $Archive. Run scripts/windows/Build.cmd or extract the entire release ZIP."
    }
    $file = (Resolve-Path -LiteralPath $Archive).Path
    Invoke-TrackDeployment -Script $PSCommandPath -Archive $file -NoElevation:$NoElevation
} finally {
    if ($work) { Remove-Item -LiteralPath $work -Force -Recurse }
}
