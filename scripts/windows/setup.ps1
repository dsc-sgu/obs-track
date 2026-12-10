[CmdletBinding()]
param(
    [ValidatePattern('^\d+\.\d+\.\d+$')][string]$ObsTag = '30.0.0',
    [string]$ObsSourceDir,
    [string]$ObsCMakePrefixPath = $env:OBS_CMAKE_PREFIX_PATH,
    [string]$CMakePath,
    [string]$PythonPath,
    [string]$BazelPath
)
$ErrorActionPreference = 'Stop'
if ($env:OS -ne 'Windows_NT' -or ![Environment]::Is64BitProcess) { throw 'Use 64-bit PowerShell on Windows.' }
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
. (Join-Path $PSScriptRoot 'windows-bundle.ps1')
. (Join-Path $PSScriptRoot 'windows-tools.ps1')
& (Join-Path $PSScriptRoot 'validate-source-windows.ps1')
$git = (Get-Command git.exe -ErrorAction Stop).Source
$vswhere = Join-Path ([Environment]::GetEnvironmentVariable('ProgramFiles(x86)')) 'Microsoft Visual Studio\Installer\vswhere.exe'
if (!(Test-Path -LiteralPath $vswhere -PathType Leaf)) { throw 'Install Visual Studio 2026 with Desktop development with C++.' }
$vs = & $vswhere -latest -products '*' -version '[18.0,19.0)' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
if (!$vs) { throw 'Visual Studio 2026 with the x64 C++ tools was not found.' }
$cmake = Find-TrackCMake -Requested $CMakePath -VisualStudioRoot $vs -AllowDownload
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

if (!$ObsCMakePrefixPath) {
    if (!$ObsSourceDir) { $ObsSourceDir = "C:\dev\obs-studio-$ObsTag" }
    $ObsSourceDir = [IO.Path]::GetFullPath($ObsSourceDir)
    if (!(Test-Path -LiteralPath $ObsSourceDir)) {
        $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $ObsSourceDir))
        Invoke-Checked $git @('clone','--branch',$ObsTag,'--recursive',
            'https://github.com/obsproject/obs-studio.git',$ObsSourceDir)
    }
    $preset = Join-Path $ObsSourceDir 'CMakePresets.json'
    if (!(Test-Path -LiteralPath $preset -PathType Leaf)) { throw "Expected an OBS source checkout: $ObsSourceDir" }
    $sdk = Join-Path $ObsSourceDir 'build_x64'
    $config = Join-Path $sdk 'libobs\libobsConfig.cmake'
    $libraries = @(Get-ChildItem -LiteralPath (Join-Path $sdk 'libobs') -Filter 'obs.lib' -File -Recurse -ErrorAction SilentlyContinue)
    if (!(Test-Path -LiteralPath $config -PathType Leaf) -or !$libraries.Count) {
        if (Test-Path -LiteralPath (Join-Path $ObsSourceDir '.git')) {
            Invoke-Checked $git @('submodule','update','--init','--recursive') $ObsSourceDir
        }
        $cache = Join-Path $sdk 'CMakeCache.txt'
        if ((Test-Path -LiteralPath $cache) -and
            !(Select-String -LiteralPath $cache -Pattern '^CMAKE_GENERATOR:INTERNAL=Visual Studio 18 2026$' -Quiet)) {
            $sdk = Join-Path $ObsSourceDir 'build_x64_vs2026'
        }
        # The 30.0.0 preset selects VS 2022 unless the generator is overridden.
        Invoke-Checked $cmake @('--preset','windows-x64','-G','Visual Studio 18 2026',
            '-A','x64','-B',$sdk,'-DENABLE_BROWSER=OFF') $ObsSourceDir
        Invoke-Checked $cmake @('--build',$sdk,'--config','RelWithDebInfo','--target','libobs','obs-frontend-api','--parallel') $ObsSourceDir
    }
    # Reuse an existing libobs build, but make sure the new dock API is available.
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
$file = Join-Path $deps 'windows-settings.json'
$settings | ConvertTo-Json | Set-Content -LiteralPath $file -Encoding UTF8
Write-Host "OBS SDK: $($prefix.FullName)"
Write-Host 'Setup complete. Run scripts/windows/Build.cmd.' -ForegroundColor Green
