[CmdletBinding()]
param(
    [string]$ObsCMakePrefixPath = $env:OBS_CMAKE_PREFIX_PATH,
    [ValidateSet("Auto", "RelWithDebInfo", "Release", "Debug", "MinSizeRel")]
    [string]$Configuration = "Auto",
    [ValidateSet("Auto", "VisualStudio")]
    [string]$GeneratorMode = "Auto",
    [string]$CMakePath,
    [string]$Qt6Dir = $env:Qt6_DIR,
    [string]$FrontendInclude = $env:TRACK_FRONTEND_INCLUDE,
    [string]$FrontendLibrary = $env:TRACK_FRONTEND_LIBRARY,
    [string]$W32PthreadsDir = $env:W32_PTHREADS_DIR,
    [Alias("SIMDeDir")]
    [string]$SIMDeIncludeDir = $env:SIMDe_INCLUDE_DIR,
    [switch]$SkipMediaPipe,
    [switch]$SkipTests,
    [switch]$Clean,
    [ValidateSet('both','x64','arm64')][string]$Architecture = 'both'
)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version 2.0

if ($env:OS -ne 'Windows_NT' -or ![Environment]::Is64BitProcess) { throw 'Use 64-bit PowerShell on Windows.' }
. (Join-Path $PSScriptRoot 'windows-tools.ps1')
if ($Architecture -eq 'both') {
    Invoke-TrackBothArchitectures $PSCommandPath $PSBoundParameters
    return
}
$ProjectRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
. (Join-Path $PSScriptRoot 'windows-bundle.ps1') $Architecture
. (Join-Path $PSScriptRoot 'arm64-deps.ps1')
$arm = $TrackArchitecture -eq 'arm64'
$settingsFile = Join-Path $ProjectRoot $TrackSettings
$bridgeOptions = @{}
if (Test-Path -LiteralPath $settingsFile -PathType Leaf) {
    $settings = Get-Content -LiteralPath $settingsFile -Raw | ConvertFrom-Json
    if (!$ObsCMakePrefixPath) { $ObsCMakePrefixPath = $settings.ObsCMakePrefixPath }
    if (!$CMakePath) { $CMakePath = $settings.CMakePath }
    $bridgeOptions.PythonPath = $settings.PythonPath
    $bridgeOptions.BazelPath = $settings.BazelPath
}
$CMakeExe = Find-TrackCMake -Requested $CMakePath
if (!$ObsCMakePrefixPath) {
    $ObsCMakePrefixPath = if ($arm) { 'C:\dev\obs-studio-31.1.1-arm64\build_arm64\libobs' } else { 'C:\dev\obs-studio-30.0.0\build_x64\libobs' }
}

if (-not (Test-Path -LiteralPath $ObsCMakePrefixPath)) {
    throw "Run scripts/windows/Setup.cmd first. Missing OBS CMake package: $ObsCMakePrefixPath"
}

$ResolvedObsInput = Get-Item -LiteralPath $ObsCMakePrefixPath
if (-not $ResolvedObsInput.PSIsContainer) {
    if ($ResolvedObsInput.Name -ne "libobsConfig.cmake") {
        throw "Expected a directory or libobsConfig.cmake, got: $($ResolvedObsInput.FullName)"
    }
    $ResolvedObsPrefix = $ResolvedObsInput.Directory.FullName
}
elseif (Test-Path (Join-Path $ResolvedObsInput.FullName "libobsConfig.cmake")) {
    $ResolvedObsPrefix = $ResolvedObsInput.FullName
}
else {
    $FoundObsConfig = Get-ChildItem -Path $ResolvedObsInput.FullName -Recurse `
        -Filter "libobsConfig.cmake" -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if (-not $FoundObsConfig) {
        throw "libobsConfig.cmake was not found under: $($ResolvedObsInput.FullName)"
    }
    $ResolvedObsPrefix = $FoundObsConfig.Directory.FullName
}
Assert-TrackSdkArchitecture $ResolvedObsPrefix
Write-Host "OBS CMake package: $ResolvedObsPrefix"

function Test-W32PthreadsPackageDirectory {
    param([string]$Directory)

    if (-not $Directory) { return $false }
    if (-not (Test-Path -LiteralPath $Directory -PathType Container)) {
        return $false
    }

    foreach ($ConfigName in @(
        "w32-pthreadsConfig.cmake",
        "w32-pthreads-config.cmake",
        "w32-pthreads.cps"
    )) {
        if (Test-Path -LiteralPath (Join-Path $Directory $ConfigName) -PathType Leaf) {
            return $true
        }
    }

    return $false
}

$ObsBuildRoot = Split-Path -Parent $ResolvedObsPrefix

$ObsConfigurationOrder = @(
    "RelWithDebInfo",
    "Release",
    "Debug",
    "MinSizeRel"
)

$AvailableObsLibraries = @()
foreach ($CandidateConfiguration in $ObsConfigurationOrder) {
    $CandidateLibrary = Join-Path $ResolvedObsPrefix `
        (Join-Path $CandidateConfiguration "obs.lib")

    if (Test-Path -LiteralPath $CandidateLibrary -PathType Leaf) {
        $AvailableObsLibraries += [pscustomobject]@{
            Configuration = $CandidateConfiguration
            Path          = (Resolve-Path -LiteralPath $CandidateLibrary).Path
        }
    }
}

if ($Configuration -eq "Auto") {
    $SelectedObsLibrary = $AvailableObsLibraries | Select-Object -First 1

    if (-not $SelectedObsLibrary) {
        throw @"
libobsConfig.cmake was found, but no built obs.lib was found for any supported
Visual Studio configuration.

Checked below:
  $ResolvedObsPrefix

Expected one of:
  RelWithDebInfo\obs.lib
  Release\obs.lib
  Debug\obs.lib
  MinSizeRel\obs.lib

Build OBS first, for example:
  cmake --build "$ObsBuildRoot" --config Release --target libobs --parallel
"@
    }

    $Configuration = $SelectedObsLibrary.Configuration
}
else {
    $SelectedObsLibrary = $AvailableObsLibraries |
        Where-Object { $_.Configuration -eq $Configuration } |
        Select-Object -First 1

    if (-not $SelectedObsLibrary) {
        $AvailableText = if ($AvailableObsLibraries) {
            ($AvailableObsLibraries |
                ForEach-Object { "  $($_.Configuration): $($_.Path)" }) -join "`r`n"
        }
        else {
            "  <none>"
        }

        throw @"
The requested TrackOBS configuration '$Configuration' has no matching OBS
import library:

  $(Join-Path $ResolvedObsPrefix (Join-Path $Configuration "obs.lib"))

Available OBS configurations:
$AvailableText

Choose an available configuration or use:
  -Configuration Auto
"@
    }
}

$ResolvedObsLibrary = $SelectedObsLibrary.Path
Write-Host "OBS build configuration: $Configuration"
Write-Host "OBS import library:      $ResolvedObsLibrary"

$ResolvedW32PthreadsDir = $null

# 1. Explicit argument/environment variable.
if ($W32PthreadsDir) {
    $ExplicitW32Dir = (Resolve-Path -LiteralPath $W32PthreadsDir -ErrorAction Stop).Path
    if (-not (Test-W32PthreadsPackageDirectory -Directory $ExplicitW32Dir)) {
        throw @"
The supplied w32-pthreads directory does not contain a package configuration:
  $ExplicitW32Dir

Expected one of:
  w32-pthreadsConfig.cmake
  w32-pthreads-config.cmake
  w32-pthreads.cps
"@
    }
    $ResolvedW32PthreadsDir = $ExplicitW32Dir
}

# 2. Reuse the exact dependency directory recorded by the OBS configuration.
if (-not $ResolvedW32PthreadsDir) {
    $ObsCachePath = Join-Path $ObsBuildRoot "CMakeCache.txt"
    if (Test-Path -LiteralPath $ObsCachePath -PathType Leaf) {
        $CachedW32Dir = $null

        foreach ($CacheLine in Get-Content -LiteralPath $ObsCachePath) {
            if ($CacheLine -match '^w32-pthreads_DIR(?::[^=]*)?=(.+)$') {
                $CachedW32Dir = $Matches[1].Trim()
                break
            }
        }

        if ($CachedW32Dir -and
            $CachedW32Dir -notmatch '-NOTFOUND$' -and
            (Test-W32PthreadsPackageDirectory -Directory $CachedW32Dir)) {
            $ResolvedW32PthreadsDir =
                (Resolve-Path -LiteralPath $CachedW32Dir).Path
        }
    }
}

# 3. Check the standard OBS build-tree locations.
if (-not $ResolvedW32PthreadsDir) {
    $W32Candidates = @(
        (Join-Path $ObsBuildRoot "deps\w32-pthreads"),
        (Join-Path $ObsBuildRoot "_deps\w32-pthreads-build")
    )

    foreach ($CandidateDir in $W32Candidates) {
        if (Test-W32PthreadsPackageDirectory -Directory $CandidateDir) {
            $ResolvedW32PthreadsDir =
                (Resolve-Path -LiteralPath $CandidateDir).Path
            break
        }
    }
}

# 4. Last resort: locate the generated package config below the OBS build tree.
if (-not $ResolvedW32PthreadsDir) {
    $FoundW32Config = Get-ChildItem `
        -LiteralPath $ObsBuildRoot `
        -Recurse `
        -File `
        -ErrorAction SilentlyContinue |
        Where-Object {
            $_.Name -eq "w32-pthreadsConfig.cmake" -or
            $_.Name -eq "w32-pthreads-config.cmake" -or
            $_.Name -eq "w32-pthreads.cps"
        } |
        Select-Object -First 1

    if ($FoundW32Config) {
        $ResolvedW32PthreadsDir = $FoundW32Config.Directory.FullName
    }
}

if (-not $ResolvedW32PthreadsDir) {
    throw @"
libobs was found, but its required w32-pthreads CMake package was not found.

OBS build root inspected:
  $ObsBuildRoot

Locate it with:
  Get-ChildItem "C:\dev\obs-studio" -Recurse `
    -Filter "w32-pthreadsConfig.cmake" -ErrorAction SilentlyContinue

Then rerun this script with:
  -W32PthreadsDir "<directory containing w32-pthreadsConfig.cmake>"
"@
}

Write-Host "OBS w32-pthreads package: $ResolvedW32PthreadsDir"

function Test-SIMDeIncludeDirectory {
    param([string]$Directory)

    if (-not $Directory) { return $false }
    if (-not (Test-Path -LiteralPath $Directory -PathType Container)) {
        return $false
    }

    foreach ($HeaderPath in @(
        "simde\simde-common.h",
        "simde\x86\sse2.h",
        "simde\x86\avx2.h"
    )) {
        if (Test-Path -LiteralPath (Join-Path $Directory $HeaderPath) -PathType Leaf) {
            return $true
        }
    }

    return $false
}

$ObsSourceRoot = Split-Path -Parent $ObsBuildRoot
$ResolvedSIMDeFinderDir = $null
$ResolvedSIMDeIncludeDir = $null

$obsPackage = Get-Content -LiteralPath (Join-Path $ResolvedObsPrefix 'libobsConfig.cmake') -Raw
$needsSimde = $obsPackage -match '(?i)find_(?:dependency|package)\s*\(\s*SIMDe\b'
if ($needsSimde -or $SIMDeIncludeDir) {
    $SIMDeFinderCandidates = @(
        (Join-Path $ResolvedObsPrefix "finders"),
        (Join-Path $ObsSourceRoot "cmake\finders")
    )

    foreach ($FinderDir in $SIMDeFinderCandidates) {
        if (Test-Path -LiteralPath (Join-Path $FinderDir "FindSIMDe.cmake") -PathType Leaf) {
            $ResolvedSIMDeFinderDir = (Resolve-Path -LiteralPath $FinderDir).Path
            break
        }
    }

    if ($needsSimde -and !$ResolvedSIMDeFinderDir) {
        throw @"
    libobs was found, but OBS' FindSIMDe.cmake module was not found.

    Checked:
      $(Join-Path $ResolvedObsPrefix "finders")
      $(Join-Path $ObsSourceRoot "cmake\finders")

    Expected file:
      FindSIMDe.cmake

    Restore the OBS source tree/submodules or pass a complete OBS build package.
"@
    }

    # 1. Explicit include directory. -SIMDeDir remains accepted as an alias.
    if ($SIMDeIncludeDir) {
        $ExplicitSIMDeIncludeDir =
            (Resolve-Path -LiteralPath $SIMDeIncludeDir -ErrorAction Stop).Path

        if (-not (Test-SIMDeIncludeDirectory -Directory $ExplicitSIMDeIncludeDir)) {
            throw @"
    The supplied SIMDe include directory is invalid:
      $ExplicitSIMDeIncludeDir

    It must contain a 'simde' subdirectory, for example:
      <directory>\simde\simde-common.h
"@
        }

        $ResolvedSIMDeIncludeDir = $ExplicitSIMDeIncludeDir
    }

    # 2. Reuse the exact include directory recorded by the successful OBS build.
    if (-not $ResolvedSIMDeIncludeDir) {
        $ObsCachePath = Join-Path $ObsBuildRoot "CMakeCache.txt"

        if (Test-Path -LiteralPath $ObsCachePath -PathType Leaf) {
            foreach ($CacheLine in Get-Content -LiteralPath $ObsCachePath) {
                if ($CacheLine -match '^SIMDe_INCLUDE_DIR(?::[^=]*)?=(.+)$') {
                    $CachedSIMDeIncludeDir = $Matches[1].Trim()

                    if ($CachedSIMDeIncludeDir -and
                        $CachedSIMDeIncludeDir -notmatch '-NOTFOUND$' -and
                        (Test-SIMDeIncludeDirectory -Directory $CachedSIMDeIncludeDir)) {
                        $ResolvedSIMDeIncludeDir =
                            (Resolve-Path -LiteralPath $CachedSIMDeIncludeDir).Path
                    }

                    break
                }
            }
        }
    }

    # 3. Check common OBS dependency locations.
    if (-not $ResolvedSIMDeIncludeDir) {
        $SIMDeIncludeCandidates = @(
            (Join-Path $ObsBuildRoot "deps\simde\include"),
            (Join-Path $ObsBuildRoot "_deps\simde-src"),
            (Join-Path $ObsSourceRoot ".deps\obs-deps\include"),
            (Join-Path $ObsSourceRoot "libobs\util"),
            (Join-Path $ObsSourceRoot "deps\simde")
        )

        foreach ($CandidateDir in $SIMDeIncludeCandidates) {
            if (Test-SIMDeIncludeDirectory -Directory $CandidateDir) {
                $ResolvedSIMDeIncludeDir =
                    (Resolve-Path -LiteralPath $CandidateDir).Path
                break
            }
        }
    }

    # 4. Locate simde-common.h and derive the include root above the 'simde' folder.
    if (-not $ResolvedSIMDeIncludeDir) {
        foreach ($SearchRoot in @($ObsBuildRoot, $ObsSourceRoot)) {
            if (-not (Test-Path -LiteralPath $SearchRoot -PathType Container)) {
                continue
            }

            $FoundSIMDeHeader = Get-ChildItem `
                -LiteralPath $SearchRoot `
                -Recurse `
                -File `
                -Filter "simde-common.h" `
                -ErrorAction SilentlyContinue |
                Where-Object { $_.Directory.Name -eq "simde" } |
                Select-Object -First 1

            if ($FoundSIMDeHeader) {
                $CandidateIncludeRoot = $FoundSIMDeHeader.Directory.Parent.FullName

                if (Test-SIMDeIncludeDirectory -Directory $CandidateIncludeRoot) {
                    $ResolvedSIMDeIncludeDir = $CandidateIncludeRoot
                    break
                }
            }
        }
    }

    if (-not $ResolvedSIMDeIncludeDir) {
        throw @"
    libobs was found, and FindSIMDe.cmake was found, but the SIMDe headers were not.

    OBS cache inspected:
      $(Join-Path $ObsBuildRoot "CMakeCache.txt")

    Find the include root with:
      Select-String `
        -Path "$(Join-Path $ObsBuildRoot "CMakeCache.txt")" `
        -Pattern "^SIMDe_INCLUDE_DIR"

    or:
      Get-ChildItem "C:\dev\obs-studio" -Recurse -File `
        -Filter "simde-common.h" -ErrorAction SilentlyContinue

    Pass the directory ABOVE the 'simde' folder:
      -SIMDeIncludeDir "<directory containing simde\simde-common.h>"
"@
    }

}
$CMakeModulePaths = @()
if ($ResolvedSIMDeFinderDir) { $CMakeModulePaths += $ResolvedSIMDeFinderDir }
$ProjectCMakeDirectory = Join-Path $ProjectRoot "cmake"
if (Test-Path -LiteralPath $ProjectCMakeDirectory -PathType Container) {
    $CMakeModulePaths += (Resolve-Path -LiteralPath $ProjectCMakeDirectory).Path
}

$buildRoot = Join-Path $ProjectRoot 'build'
$null = [IO.Directory]::CreateDirectory($buildRoot)
$buildLock = [IO.File]::Open((Join-Path $buildRoot 'windows-build.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
try {
    if ($arm) {
        Initialize-TrackArmRuntime $ProjectRoot
        $ConfigurePreset = 'windows-vs2026-arm64'
    } else {
        if (!$SkipMediaPipe) {
            & (Join-Path $PSScriptRoot 'bootstrap-mediapipe.ps1') @bridgeOptions
        } elseif (Test-Path -LiteralPath (Join-Path $ProjectRoot '.deps/windows/bridge.sha256')) {
            Assert-TrackBridgeCache $ProjectRoot
        }
        Assert-TrackDll (Join-Path $ProjectRoot '.deps/windows/track_mediapipe.dll')
        Assert-TrackDll (Join-Path $ProjectRoot '.deps/windows/opencv_world3410.dll')
        Assert-TrackModel (Join-Path $ProjectRoot '.deps/models/pose_landmarker_lite.task')
        $ConfigurePreset = 'windows-vs2026'
    }
    $BuildPreset = "$ConfigurePreset-release"
    $TestPreset = "$ConfigurePreset-tests"
    $BuildDirectory = Join-Path $ProjectRoot "build\$ConfigurePreset"

    if ($Clean -and (Test-Path $BuildDirectory)) {
        Assert-PlainTree $BuildDirectory
        Remove-Item -Recurse -Force -LiteralPath $BuildDirectory
    }

    function ConvertTo-CMakePath {
        param([string]$Path)

        if (-not $Path) { return $Path }

        return ($Path -replace '\\', '/')
    }

    $CMakeObsPrefix = ConvertTo-CMakePath -Path $ResolvedObsPrefix
    $CMakeW32PthreadsDir = ConvertTo-CMakePath -Path $ResolvedW32PthreadsDir
    $CMakeSIMDeIncludeDir = ConvertTo-CMakePath -Path $ResolvedSIMDeIncludeDir

    $CMakeModulePath = ($CMakeModulePaths |
        ForEach-Object { ConvertTo-CMakePath -Path $_ }) -join ";"

    $CMakePrefixPath = @(
        $CMakeObsPrefix,
        $CMakeW32PthreadsDir
    ) -join ";"

    if (!$FrontendInclude) {
        $FrontendInclude = Join-Path $ObsSourceRoot 'UI/obs-frontend-api'
        if (!(Test-Path (Join-Path $FrontendInclude 'obs-frontend-api.h'))) {
            $FrontendInclude = Join-Path $ObsSourceRoot 'frontend/api'
        }
    }
    if (!$FrontendLibrary) {
        $frontend = Get-ChildItem -LiteralPath $ObsBuildRoot -Recurse -File -Filter 'obs-frontend-api.lib' -ErrorAction SilentlyContinue |
            Where-Object { $_.Directory.Name -eq $Configuration } | Select-Object -First 1
        if (!$frontend -and (Test-Path (Join-Path $ObsBuildRoot 'CMakeCache.txt'))) {
            Invoke-Checked $CMakeExe @('--build',$ObsBuildRoot,'--config',$Configuration,'--target','obs-frontend-api','--parallel') $ObsSourceRoot
            $frontend = Get-ChildItem -LiteralPath $ObsBuildRoot -Recurse -File -Filter 'obs-frontend-api.lib' -ErrorAction SilentlyContinue |
                Where-Object { $_.Directory.Name -eq $Configuration } | Select-Object -First 1
        }
        if ($frontend) { $FrontendLibrary = $frontend.FullName }
    }
    if (!$Qt6Dir) {
        $obsCache = Join-Path $ObsBuildRoot 'CMakeCache.txt'
        if (Test-Path $obsCache) {
            $qtEntry = Select-String -LiteralPath $obsCache -Pattern '^Qt6_DIR:[^=]+=(.+)$' | Select-Object -First 1
            if ($qtEntry) { $Qt6Dir = $qtEntry.Matches[0].Groups[1].Value }
        }
    }
    if (!$FrontendLibrary -or !(Test-Path $FrontendLibrary) -or !(Test-Path (Join-Path $FrontendInclude 'obs-frontend-api.h'))) {
        throw 'OBS frontend SDK missing. Run Setup.cmd, or provide -FrontendInclude and -FrontendLibrary.'
    }
    if (!$Qt6Dir -or !(Test-Path (Join-Path $Qt6Dir 'Qt6Config.cmake'))) {
        throw 'Qt6 SDK matching OBS is required. Set -Qt6Dir to the directory containing Qt6Config.cmake.'
    }

    $ConfigureArguments = @(
        "--preset", $ConfigurePreset,
        "-DTRACK_BUILD_PLUGIN=ON",
        "-DTRACK_ENABLE_DOCK=ON",
        "-DQt6_DIR:PATH=$(ConvertTo-CMakePath $Qt6Dir)",
        "-DTRACK_FRONTEND_INCLUDE:PATH=$(ConvertTo-CMakePath $FrontendInclude)",
        "-DTRACK_FRONTEND_LIBRARY:FILEPATH=$(ConvertTo-CMakePath $FrontendLibrary)",
        "-DTRACK_STAGE_DIR:PATH=$(ConvertTo-CMakePath (Join-Path $BuildDirectory 'post-build'))",
        "-Dlibobs_DIR=$CMakeObsPrefix",
        "-Dw32-pthreads_DIR=$CMakeW32PthreadsDir",
        "-DCMAKE_MODULE_PATH=$CMakeModulePath",
        "-DCMAKE_PREFIX_PATH=$CMakePrefixPath"
    )

    if ($ResolvedSIMDeIncludeDir) {
        $ConfigureArguments += "-DSIMDe_INCLUDE_DIR=$CMakeSIMDeIncludeDir"
    }
    if ($arm) {
        $qtCore = Join-Path $Qt6Dir '../../../bin/Qt6Core.dll'
        Assert-TrackDll $qtCore
        $qtHost = $env:QT_HOST_PATH
        $cache = Join-Path $ObsBuildRoot 'CMakeCache.txt'
        if (!$qtHost -and (Test-Path -LiteralPath $cache)) {
            $entry = Select-String -LiteralPath $cache -Pattern '^QT_HOST_PATH:[^=]+=(.+)$' | Select-Object -First 1
            if ($entry) { $qtHost = $entry.Matches[0].Groups[1].Value }
        }
        if ($qtHost) { $ConfigureArguments += "-DQT_HOST_PATH:PATH=$(ConvertTo-CMakePath $qtHost)" }
    }
    Write-Host "TrackOBS target architecture: $TrackArchitecture"
    Write-Host "CMake module path:           $CMakeModulePath"
    Write-Host "CMake prefix path:           $CMakePrefixPath"

    Invoke-Checked -FilePath $CMakeExe `
        -Arguments $ConfigureArguments `
        -WorkingDirectory $ProjectRoot

    Invoke-Checked -FilePath $CMakeExe -Arguments @(
        "--build", "--preset", $BuildPreset,
        "--config", $Configuration
    ) -WorkingDirectory $ProjectRoot

    $stage = Join-Path $ProjectRoot $TrackStage
    if ($arm -and !$SkipTests -and (Get-TrackWindowsArchitecture) -ne 'arm64') {
        Write-Host 'Cross-build: run CTest and bridge-frame-check on Windows ARM64. Target executables cannot run on this host.'
        $SkipTests = $true
    }
    $work = New-TrackTempDirectory $stage
    $bridgeOverride = $env:TRACK_MEDIAPIPE_BRIDGE
    try {
        $env:TRACK_MEDIAPIPE_BRIDGE = $null
        if (!$SkipTests) {
            $ctest = Join-Path (Split-Path -Parent $CMakeExe) 'ctest.exe'
            Invoke-Checked $ctest @('--preset',$TestPreset,'-C',$Configuration,'--output-on-failure','--no-tests=error') $ProjectRoot
        }
        Invoke-Checked $CMakeExe @('--install',$BuildDirectory,'--config',$Configuration,'--prefix',$work) $ProjectRoot
        $bundle = Join-Path $work $TrackName
        Assert-TrackBundle $bundle
        if (!$SkipTests) {
            $check = Join-Path $BuildDirectory "$Configuration\bridge-frame-check.exe"
            Invoke-Checked $check @((Join-Path $bundle 'bin/64bit/track_mediapipe.dll'),
                (Join-Path $bundle 'data/mediapipe/pose_landmarker_lite.task')) $ProjectRoot
        }
        $payload = Join-Path $work $TrackZipName
        New-TrackZip $bundle $payload
        Publish-TrackFolder $bundle $stage $payload
    } finally {
        $env:TRACK_MEDIAPIPE_BRIDGE = $bridgeOverride
        Remove-Item -LiteralPath $work -Recurse -Force
    }
    Write-Host "Ready to install: $(Join-Path $stage $TrackZipName)" -ForegroundColor Green
} finally { $buildLock.Dispose() }
