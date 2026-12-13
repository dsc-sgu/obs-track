[CmdletBinding()]
param()

$ErrorActionPreference = "Stop"
Set-StrictMode -Version 2.0
$ProjectRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)

$RequiredFiles = @(
    "CMakeLists.txt",
    "CMakePresets.json",
    "LICENSE",
    "README.md",
    "licenses\SIMDe.txt",
    "licenses\OpenCV-3.4.10.txt",
    "licenses\zlib-OpenCV-3.4.10.txt",
    "src\track-filter.cpp",
    "src\tracking-dock.cpp",
    "src\tracking-dock.hpp",
    "src\dock-preview.hpp",
    "cmake\TrackingDock.cmake",
    "tests\dock-preview-test.cpp",
    "src\mediapipe-loader.cpp",
    "src\person-tracker.cpp",
    "src\person-tracker.hpp",
    "src\tracker-state.cpp",
    "include\track_mediapipe_bridge.h",
    "bridge\track_mediapipe_tasks_bridge.cc",
    "bridge\BUILD.windows.bazel",
    "bridge\pose-landmarker-c-api.hpp",
    "bridge\mediapipe-c.def",
    "bridge\mediapipe-c-0.10.35\LICENSE",
    "bridge\mediapipe-c-0.10.35\mediapipe\tasks\c\vision\pose_landmarker\pose_landmarker.h",
    "cmake\WindowsArmBridge.cmake",
    "scripts\windows\arm64-deps.ps1",
    "data\effects\track_crop.effect",
    "data\locale\ru-RU.ini",
    "scripts\windows\bootstrap-mediapipe.ps1",
    "scripts\windows\build.ps1",
    "scripts\windows\install.ps1",
    "scripts\windows\setup.ps1",
    "scripts\windows\rebuild.ps1",
    "scripts\windows\package.ps1",
    "scripts\windows\uninstall.ps1",
    "scripts\windows\windows-bundle.ps1",
    "scripts\windows\windows-tools.ps1",
    "data\locale\en-US.ini",
    "tests\bridge-frame-check.cpp",
    "BUILDING-WINDOWS.md",
    "scripts\windows\Setup.cmd", "scripts\windows\Build.cmd", "scripts\windows\Rebuild.cmd", "scripts\windows\Install.cmd", "scripts\windows\Uninstall.cmd", "scripts\windows\Package.cmd"
)

foreach ($RelativePath in $RequiredFiles) {
    $FullPath = Join-Path $ProjectRoot $RelativePath
    if (-not (Test-Path -LiteralPath $FullPath -PathType Leaf)) {
        throw "Missing required file: $RelativePath"
    }
}

foreach ($file in Get-ChildItem -LiteralPath $PSScriptRoot -Filter '*.ps1' -File) {
    $issues = $null
    [void][Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$null, [ref]$issues)
    if ($issues.Count) { throw "Invalid PowerShell file $($file.Name): $($issues[0].Message)" }
}

$PresetJson = Get-Content (Join-Path $ProjectRoot "CMakePresets.json") -Raw |
    ConvertFrom-Json
$PresetNames = @($PresetJson.configurePresets | ForEach-Object { $_.name })
foreach ($ExpectedPreset in @("windows-vs2026", "windows-vs2026-arm64")) {
    if ($PresetNames -notcontains $ExpectedPreset) {
        throw "Missing CMake configure preset: $ExpectedPreset"
    }
}

$CMakeText = Get-Content (Join-Path $ProjectRoot "CMakeLists.txt") -Raw
if ($CMakeText -notmatch 'bin/64bit' -or $CMakeText -notmatch 'TRACK_POSE_MODEL') {
    throw "CMake staging rules are incomplete."
}
if ($CMakeText -notmatch 'person-tracker-test') {
    throw "CMake is missing the multi-person tracker regression test."
}

$BridgeText = Get-Content `
    (Join-Path $ProjectRoot "bridge\track_mediapipe_tasks_bridge.cc") -Raw
if ($BridgeText -notmatch 'TRACK_MP_MAX_PERSONS') {
    throw "MediaPipe Tasks bridge is not configured for multi-person output."
}

foreach ($Symbol in @(
    "track_mp_api_version",
    "track_mp_create",
    "track_mp_destroy",
    "track_mp_submit_rgba",
    "track_mp_latest_result",
    "track_mp_last_error"
)) {
    if ($BridgeText -notmatch $Symbol) {
        throw "MediaPipe bridge does not implement: $Symbol"
    }
}


$BuildRuleText = Get-Content `
    (Join-Path $ProjectRoot "bridge\BUILD.windows.bazel") -Raw
if ($BuildRuleText -notmatch 'load\("@rules_cc//cc:cc_binary\.bzl",\s*"cc_binary"\)') {
    throw "BUILD.windows.bazel must explicitly load cc_binary from rules_cc."
}
if ($BuildRuleText -match '(?m)^\s*hdrs\s*=') {
    throw "BUILD.windows.bazel must place the bridge header in srcs for cc_binary."
}

$BootstrapText = Get-Content `
    (Join-Path $ProjectRoot "scripts\windows\bootstrap-mediapipe.ps1") -Raw
foreach ($RequiredFragment in @(
    '--noenable_bzlmod',
    'USE_BAZEL_VERSION',
    'refs/tags/$MediaPipeVersion',
    '//track_obs_bridge:track_mediapipe.dll'
)) {
    if ($BootstrapText -notmatch [regex]::Escape($RequiredFragment)) {
        throw "Bootstrap is missing required Bazel compatibility fragment: $RequiredFragment"
    }
}

Write-Host "Windows source package validation passed." -ForegroundColor Green
