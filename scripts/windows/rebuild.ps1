[CmdletBinding()]
param(
    [switch]$PluginOnly,
    [string]$ObsCMakePrefixPath = $env:OBS_CMAKE_PREFIX_PATH,
    [string]$CMakePath,
    [string]$Qt6Dir = $env:Qt6_DIR,
    [string]$FrontendInclude = $env:TRACK_FRONTEND_INCLUDE,
    [string]$FrontendLibrary = $env:TRACK_FRONTEND_LIBRARY,
    [string]$W32PthreadsDir = $env:W32_PTHREADS_DIR,
    [string]$SIMDeIncludeDir = $env:SIMDe_INCLUDE_DIR,
    [ValidateSet('Auto','RelWithDebInfo','Release','Debug','MinSizeRel')]
    [string]$Configuration = 'Auto',
    [ValidateSet('both','x64','arm64')][string]$Architecture = 'both'
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'windows-tools.ps1')
if ($Architecture -eq 'both') {
    Invoke-TrackBothArchitectures $PSCommandPath $PSBoundParameters
    return
}
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
if ($PluginOnly -and $Architecture -eq 'x64' -and !(Test-Path -LiteralPath (Join-Path $root '.deps/windows/bridge.sha256') -PathType Leaf)) {
    throw 'Bridge cache missing. Run scripts/windows/Build.cmd first.'
}
$options = @{
    Architecture = $Architecture
    ObsCMakePrefixPath = $ObsCMakePrefixPath
    CMakePath = $CMakePath
    Qt6Dir = $Qt6Dir
    FrontendInclude = $FrontendInclude
    FrontendLibrary = $FrontendLibrary
    W32PthreadsDir = $W32PthreadsDir
    SIMDeIncludeDir = $SIMDeIncludeDir
    Configuration = $Configuration
    SkipMediaPipe = $PluginOnly
}
& (Join-Path $PSScriptRoot 'build.ps1') @options
