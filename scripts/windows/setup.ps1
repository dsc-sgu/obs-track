[CmdletBinding()]
param(
    [string]$ObsSourceDir,
    [string]$ObsCMakePrefixPath = $env:OBS_CMAKE_PREFIX_PATH,
    [string]$CMakePath,
    [string]$PythonPath,
    [string]$BazelPath,
    [ValidateSet('both','x64','arm64')][string]$Architecture = 'both'
)
$ErrorActionPreference = 'Stop'
if ($env:OS -ne 'Windows_NT' -or ![Environment]::Is64BitProcess) { throw 'Use 64-bit PowerShell on Windows.' }
. (Join-Path $PSScriptRoot 'windows-tools.ps1')
if ($Architecture -eq 'both') {
    Invoke-TrackBothArchitectures $PSCommandPath $PSBoundParameters
    return
}
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
. (Join-Path $PSScriptRoot 'windows-bundle.ps1') $Architecture
. (Join-Path $PSScriptRoot 'arm64-deps.ps1')
$arm = $TrackArchitecture -eq 'arm64'
$ObsTag = if ($arm) { '31.1.1' } else { '30.0.0' }
& (Join-Path $PSScriptRoot 'validate-source-windows.ps1')
$git = (Get-Command git.exe -ErrorAction Stop).Source
$vswhere = Join-Path ([Environment]::GetEnvironmentVariable('ProgramFiles(x86)')) 'Microsoft Visual Studio\Installer\vswhere.exe'
if (!(Test-Path -LiteralPath $vswhere -PathType Leaf)) { throw 'Install Visual Studio 2026 with Desktop development with C++.' }
$component = if ($arm) { 'Microsoft.VisualStudio.Component.VC.Tools.ARM64' } else { 'Microsoft.VisualStudio.Component.VC.Tools.x86.x64' }
$vs = & $vswhere -latest -products '*' -version '[18.0,19.0)' -requires $component -property installationPath
if (!$vs) { throw "Visual Studio 2026 with C++ tools for $TrackArchitecture was not found ($component)." }
$cmake = Find-TrackCMake -Requested $CMakePath -VisualStudioRoot $vs -AllowDownload
if ($arm) {
    Initialize-TrackArmRuntime $root
} else {
    Assert-TrackOpenCv
    if (!$PythonPath) {
        $launcher = Get-Command py.exe -ErrorAction SilentlyContinue
        if ($launcher) { $PythonPath = & $launcher.Source -3.12 -c 'import sys; print(sys.executable)' }
        if (!$PythonPath) { $PythonPath = (Get-Command python.exe -ErrorAction Stop).Source }
    }
    $PythonPath = (Resolve-Path -LiteralPath $PythonPath).Path
    & $PythonPath -c 'import sys; sys.exit(0 if sys.version_info[:2] == (3, 12) and sys.maxsize > 2**32 else 1)'
    if ($LASTEXITCODE -ne 0) { throw 'Install Python 3.12 x64 or pass -PythonPath.' }
    if (!$BazelPath) { $BazelPath = Get-TrackBazel $root }
    $BazelPath = (Resolve-Path -LiteralPath $BazelPath).Path
}

if (!$ObsCMakePrefixPath) {
    if (!$ObsSourceDir) {
        $ObsSourceDir = if ($arm) { "C:\dev\obs-studio-$ObsTag-arm64" } else { "C:\dev\obs-studio-$ObsTag" }
    }
    $ObsSourceDir = [IO.Path]::GetFullPath($ObsSourceDir)
    if (!(Test-Path -LiteralPath $ObsSourceDir)) {
        $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $ObsSourceDir))
        Invoke-Checked $git @('clone','--branch',$ObsTag,'--recursive',
            'https://github.com/obsproject/obs-studio.git',$ObsSourceDir)
    }
    $preset = Join-Path $ObsSourceDir 'CMakePresets.json'
    if (!(Test-Path -LiteralPath $preset -PathType Leaf)) { throw "Expected an OBS source checkout: $ObsSourceDir" }
    $sdk = Join-Path $ObsSourceDir "build_$TrackArchitecture"
    $config = Join-Path $sdk 'libobs\libobsConfig.cmake'
    $libraries = @(Get-ChildItem -LiteralPath (Join-Path $sdk 'libobs') -Filter 'obs.lib' -File -Recurse -ErrorAction SilentlyContinue)
    if (!(Test-Path -LiteralPath $config -PathType Leaf) -or !$libraries.Count) {
        if (Test-Path -LiteralPath (Join-Path $ObsSourceDir '.git')) {
            Invoke-Checked $git @('submodule','update','--init','--recursive') $ObsSourceDir
        }
        $cache = Join-Path $sdk 'CMakeCache.txt'
        if ((Test-Path -LiteralPath $cache) -and
            !(Select-String -LiteralPath $cache -Pattern '^CMAKE_GENERATOR:INTERNAL=Visual Studio 18 2026$' -Quiet)) {
            $sdk = Join-Path $ObsSourceDir "build_${TrackArchitecture}_vs2026"
        }
        $platform = if ($arm) { 'ARM64' } else { 'x64' }
        $configure = @('--preset',"windows-$TrackArchitecture",'-G','Visual Studio 18 2026',
            '-A',$platform,'-B',$sdk,'-DENABLE_BROWSER=OFF')
        if ($arm) {
            $hostQt = Get-TrackQtHost $ObsSourceDir
            $configure += "-DQT_HOST_PATH:PATH=$($hostQt.Replace('\','/'))"
        }
        Invoke-Checked $cmake $configure $ObsSourceDir
        Invoke-Checked $cmake @('--build',$sdk,'--config','RelWithDebInfo','--target','libobs','obs-frontend-api','--parallel') $ObsSourceDir
    }
    Invoke-Checked $cmake @('--build',$sdk,'--config','RelWithDebInfo','--target','obs-frontend-api','--parallel') $ObsSourceDir
    $ObsCMakePrefixPath = Join-Path $sdk 'libobs'
}
$prefix = Get-Item -LiteralPath $ObsCMakePrefixPath
if (!$prefix.PSIsContainer) { $prefix = $prefix.Directory }
if (!(Test-Path -LiteralPath (Join-Path $prefix.FullName 'libobsConfig.cmake'))) {
    $config = Get-ChildItem -LiteralPath $prefix.FullName -Recurse -File -Filter libobsConfig.cmake | Select-Object -First 1
    if (!$config) { throw "libobsConfig.cmake not found under $prefix" }
    $prefix = $config.Directory
}
Assert-TrackSdkArchitecture $prefix.FullName
$found = @('RelWithDebInfo','Release','Debug','MinSizeRel' | Where-Object {
    Test-Path -LiteralPath (Join-Path $prefix.FullName "$_\obs.lib") -PathType Leaf
})
if (!$found.Count) { throw "Build libobs first. No configuration with obs.lib under $prefix" }

$deps = Join-Path $root '.deps'
$null = [IO.Directory]::CreateDirectory($deps)
$settings = [ordered]@{
    ObsCMakePrefixPath = $prefix.FullName
    CMakePath = $cmake
    PythonPath = $PythonPath
    BazelPath = $BazelPath
}
$file = Join-Path $root $TrackSettings
$settings | ConvertTo-Json | Set-Content -LiteralPath $file -Encoding UTF8
Write-Host "OBS SDK: $($prefix.FullName)"
Write-Host "Setup complete for $TrackArchitecture." -ForegroundColor Green
