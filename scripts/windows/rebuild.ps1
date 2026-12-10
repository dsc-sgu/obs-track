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
    [string]$Configuration = 'Auto'
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
if ($PluginOnly -and !(Test-Path -LiteralPath (Join-Path $root '.deps/windows/bridge.sha256') -PathType Leaf)) {
    throw 'Bridge cache missing. Run scripts/windows/Build.cmd first.'
}
$options = @{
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
