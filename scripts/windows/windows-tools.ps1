Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

function Invoke-TrackBothArchitectures {
    param([string]$EntryPoint, [System.Collections.IDictionary]$Parameters)
    $step = [IO.Path]::GetFileNameWithoutExtension($EntryPoint)
    $shellName = if ($PSVersionTable.PSEdition -eq 'Desktop') { 'powershell.exe' } else { 'pwsh' }
    $shell = Join-Path $PSHOME $shellName
    if (![IO.File]::Exists($shell) -and [IO.File]::Exists("$shell.exe")) { $shell += '.exe' }

    $options = @{}
    foreach ($item in $Parameters.GetEnumerator()) {
        $options[$item.Key] = if ($item.Value -is [switch]) { $item.Value.IsPresent } else { $item.Value }
    }
    $failed = @()
    foreach ($target in 'x64','arm64') {
        Write-Host "[$step] $target" -ForegroundColor Cyan
        $options.Architecture = $target
        try {
            & $shell -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command {
                param($entry, $parameters)
                $ErrorActionPreference = 'Stop'
                function Select-SdkPath([string]$Value) {
                    if ($Value -and $Value.Contains('{arch}')) { return $Value.Replace('{arch}', $parameters.Architecture) }
                    if ($parameters.Architecture -eq 'x64') { return $Value }
                    return $null
                }
                $sdkPaths = @{
                    ObsSourceDir = $null
                    ObsCMakePrefixPath = 'OBS_CMAKE_PREFIX_PATH'
                    Qt6Dir = 'Qt6_DIR'
                    FrontendInclude = 'TRACK_FRONTEND_INCLUDE'
                    FrontendLibrary = 'TRACK_FRONTEND_LIBRARY'
                    W32PthreadsDir = 'W32_PTHREADS_DIR'
                    SIMDeIncludeDir = 'SIMDe_INCLUDE_DIR'
                }
                foreach ($name in $sdkPaths.Keys) {
                    $variable = $sdkPaths[$name]
                    if ($variable) {
                        $value = [Environment]::GetEnvironmentVariable($variable)
                        if ($value) {
                            [Environment]::SetEnvironmentVariable($variable, (Select-SdkPath $value), 'Process')
                        }
                    }
                    if ($parameters.ContainsKey($name) -and $parameters[$name]) {
                        $path = Select-SdkPath $parameters[$name]
                        if ($null -eq $path) { $parameters.Remove($name) }
                        else { $parameters[$name] = $path }
                    }
                }
                & $entry @parameters
            } -Args $EntryPoint,$options
            if ($LASTEXITCODE -eq 0) { continue }
        } catch { Write-Warning "[$step/$target] $($_.Exception.Message)" }
        $failed += $target
    }
    if ($failed.Count) { throw "$step failed for $($failed -join ', '). See the corresponding output above." }
    Write-Host "$step completed for x64 and ARM64." -ForegroundColor Green
}

function Invoke-Checked {
    param([string]$FilePath, [string[]]$Arguments, [string]$WorkingDirectory)
    if ($WorkingDirectory) { Push-Location -LiteralPath $WorkingDirectory }
    try {
        Write-Host "> $FilePath $($Arguments -join ' ')" -ForegroundColor DarkGray
        & $FilePath @Arguments
        if ($LASTEXITCODE -ne 0) { throw "Exit code $LASTEXITCODE from $FilePath" }
    } finally {
        if ($WorkingDirectory) { Pop-Location }
    }
}

function Resolve-TrackCMake([string]$Path) {
    $Path = [Environment]::ExpandEnvironmentVariables($Path.Trim().Trim('"'))
    if (Test-Path -LiteralPath $Path -PathType Container) {
        $bin = Join-Path $Path 'bin/cmake.exe'
        if (Test-Path -LiteralPath $bin -PathType Leaf) { $Path = $bin }
        else { $Path = Join-Path $Path 'cmake.exe' }
    }
    if (!(Test-Path -LiteralPath $Path -PathType Leaf)) { throw "File not found: $Path" }
    $exe = (Get-Item -LiteralPath $Path).FullName
    $raw = & $exe -E capabilities
    if ($LASTEXITCODE -ne 0) { throw "cmake -E capabilities returned $LASTEXITCODE" }
    $caps = ($raw -join [Environment]::NewLine) | ConvertFrom-Json
    $version = $caps.version.string
    $generators = @($caps.generators | ForEach-Object { $_.name })
    if ($generators -notcontains 'Visual Studio 18 2026') {
        throw "CMake $version does not provide the 'Visual Studio 18 2026' generator."
    }
    $bin = Split-Path -Parent $exe
    if (!(Test-Path -LiteralPath (Join-Path $bin 'ctest.exe') -PathType Leaf)) {
        throw "CMake $version is missing ctest.exe in $bin"
    }
    Write-Host "CMake $version - $exe [Visual Studio 18 2026]" -ForegroundColor Green
    return $exe
}

function Install-TrackCMake([string]$Tools) {
    $name = 'cmake-4.2.3-windows-x86_64'
    $expected = 'eb4ebf5155dbb05436d675706b2a08189430df58904257ae5e91bcba4c86933c'
    $dest = Join-Path $Tools $name
    if (Test-Path -LiteralPath $dest) {
        throw "Cached CMake is unusable. Rename '$dest' and run scripts/windows/Setup.cmd again, or pass -CMakePath."
    }
    $work = New-TrackTempDirectory $Tools
    $archive = Join-Path $work 'cmake.zip'
    $localZip = Join-Path $Tools "$name.zip"
    $ProgressPreference = 'SilentlyContinue'
    try {
        if (Test-Path -LiteralPath $localZip -PathType Leaf) {
            Write-Host "Checking local CMake archive: $localZip"
            [IO.File]::Copy($localZip, $archive)
        } else {
            $urls = @(
                "https://github.com/Kitware/CMake/releases/download/v4.2.3/$name.zip"
                "https://cmake.org/files/v4.2/$name.zip"
            )
            $failures = @()
            foreach ($url in $urls) {
                try {
                    Write-Host "Downloading CMake 4.2.3 x64: $url"
                    Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $archive -TimeoutSec 180 -ErrorAction Stop
                    break
                } catch {
                    [IO.File]::Delete($archive)
                    $failures += $_.Exception.Message
                }
            }
            if (![IO.File]::Exists($archive)) {
                throw "Download failed: $($failures -join ' | '). Put the official ZIP at '$localZip', or run scripts/windows/Setup.cmd -CMakePath with a CMake 4.2+ executable."
            }
        }
        if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ne $expected) {
            throw "CMake ZIP failed SHA-256 verification. Check the download or '$localZip'. Nothing was installed."
        }
        Write-Host 'CMake SHA-256 verified. Extracting into the project...'
        [IO.Compression.ZipFile]::ExtractToDirectory($archive, $work)
        $folder = Join-Path $work $name
        foreach ($file in 'bin/cmake.exe', 'bin/ctest.exe', 'share/cmake-4.2/Modules/CMake.cmake') {
            if (![IO.File]::Exists((Join-Path $folder $file))) { throw "Missing $file in the CMake ZIP." }
        }
        [IO.Directory]::Move($folder, $dest)
    } finally {
        Remove-Item -LiteralPath $work -Recurse -Force
    }
    return (Join-Path $dest 'bin/cmake.exe')
}

function Find-TrackCMake {
    param([string]$Requested, [string]$VisualStudioRoot, [switch]$AllowDownload)
    if ($Requested) {
        try { return (Resolve-TrackCMake $Requested) }
        catch { throw "Cannot use '$Requested'. $($_.Exception.Message) Run scripts/windows/Setup.cmd without -CMakePath for automatic selection." }
    }

    $tools = Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) '.deps/tools'
    $paths = @()
    if ($env:CMAKE_EXE) { $paths += $env:CMAKE_EXE }
    $paths += Join-Path $tools 'cmake-4.2.3-windows-x86_64/bin/cmake.exe'
    if ($env:ProgramFiles) { $paths += Join-Path $env:ProgramFiles 'CMake/bin/cmake.exe' }
    if ($VisualStudioRoot) {
        $paths += Join-Path $VisualStudioRoot 'Common7/IDE/CommonExtensions/Microsoft/CMake/CMake/bin/cmake.exe'
    }
    foreach ($cmd in Get-Command cmake.exe -CommandType Application -All -ErrorAction SilentlyContinue) {
        $paths += $cmd.Source
    }
    foreach ($path in ($paths | Select-Object -Unique)) {
        try {
            if ($path -ne $env:CMAKE_EXE -and !(Test-Path -LiteralPath $path -PathType Leaf)) { continue }
            return (Resolve-TrackCMake $path)
        } catch { Write-Host "Skipping $path - $($_.Exception.Message)" -ForegroundColor Yellow }
    }
    if (!$AllowDownload) { throw 'No suitable CMake. Run scripts/windows/Setup.cmd first, or pass -CMakePath.' }
    Write-Host 'No compatible CMake found. Using a project-local copy without changing the system PATH.'
    $portable = Install-TrackCMake $tools
    return (Resolve-TrackCMake $portable)
}

function Assert-TrackSdkArchitecture([string]$Prefix) {
    $cache = Join-Path (Split-Path -Parent $Prefix) 'CMakeCache.txt'
    if (!(Test-Path -LiteralPath $cache -PathType Leaf)) { return }
    $entry = Select-String -LiteralPath $cache -Pattern '^CMAKE_GENERATOR_PLATFORM:[^=]+=(x64|ARM64|Win32)(?:,.*)?$' | Select-Object -First 1
    if ($entry -and $entry.Matches[0].Groups[1].Value -ne $TrackArchitecture) {
        throw "The OBS SDK in $Prefix targets $($entry.Matches[0].Groups[1].Value). Select an OBS SDK for $TrackArchitecture."
    }
}

function Get-TrackBridgeHashes([string]$Root) {
    $files = @(
        'bridge/BUILD.windows.bazel'
        'bridge/track_mediapipe_tasks_bridge.cc'
        'include/track_mediapipe_bridge.h'
        'scripts/windows/bootstrap-mediapipe.ps1'
        '.deps/windows/track_mediapipe.dll'
        '.deps/windows/opencv_world3410.dll'
    )
    foreach ($file in $files) {
        $sha = (Get-FileHash -LiteralPath (Join-Path $Root $file) -Algorithm SHA256).Hash
        "$sha  $file"
    }
}

function Assert-TrackBridgeCache([string]$Root) {
    $stamp = Join-Path $Root '.deps/windows/bridge.sha256'
    if (!(Test-Path -LiteralPath $stamp -PathType Leaf)) {
        throw 'Bridge cache missing. Run scripts/windows/Build.cmd first.'
    }
    if ((Get-Content -LiteralPath $stamp -Raw).Trim() -ne ((Get-TrackBridgeHashes $Root) -join [Environment]::NewLine)) {
        throw 'Bridge files or inputs changed. Run scripts/windows/Rebuild.cmd without -PluginOnly.'
    }
}

function Assert-TrackOpenCv {
    $base = 'C:\opencv\build'
    $header = Join-Path $base 'include\opencv2\core\version.hpp'
    $lib = Join-Path $base 'x64\vc15\lib\opencv_world3410.lib'
    $dll = Join-Path $base 'x64\vc15\bin\opencv_world3410.dll'
    foreach ($file in $header,$lib,$dll) {
        if (!(Test-Path -LiteralPath $file -PathType Leaf)) {
            throw "Extract OpenCV 3.4.10 to C:\opencv. Missing: $file"
        }
    }
    $version = Get-Content -LiteralPath $header -Raw
    foreach ($part in 'MAJOR\s+3','MINOR\s+4','REVISION\s+10') {
        if ($version -notmatch ("(?m)^\s*#\s*define\s+CV_VERSION_" + $part + '\b')) {
            throw "Expected OpenCV 3.4.10 headers under $base"
        }
    }
    Assert-TrackDll $dll
}

function Get-TrackBazel([string]$Root) {
    $file = Join-Path $Root '.deps/tools/bazel.exe'
    if (Test-Path -LiteralPath $file -PathType Leaf) { return $file }
    $bazelisk = Get-Command bazelisk.exe -ErrorAction SilentlyContinue
    if ($bazelisk) { return $bazelisk.Source }
    $bazel = Get-Command bazel.exe -ErrorAction SilentlyContinue
    if ($bazel -and ((& $bazel.Source --version) -match 'bazel 7\.4\.1\b')) { return $bazel.Source }
    $folder = Split-Path -Parent $file
    $null = [IO.Directory]::CreateDirectory($folder)
    $tmp = Join-Path $folder ([guid]::NewGuid().ToString('N') + '.download')
    try {
        $url = 'https://releases.bazel.build/7.4.1/release/bazel-7.4.1-windows-x86_64.exe'
        Write-Host 'Downloading Bazel 7.4.1 x64...'
        Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $tmp
        $expected = '4a76eddf6c5115e1d93355fd11db5ac2fc20e58f197f5d65d3f21da92aa0925b'
        if ((Get-FileHash -LiteralPath $tmp -Algorithm SHA256).Hash -ne $expected) {
            throw 'Bazel download failed the SHA-256 check.'
        }
        [IO.File]::Move($tmp, $file)
    } finally { [IO.File]::Delete($tmp) }
    return $file
}
