[CmdletBinding(DefaultParameterSetName='Zip')]
param(
    [Parameter(ParameterSetName='Zip')][string]$Archive,
    [Parameter(ParameterSetName='Folder',Mandatory=$true)][string]$BundleRoot,
    [switch]$NoElevation,
    [ValidateSet('x64','arm64')][string]$Architecture,
    [string]$ObsExecutable
)
. (Join-Path $PSScriptRoot 'windows-bundle.ps1')
$parent = Split-Path -Parent $PSScriptRoot
$nested = (Split-Path -Leaf $PSScriptRoot) -eq 'windows' -and
          (Split-Path -Leaf $parent) -eq 'scripts'
$root = if ($nested) { Split-Path -Parent $parent } else { $parent }
$developer = $nested -and (Test-Path -LiteralPath (Join-Path $root 'CMakeLists.txt') -PathType Leaf)
if ($BundleRoot) { $BundleRoot = (Resolve-Path -LiteralPath $BundleRoot).Path }
if (!$Architecture) {
    if ($BundleRoot) {
        $Architecture = Read-TrackMachine ([IO.File]::OpenRead((Join-Path $BundleRoot 'bin/64bit/obs-track-filter.dll'))) -Dll
    } elseif ($Archive) {
        $Architecture = Get-TrackPayloadArchitecture (Resolve-Path -LiteralPath $Archive).Path
    } else {
        $available = @(foreach ($candidate in 'x64','arm64') {
            $folder = if ($developer) { Join-Path $root (Get-TrackStage $candidate) } else { $root }
            $archName = if ($candidate -eq 'x64') { 'x86_64' } else { $candidate }
            if (Test-Path -LiteralPath (Join-Path $folder "$TrackName-$archName.zip") -PathType Leaf) { $candidate }
        })
        if ($available.Count -eq 0) { throw 'No plugin ZIP found. Run Build.cmd or extract a complete release ZIP.' }
        if ($available.Count -eq 1) {
            $Architecture = $available[0]
        } else {
            $machines = @(Get-TrackObsExecutables $ObsExecutable | ForEach-Object {
                Read-TrackMachine ([IO.File]::OpenRead($_.FullName))
            } | Sort-Object -Unique)
            if ($machines.Count -ne 1) { throw 'Pass -ObsExecutable with the path to the obs64.exe you want to use.' }
            $Architecture = $machines[0]
        }
    }
}
. (Join-Path $PSScriptRoot 'windows-bundle.ps1') $Architecture
$work = $null
try {
    if ($BundleRoot) {
        $work = New-TrackTempDirectory ([IO.Path]::GetTempPath())
        $Archive = Join-Path $work $TrackZipName
        New-TrackZip (Resolve-Path -LiteralPath $BundleRoot).Path $Archive
    } elseif (!$Archive) {
        if ($developer) {
            $root = Join-Path $root $TrackStage
        }
        $Archive = Join-Path $root $TrackZipName
    }
    if (!(Test-Path -LiteralPath $Archive -PathType Leaf)) {
        if ($developer) { throw "Missing $Archive. Run scripts/windows/Build.cmd first." }
        throw "Missing $Archive. Extract the entire release ZIP, including its payload."
    }
    $file = (Resolve-Path -LiteralPath $Archive).Path
    if ((Get-TrackPayloadArchitecture $file) -ne $TrackArchitecture) { throw "Wrong payload architecture for $TrackArchitecture" }
    if ($ObsExecutable) { $ObsExecutable = (Resolve-Path -LiteralPath $ObsExecutable).Path }
    Invoke-TrackDeployment -ObsExecutable $ObsExecutable -Script $PSCommandPath -Archive $file -NoElevation:$NoElevation
} finally {
    if ($work) { Remove-Item -LiteralPath $work -Force -Recurse }
}
