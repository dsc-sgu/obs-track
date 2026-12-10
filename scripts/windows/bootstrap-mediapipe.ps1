[CmdletBinding()]
param(
    [string]$MediaPipeVersion = "v0.10.35",
    [string]$BazelPath,
    [string]$PythonPath,
    [string]$OpenCvRuntimeDll = $env:TRACK_OPENCV_RUNTIME_DLL,
    [string]$BazelOutputRoot = "C:\dev\bazel",
    [switch]$ForceClone,
    [switch]$ForceModelDownload,
    [switch]$CleanBazel,
    [switch]$SkipBuild
)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version 2.0

function Invoke-NativeCapture {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [Parameter(Mandatory = $true)][string[]]$Arguments
    )

    # Windows PowerShell 5.1 converts any native stderr output into a
    # NativeCommandError when ErrorActionPreference is Stop. Bazelisk writes
    # normal status messages such as "Extracting Bazel installation..." to
    # stderr, so success must be determined by the process exit code instead.
    $PreviousErrorActionPreference = $ErrorActionPreference
    $HasNativePreference = Test-Path Variable:PSNativeCommandUseErrorActionPreference
    if ($HasNativePreference) {
        $PreviousNativePreference = $PSNativeCommandUseErrorActionPreference
    }

    try {
        $ErrorActionPreference = "Continue"
        if ($HasNativePreference) {
            $PSNativeCommandUseErrorActionPreference = $false
        }

        $Output = @(& $FilePath @Arguments 2>&1)
        $ExitCode = $LASTEXITCODE

        return [PSCustomObject]@{
            Output = $Output
            ExitCode = $ExitCode
        }
    }
    finally {
        $ErrorActionPreference = $PreviousErrorActionPreference
        if ($HasNativePreference) {
            $PSNativeCommandUseErrorActionPreference = $PreviousNativePreference
        }
    }
}

function Invoke-BootstrapCommand {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [Parameter(Mandatory = $true)][string[]]$Arguments,
        [string]$WorkingDirectory,
        [string]$LogPath
    )

    if ($WorkingDirectory) { Push-Location $WorkingDirectory }
    try {
        Write-Host "> $FilePath $($Arguments -join ' ')" -ForegroundColor DarkGray

        if ($LogPath) {
            $LogDirectory = Split-Path -Parent $LogPath
            if ($LogDirectory) {
                New-Item -ItemType Directory -Force -Path $LogDirectory | Out-Null
            }
            if (Test-Path $LogPath) { Remove-Item -Force $LogPath }
        }

        $Result = Invoke-NativeCapture -FilePath $FilePath -Arguments $Arguments
        $ExitCode = $Result.ExitCode

        if ($LogPath) {
            $Result.Output | Tee-Object -FilePath $LogPath | ForEach-Object { Write-Host $_ }
        }
        else {
            $Result.Output | ForEach-Object { Write-Host $_ }
        }

        if ($ExitCode -ne 0) {
            if ($LogPath -and (Test-Path $LogPath)) {
                Write-Host ""
                Write-Host "Последние строки журнала Bazel:" -ForegroundColor Yellow
                Get-Content -Path $LogPath -Tail 120 | ForEach-Object { Write-Host $_ }
                Write-Host ""
                Write-Host "Полный журнал: $LogPath" -ForegroundColor Yellow
            }
            throw "Command failed with exit code ${ExitCode}: $FilePath"
        }
    }
    finally {
        if ($WorkingDirectory) { Pop-Location }
    }
}

function Get-NativeVersionText {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [Parameter(Mandatory = $true)][string[]]$Arguments
    )

    $Result = Invoke-NativeCapture -FilePath $FilePath -Arguments $Arguments
    if ($Result.ExitCode -ne 0) {
        return $null
    }
    return (($Result.Output | Out-String).Trim())
}


function Add-UniquePythonCandidate {
    param(
        [Parameter(Mandatory = $true)]$Candidates,
        [string]$CandidatePath
    )

    if ([string]::IsNullOrWhiteSpace($CandidatePath)) { return }

    $CandidatePath = $CandidatePath.Trim().Trim('"')
    if (Test-Path -LiteralPath $CandidatePath -PathType Container) {
        $CandidatePath = Join-Path $CandidatePath "python.exe"
    }
    if (-not (Test-Path -LiteralPath $CandidatePath -PathType Leaf)) { return }

    try {
        $Resolved = (Resolve-Path -LiteralPath $CandidatePath -ErrorAction Stop).Path
        $Resolved = [System.IO.Path]::GetFullPath($Resolved)
    }
    catch {
        return
    }

    if (-not $Candidates.Contains($Resolved)) {
        $Candidates.Add($Resolved)
    }
}

function Resolve-PythonRuntime {
    param([string]$RequestedPath)

    # Use a temporary .py file instead of `python -c`. Windows PowerShell 5.1
    # and different launcher builds do not quote multiline/native arguments in
    # exactly the same way, which made a valid Python runtime look unusable.
    $ProbeScriptPath = Join-Path ([System.IO.Path]::GetTempPath()) (
        "trackobs-python-probe-" + [guid]::NewGuid().ToString("N") + ".py"
    )
    $ProbeScript = @'
import json
import site
import struct
import sys

site_packages = ""
try:
    candidates = site.getsitepackages()
    if candidates:
        site_packages = candidates[0]
except Exception:
    pass

print(json.dumps({
    "executable": sys.executable,
    "version": f"{sys.version_info.major}.{sys.version_info.minor}",
    "bits": struct.calcsize("P") * 8,
    "site_packages": site_packages,
}))
'@
    $Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($ProbeScriptPath, $ProbeScript, $Utf8NoBom)

    $CandidatePaths = New-Object 'System.Collections.Generic.List[string]'
    $Diagnostics = New-Object 'System.Collections.Generic.List[string]'

    try {
        if ($RequestedPath) {
            Add-UniquePythonCandidate -Candidates $CandidatePaths -CandidatePath $RequestedPath
            if ($CandidatePaths.Count -eq 0) {
                $Diagnostics.Add("Explicit PythonPath does not point to an existing python.exe: $RequestedPath")
            }
        }
        else {
            $PyLauncher = Get-Command py.exe -ErrorAction SilentlyContinue
            if (-not $PyLauncher) { $PyLauncher = Get-Command py -ErrorAction SilentlyContinue }

            if ($PyLauncher) {
                # Ask the launcher to run a file, not a quoted `-c` fragment.
                foreach ($Version in @("3.12", "3.11", "3.10", "3.9")) {
                    foreach ($Selector in @("-V:$Version", "-$Version")) {
                        $PathResult = Invoke-NativeCapture -FilePath $PyLauncher.Source -Arguments @(
                            $Selector,
                            $ProbeScriptPath
                        )
                        if ($PathResult.ExitCode -eq 0) {
                            $JsonLine = $PathResult.Output |
                                ForEach-Object { $_.ToString().Trim() } |
                                Where-Object { $_ -match '^\{.*\}$' } |
                                Select-Object -Last 1
                            if ($JsonLine) {
                                try {
                                    $LauncherInfo = $JsonLine | ConvertFrom-Json
                                    Add-UniquePythonCandidate -Candidates $CandidatePaths -CandidatePath $LauncherInfo.executable
                                }
                                catch {
                                    $Diagnostics.Add("py ${Selector} returned invalid probe data: $JsonLine")
                                }
                            }
                            else {
                                $Diagnostics.Add("py ${Selector} returned no Python probe data.")
                            }
                        }
                        else {
                            $ShortOutput = (($PathResult.Output | Out-String).Trim())
                            if ($ShortOutput) {
                                $Diagnostics.Add("py ${Selector}: $ShortOutput")
                            }
                        }
                    }
                }

                # Parse launcher listings as another discovery route.
                foreach ($ListArgument in @("-0p", "--list-paths")) {
                    $ListResult = Invoke-NativeCapture -FilePath $PyLauncher.Source -Arguments @($ListArgument)
                    if ($ListResult.ExitCode -eq 0) {
                        foreach ($LineObject in $ListResult.Output) {
                            $Line = $LineObject.ToString().Trim()
                            $Match = [regex]::Match($Line, '(?i)(?<path>[A-Z]:\\.*?python(?:[0-9.]*)?\.exe)\s*$')
                            if ($Match.Success) {
                                Add-UniquePythonCandidate -Candidates $CandidatePaths -CandidatePath $Match.Groups['path'].Value
                            }
                        }
                    }
                }
            }
            else {
                $Diagnostics.Add("Python Launcher (py.exe) was not found in PATH.")
            }

            $PythonCommand = Get-Command python.exe -ErrorAction SilentlyContinue
            if (-not $PythonCommand) { $PythonCommand = Get-Command python -ErrorAction SilentlyContinue }
            if ($PythonCommand) {
                Add-UniquePythonCandidate -Candidates $CandidatePaths -CandidatePath $PythonCommand.Source
            }

            # Standard python.org per-user and all-users installation locations.
            $SearchRoots = @(
                (Join-Path $env:LOCALAPPDATA "Programs\Python"),
                (Join-Path $env:ProgramFiles "Python"),
                "C:\Python312",
                "C:\Python311",
                "C:\Python310",
                "C:\Python39"
            )
            foreach ($Root in $SearchRoots) {
                if (-not $Root -or -not (Test-Path -LiteralPath $Root)) { continue }
                if (Test-Path -LiteralPath $Root -PathType Leaf) {
                    Add-UniquePythonCandidate -Candidates $CandidatePaths -CandidatePath $Root
                    continue
                }
                Get-ChildItem -LiteralPath $Root -Filter "python.exe" -File -Recurse -ErrorAction SilentlyContinue |
                    ForEach-Object {
                        Add-UniquePythonCandidate -Candidates $CandidatePaths -CandidatePath $_.FullName
                    }
            }
        }

        foreach ($Executable in $CandidatePaths) {
            $Result = Invoke-NativeCapture -FilePath $Executable -Arguments @($ProbeScriptPath)
            if ($Result.ExitCode -ne 0) {
                $ProbeOutput = (($Result.Output | Out-String).Trim())
                $Diagnostics.Add("$Executable could not run the validation probe: $ProbeOutput")
                continue
            }

            $JsonLine = $Result.Output |
                ForEach-Object { $_.ToString().Trim() } |
                Where-Object { $_ -match '^\{.*\}$' } |
                Select-Object -Last 1
            if (-not $JsonLine) {
                $Diagnostics.Add("$Executable returned no JSON validation result.")
                continue
            }

            try {
                $Info = $JsonLine | ConvertFrom-Json
            }
            catch {
                $Diagnostics.Add("$Executable returned invalid JSON: $JsonLine")
                continue
            }

            if ($Info.version -notin @("3.9", "3.10", "3.11", "3.12")) {
                $Diagnostics.Add("$Executable is Python $($Info.version); supported versions are 3.9 through 3.12.")
                continue
            }
            if ([int]$Info.bits -ne 64) {
                $Diagnostics.Add("$Executable is $($Info.bits)-bit; a 64-bit interpreter is required.")
                continue
            }

            $SelectionMethod = "automatic discovery"
            if ($RequestedPath) { $SelectionMethod = "-PythonPath" }

            return [PSCustomObject]@{
                Executable = [System.IO.Path]::GetFullPath($Executable)
                Version = [string]$Info.version
                Bits = [int]$Info.bits
                SitePackages = [string]$Info.site_packages
                SelectedBy = $SelectionMethod
            }
        }

        if ($Diagnostics.Count -gt 0) {
            Write-Host "Python discovery diagnostics:" -ForegroundColor Yellow
            $Diagnostics | Select-Object -Unique | ForEach-Object {
                Write-Host "  - $_" -ForegroundColor Yellow
            }
        }
        elseif ($CandidatePaths.Count -eq 0) {
            Write-Host "Python discovery found no executable candidates." -ForegroundColor Yellow
        }

        return $null
    }
    finally {
        Remove-Item -LiteralPath $ProbeScriptPath -Force -ErrorAction SilentlyContinue
    }
}

function Set-MediaPipePythonVersion {
    param(
        [Parameter(Mandatory = $true)][string]$WorkspacePath,
        [Parameter(Mandatory = $true)][string]$PythonVersion
    )

    if (-not (Test-Path $WorkspacePath)) {
        throw "MediaPipe WORKSPACE was not found: $WorkspacePath"
    }

    $WorkspaceText = [System.IO.File]::ReadAllText($WorkspacePath)
    $SystemPattern = 'default_python_version\s*=\s*"system"'
    $SelectedPattern = 'default_python_version\s*=\s*"' + [regex]::Escape($PythonVersion) + '"'

    if ([regex]::IsMatch($WorkspaceText, $SystemPattern)) {
        $PatchedText = [regex]::Replace(
            $WorkspaceText,
            $SystemPattern,
            'default_python_version = "' + $PythonVersion + '"',
            1
        )
        $Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
        [System.IO.File]::WriteAllText($WorkspacePath, $PatchedText, $Utf8NoBom)
        Write-Host "MediaPipe WORKSPACE Python: system -> $PythonVersion" -ForegroundColor Green
        return
    }

    if ([regex]::IsMatch($WorkspaceText, $SelectedPattern)) {
        Write-Host "MediaPipe WORKSPACE already selects Python $PythonVersion"
        return
    }

    throw @"
Could not locate default_python_version = "system" in:
  $WorkspacePath
The MediaPipe checkout layout may have changed. Re-run with -ForceClone or inspect WORKSPACE manually.
"@
}


function Patch-MediaPipeGpuServiceConstInit {
    param(
        [Parameter(Mandatory = $true)][string]$MediaPipeRoot
    )

    $HeaderPath = Join-Path $MediaPipeRoot "mediapipe\gpu\gpu_service.h"
    $SourcePath = Join-Path $MediaPipeRoot "mediapipe\gpu\gpu_service.cc"

    if (-not (Test-Path -LiteralPath $HeaderPath -PathType Leaf)) {
        throw "MediaPipe GPU service header was not found: $HeaderPath"
    }
    if (-not (Test-Path -LiteralPath $SourcePath -PathType Leaf)) {
        throw "MediaPipe GPU service source was not found: $SourcePath"
    }

    $HeaderText = [System.IO.File]::ReadAllText($HeaderPath)
    $SourceText = [System.IO.File]::ReadAllText($SourcePath)

    $ConstInitDeclaration = '(?m)^\s*ABSL_CONST_INIT\s+extern\s+const\s+GraphService<GpuResources>\s+kGpuService\s*;'
    $ConstInitDefinition = '(?m)^\s*ABSL_CONST_INIT\s+const\s+GraphService<GpuResources>\s+kGpuService\s*\('
    $PlainDefinition = '(?m)^(?<indent>\s*)const\s+GraphService<GpuResources>\s+kGpuService\s*\('

    if (-not [regex]::IsMatch($HeaderText, $ConstInitDeclaration)) {
        if ([regex]::IsMatch($SourceText, $ConstInitDefinition)) {
            Write-Host "MediaPipe GPU service constinit: source is already consistent"
            return
        }

        throw @"
The expected ABSL_CONST_INIT declaration was not found in:
  $HeaderPath
The MediaPipe source layout may have changed. Re-run with -ForceClone or inspect gpu_service.h manually.
"@
    }

    if ([regex]::IsMatch($SourceText, $ConstInitDefinition)) {
        Write-Host "MediaPipe GPU service constinit: already patched"
        return
    }

    if (-not [regex]::IsMatch($SourceText, $PlainDefinition)) {
        throw @"
The expected kGpuService definition was not found in:
  $SourcePath
The MediaPipe source layout may have changed. Re-run with -ForceClone or inspect gpu_service.cc manually.
"@
    }

    $PatchedText = [regex]::Replace(
        $SourceText,
        $PlainDefinition,
        '${indent}ABSL_CONST_INIT const GraphService<GpuResources> kGpuService(',
        1
    )

    $Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($SourcePath, $PatchedText, $Utf8NoBom)
    Write-Host "MediaPipe GPU service constinit: patched gpu_service.cc" -ForegroundColor Green
}

function Patch-MediaPipeApi3SubgraphFriend {
    param(
        [Parameter(Mandatory = $true)][string]$MediaPipeRoot
    )

    $GraphPath = Join-Path $MediaPipeRoot "mediapipe\framework\api3\graph.h"
    if (-not (Test-Path -LiteralPath $GraphPath -PathType Leaf)) {
        throw "MediaPipe API3 graph header was not found: $GraphPath"
    }

    $GraphText = [System.IO.File]::ReadAllText($GraphPath)
    $InvalidPattern = '(?ms)^\s*// To access `builder_` to initialize ports and options\.\r?\n\s*template <typename NodeT>\r?\n\s*friend class SubgraphContext;\r?\n'

    if ([regex]::IsMatch($GraphText, $InvalidPattern)) {
        $GraphText = [regex]::Replace($GraphText, $InvalidPattern, '', 1)
        $Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
        [System.IO.File]::WriteAllText($GraphPath, $GraphText, $Utf8NoBom)
        Write-Host "MediaPipe API3 SubgraphContext friend: patched graph.h" -ForegroundColor Green
    }
    elseif ($GraphText -match 'template\s*<typename\s+NodeT>\s*\r?\n\s*friend\s+class\s+SubgraphContext') {
        throw "The invalid SubgraphContext friend declaration exists in an unexpected format: $GraphPath"
    }
    else {
        Write-Host "MediaPipe API3 SubgraphContext friend: already patched"
    }
}
function Patch-MediaPipeApi3VisitorTemplates {
    param(
        [Parameter(Mandatory = $true)][string]$MediaPipeRoot
    )

    $CalculatorContextPath = Join-Path $MediaPipeRoot "mediapipe\framework\api3\calculator_context.h"
    if (-not (Test-Path -LiteralPath $CalculatorContextPath -PathType Leaf)) {
        throw "MediaPipe API3 calculator context header was not found: $CalculatorContextPath"
    }

    $CalculatorContextText = [System.IO.File]::ReadAllText($CalculatorContextPath)
    $InvalidPattern = '(?ms)template\s*<\s*typename\s+T\s*,\s*typename\s+U\s*,\s*typename\.\.\.\s+Rest\s*,\s*int&\.\.\.\s+DoNotSpecify\s*,\s*typename\s+F\s*>'
    $PatchedText = 'template <typename T, typename U, typename... Rest, typename F>'
    $InvalidMatches = [regex]::Matches($CalculatorContextText, $InvalidPattern)

    if ($InvalidMatches.Count -eq 2) {
        $CalculatorContextText = [regex]::Replace(
            $CalculatorContextText,
            $InvalidPattern,
            $PatchedText
        )
        $Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
        [System.IO.File]::WriteAllText(
            $CalculatorContextPath,
            $CalculatorContextText,
            $Utf8NoBom
        )
        Write-Host "MediaPipe API3 visitor templates: patched calculator_context.h" -ForegroundColor Green
    }
    elseif ($InvalidMatches.Count -eq 0) {
        $PatchedCount = [regex]::Matches(
            $CalculatorContextText,
            '(?m)^[ \t]*template <typename T, typename U, typename\.\.\. Rest, typename F>[ \t]*\r?$'
        ).Count
        if ($PatchedCount -ge 2) {
            Write-Host "MediaPipe API3 visitor templates: already patched"
        }
        else {
            throw "The API3 recursive visitor templates are not in a recognized original or patched form: $CalculatorContextPath"
        }
    }
    else {
        throw "Expected exactly two API3 recursive visitor templates, but found $($InvalidMatches.Count): $CalculatorContextPath"
    }

    $VerificationText = [System.IO.File]::ReadAllText($CalculatorContextPath)
    if ([regex]::IsMatch($VerificationText, $InvalidPattern)) {
        throw "MediaPipe API3 visitor template verification failed."
    }
}
function Initialize-Python3Shim {
    param(
        [Parameter(Mandatory = $true)]$PythonRuntime,
        [Parameter(Mandatory = $true)][string]$ShimDirectory
    )

    New-Item -ItemType Directory -Force -Path $ShimDirectory | Out-Null

    $ShimPath = Join-Path $ShimDirectory "python3.exe"
    if (Test-Path $ShimPath) {
        Remove-Item -Force $ShimPath
    }

    # TensorFlow's python_repository rule invokes the literal command
    # "python3 --version" on Windows. The python.org installer normally ships
    # python.exe only, while WindowsApps may expose a non-working python3.exe
    # Store alias. A project-local executable named python3.exe keeps the
    # build isolated from global PATH and does not modify the Python install.
    $CreatedAsHardLink = $false
    try {
        New-Item -ItemType HardLink -Path $ShimPath -Target $PythonRuntime.Executable -ErrorAction Stop | Out-Null
        $CreatedAsHardLink = $true
    }
    catch {
        Copy-Item -Force $PythonRuntime.Executable $ShimPath
    }

    $PythonDirectory = Split-Path -Parent $PythonRuntime.Executable
    $PythonScriptsDirectory = Join-Path $PythonDirectory "Scripts"
    $PathParts = @($ShimDirectory, $PythonDirectory)
    if (Test-Path $PythonScriptsDirectory) {
        $PathParts += $PythonScriptsDirectory
    }
    $env:PATH = (($PathParts + @($env:PATH)) -join ";")

    $Probe = Invoke-NativeCapture -FilePath $ShimPath -Arguments @("--version")
    if ($Probe.ExitCode -ne 0) {
        $ProbeText = (($Probe.Output | Out-String).Trim())
        throw "The project-local python3.exe shim could not start the selected Python. $ProbeText"
    }

    $ProbeText = (($Probe.Output | Out-String).Trim())
    return [PSCustomObject]@{
        Directory = $ShimDirectory
        Executable = $ShimPath
        VersionText = $ProbeText
        CreatedAsHardLink = $CreatedAsHardLink
    }
}

if ($env:OS -ne "Windows_NT") {
    throw "This bootstrap script must be run on 64-bit Windows."
}

$ProjectRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
. (Join-Path $PSScriptRoot 'windows-bundle.ps1')
. (Join-Path $PSScriptRoot 'windows-tools.ps1')
$DepsRoot = Join-Path $ProjectRoot ".deps"
$MediaPipeRoot = Join-Path $DepsRoot "mediapipe"
$BridgeInjection = Join-Path $MediaPipeRoot "track_obs_bridge"
$ModelRoot = Join-Path $DepsRoot "models"
$WindowsOutput = Join-Path $DepsRoot "windows"
$ModelPath = Join-Path $ModelRoot "pose_landmarker_lite.task"
$ModelUrl = "https://storage.googleapis.com/mediapipe-models/pose_landmarker/pose_landmarker_lite/float16/1/pose_landmarker_lite.task"

New-Item -ItemType Directory -Force -Path $DepsRoot, $ModelRoot, $WindowsOutput | Out-Null

$Git = Get-Command git.exe -ErrorAction SilentlyContinue
if (-not $Git) { $Git = Get-Command git -ErrorAction SilentlyContinue }
if (-not $Git) {
    throw "Git for Windows was not found. Install it and reopen the terminal."
}

if (!$SkipBuild) {
    Assert-TrackOpenCv
    if (!$BazelPath) { $BazelPath = Get-TrackBazel $ProjectRoot }
    $Bazel = Get-Item -LiteralPath $BazelPath -ErrorAction Stop
    $BazelExecutable = $Bazel.FullName
    $UsingBazelisk = $Bazel.Name -match '^bazelisk(?:\.exe)?$'
}

$PythonRuntime = Resolve-PythonRuntime -RequestedPath $PythonPath
if (-not $PythonRuntime -and -not $SkipBuild) {
    throw @"
A usable 64-bit Python installation was not found.
The launcher tag -V:3.12 does not need a -64 suffix; architecture is checked by running python.exe.
MediaPipe $MediaPipeVersion provides dependency locks for Python 3.9 through 3.12; Python 3.12 x64 is recommended.
Review the Python discovery diagnostics above, or pass the interpreter explicitly:
  .\scripts\windows\bootstrap-mediapipe.ps1 -PythonPath C:\Python312\python.exe
"@
}

$VsWhere = Join-Path ${env:ProgramFiles(x86)} "Microsoft Visual Studio\Installer\vswhere.exe"
if (-not (Test-Path $VsWhere)) {
    throw "vswhere.exe was not found. Install Visual Studio 2026 with Desktop development with C++."
}

$VsPath = (& $VsWhere -latest -products * -version "[18.0,19.0)" `
    -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 `
    -property installationPath | Select-Object -First 1)
if ($VsPath) { $VsPath = $VsPath.Trim() }
if (-not $VsPath) {
    throw "A Visual Studio installation with MSVC x64/x86 tools was not found."
}

$VcRoot = Join-Path $VsPath "VC"
$MsvcRoot = Join-Path $VcRoot "Tools\MSVC"
$VcVersion = Get-ChildItem -Path $MsvcRoot -Directory | Sort-Object {
    try { [version]$_.Name } catch { [version]"0.0" }
} -Descending | Select-Object -First 1
if (-not $VcVersion) {
    throw "MSVC toolset directory was not found under $MsvcRoot."
}

$WindowsSdkLib = Join-Path ${env:ProgramFiles(x86)} "Windows Kits\10\Lib"
$SdkVersion = Get-ChildItem -Path $WindowsSdkLib -Directory | Where-Object {
    $_.Name -match '^10\.'
} | Sort-Object {
    try { [version]$_.Name } catch { [version]"0.0" }
} -Descending | Select-Object -First 1
if (-not $SdkVersion) {
    throw "Windows 10/11 SDK was not found under $WindowsSdkLib."
}

$env:BAZEL_VS = $VsPath
$env:BAZEL_VC = $VcRoot
$env:BAZEL_VC_FULL_VERSION = $VcVersion.Name
$env:BAZEL_WINSDK_FULL_VERSION = $SdkVersion.Name

$Python3Shim = $null
if ($PythonRuntime) {
    $env:PYTHON_BIN_PATH = $PythonRuntime.Executable
    $env:HERMETIC_PYTHON_VERSION = $PythonRuntime.Version
    $env:TF_PYTHON_VERSION = $PythonRuntime.Version

    if ($PythonRuntime.SitePackages) {
        $env:PYTHON_LIB_PATH = $PythonRuntime.SitePackages
    }

    $PythonShimDirectory = Join-Path $DepsRoot "python-shim"
    $Python3Shim = Initialize-Python3Shim -PythonRuntime $PythonRuntime -ShimDirectory $PythonShimDirectory
}

$GitBashCandidates = @(
    (Join-Path $env:ProgramFiles "Git\bin\bash.exe"),
    (Join-Path ${env:ProgramFiles(x86)} "Git\bin\bash.exe")
)
foreach ($Candidate in $GitBashCandidates) {
    if (Test-Path $Candidate) {
        $env:BAZEL_SH = $Candidate
        break
    }
}

Write-Host "Visual Studio: $VsPath"
Write-Host "MSVC toolset:  $($VcVersion.Name)"
Write-Host "Windows SDK:   $($SdkVersion.Name)"
if ($PythonRuntime) {
    Write-Host "Python:         $($PythonRuntime.Executable)"
    Write-Host "Python version: $($PythonRuntime.Version)"
Write-Host "Python bits:    $($PythonRuntime.Bits)"
    Write-Host "Python source:  $($PythonRuntime.SelectedBy)"
}
if ($Python3Shim) {
    Write-Host "python3 shim:   $($Python3Shim.Executable)"
    Write-Host "python3 probe:  $($Python3Shim.VersionText)"
}

if ($ForceClone -and (Test-Path $MediaPipeRoot)) {
    $savedCheckout = Join-Path $DepsRoot ('mediapipe-backup-' + [guid]::NewGuid().ToString('N'))
    [IO.Directory]::Move($MediaPipeRoot, $savedCheckout)
    Write-Host "Previous checkout saved in $savedCheckout"
}

if (-not (Test-Path (Join-Path $MediaPipeRoot ".git"))) {
    Invoke-BootstrapCommand -FilePath $Git.Source -Arguments @(
        "clone", "--depth", "1", "--branch", $MediaPipeVersion,
        "https://github.com/google-ai-edge/mediapipe.git", $MediaPipeRoot
    )
}
else {
    $tagCommit = Get-NativeVersionText -FilePath $Git.Source -Arguments @(
        "-C", $MediaPipeRoot, "rev-parse", "--verify", "refs/tags/$MediaPipeVersion^{commit}"
    )
    $head = Get-NativeVersionText -FilePath $Git.Source -Arguments @("-C",$MediaPipeRoot,"rev-parse","HEAD")
    if (!$tagCommit -or $tagCommit -ne $head) {
        throw "Expected $MediaPipeVersion in $MediaPipeRoot. Move that checkout aside and run the build again."
    }
    Write-Host "Reusing MediaPipe $MediaPipeVersion at $head"
}

$CheckedOutCommit = Get-NativeVersionText -FilePath $Git.Source -Arguments @(
    "-C", $MediaPipeRoot, "rev-parse", "HEAD"
)
if (-not $CheckedOutCommit) {
    throw "Could not determine the MediaPipe checkout commit."
}
Write-Host "MediaPipe commit: $CheckedOutCommit"

if ($PythonRuntime) {
    $MediaPipeWorkspace = Join-Path $MediaPipeRoot "WORKSPACE"
    Set-MediaPipePythonVersion -WorkspacePath $MediaPipeWorkspace -PythonVersion $PythonRuntime.Version
}

# MediaPipe v0.10.35 declares kGpuService with ABSL_CONST_INIT in the
# header but defines it without the same specifier. MSVC 14.50 diagnoses
# this as C2475. Keep declaration and definition consistent before Bazel
# starts compiling the Windows CPU/stub GPU service target.
Patch-MediaPipeGpuServiceConstInit -MediaPipeRoot $MediaPipeRoot
Patch-MediaPipeApi3SubgraphFriend -MediaPipeRoot $MediaPipeRoot
Patch-MediaPipeApi3VisitorTemplates -MediaPipeRoot $MediaPipeRoot

if (-not $SkipBuild) {
    $RequiredBazelVersionPath = Join-Path $MediaPipeRoot ".bazelversion"
    $RequiredBazelVersion = $null
    if (Test-Path $RequiredBazelVersionPath) {
        $RequiredBazelVersion = (Get-Content $RequiredBazelVersionPath -Raw).Trim()
        Write-Host "MediaPipe Bazel version: $RequiredBazelVersion"
    }

    if ($UsingBazelisk -and $RequiredBazelVersion) { $env:USE_BAZEL_VERSION = $RequiredBazelVersion }
    $DetectedBazelVersion = Get-NativeVersionText -FilePath $BazelExecutable -Arguments @("--version")
    if ($DetectedBazelVersion) {
        Write-Host "Selected Bazel: $BazelExecutable"
        Write-Host "Bazel reports:  $DetectedBazelVersion"
    }

    if (-not $RequiredBazelVersion) {
        throw "The selected MediaPipe checkout has no .bazelversion file. Use -ForceClone to restore the exact $MediaPipeVersion checkout."
    }

    if ($UsingBazelisk) {
        Write-Host "Bazelisk will use Bazel $RequiredBazelVersion"
    }
    elseif ($DetectedBazelVersion) {
        $VersionMatch = [regex]::Match($DetectedBazelVersion, '(\d+\.\d+\.\d+)')
        if (-not $VersionMatch.Success) {
            throw "Could not parse the selected Bazel version: $DetectedBazelVersion"
        }
        if ($VersionMatch.Groups[1].Value -ne $RequiredBazelVersion) {
            throw @"
The selected plain Bazel version is $($VersionMatch.Groups[1].Value), but MediaPipe $MediaPipeVersion requires Bazel $RequiredBazelVersion.
The latest Bazel is not compatible with this MediaPipe checkout.
Use Bazelisk or pass Bazel $RequiredBazelVersion explicitly:
  .\scripts\windows\bootstrap-mediapipe.ps1 -BazelPath C:\plugins\bazelisk.exe -ForceClone -CleanBazel
"@
        }
    }
    else {
        throw "Could not determine the selected Bazel version."
    }
}

New-Item -ItemType Directory -Force -Path $BridgeInjection | Out-Null
Copy-Item -Force (Join-Path $ProjectRoot "bridge\track_mediapipe_tasks_bridge.cc") $BridgeInjection
Copy-Item -Force (Join-Path $ProjectRoot "include\track_mediapipe_bridge.h") $BridgeInjection
Copy-Item -Force (Join-Path $ProjectRoot "bridge\BUILD.windows.bazel") (Join-Path $BridgeInjection "BUILD.bazel")

$modelHash = '59929e1d1ee95287735ddd833b19cf4ac46d29bc7afddbbf6753c459690d574a'
if ($ForceModelDownload -or !(Test-Path -LiteralPath $ModelPath -PathType Leaf)) {
    $temp = New-TrackTempDirectory $ModelRoot
    try {
        $download = Join-Path $temp 'pose_landmarker_lite.task'
        Invoke-WebRequest -Uri $ModelUrl -OutFile $download -UseBasicParsing
        if ((Get-FileHash -LiteralPath $download -Algorithm SHA256).Hash -ne $modelHash) {
            throw 'Invalid Pose Landmarker Lite download.'
        }
        Assert-TrackModel $download
        Publish-TrackFile $download $ModelPath
    } finally { Remove-Item -LiteralPath $temp -Force -Recurse }
}
Assert-TrackModel $ModelPath

if ($SkipBuild) {
    Write-Host "MediaPipe source and model are prepared. Bridge build was skipped."
    return
}

New-Item -ItemType Directory -Force -Path $BazelOutputRoot | Out-Null
Write-Host "Bazel output root: $BazelOutputRoot"
$BuildLog = Join-Path $ProjectRoot "logs\mediapipe-bazel-build.log"

if ($CleanBazel) {
    Write-Host "Cleaning Bazel state under $BazelOutputRoot ..."
    Invoke-BootstrapCommand -FilePath $BazelExecutable -Arguments @(
        "--output_user_root=$BazelOutputRoot",
        "clean", "--expunge"
    ) -WorkingDirectory $MediaPipeRoot
}

$BazelPythonPath = $env:PYTHON_BIN_PATH.Replace("\", "/")
$BazelPythonLibPath = if ($env:PYTHON_LIB_PATH) { $env:PYTHON_LIB_PATH.Replace("\", "/") } else { "" }
$BazelRepositoryPath = $env:PATH

$BuildArguments = @(
    "--output_user_root=$BazelOutputRoot",
    "build",
    "--noenable_bzlmod",
    "-c", "opt",
    "--config=windows",
    "--enable_runfiles=no",
    "--verbose_failures",
    # Some transitive C dependencies (notably pthreadpool) pass GCC's
    # -std=c11, which MSVC ignores. Apply the native MSVC C11 switch to all
    # target and exec-configuration C compilations. MSVC 14.50 still gates
    # C11 <stdatomic.h> behind the experimental c11atomics switch.
    "--conlyopt=/std:c11",
    "--host_conlyopt=/std:c11",
    "--conlyopt=/experimental:c11atomics",
    "--host_conlyopt=/experimental:c11atomics",
    # MediaPipe status_macros.h uses variadic macro expansion and __VA_OPT__.
    # MSVC's traditional preprocessor can leave internal macro names such as
    # MP_STATUS_MACROS_IMPL_REM unexpanded. Enable the conforming preprocessor
    # and the native C++20 language mode for target and exec C++ compilations.
    "--cxxopt=/std:c++20",
    "--host_cxxopt=/std:c++20",
    "--cxxopt=/Zc:preprocessor",
    "--host_cxxopt=/Zc:preprocessor",
    "--repo_env=BAZEL_VS=$($env:BAZEL_VS)",
    "--repo_env=BAZEL_VC=$($env:BAZEL_VC)",
    "--repo_env=BAZEL_VC_FULL_VERSION=$($env:BAZEL_VC_FULL_VERSION)",
    "--repo_env=BAZEL_WINSDK_FULL_VERSION=$($env:BAZEL_WINSDK_FULL_VERSION)",
    "--repo_env=HERMETIC_PYTHON_VERSION=$($env:HERMETIC_PYTHON_VERSION)",
    "--repo_env=TF_PYTHON_VERSION=$($env:TF_PYTHON_VERSION)",
    "--repo_env=PYTHON_BIN_PATH=$BazelPythonPath",
    "--action_env=PYTHON_BIN_PATH=$BazelPythonPath",
    "--repo_env=PATH=$BazelRepositoryPath",
    "--action_env=PATH=$BazelRepositoryPath"
)
if ($BazelPythonLibPath) {
    $BuildArguments += "--repo_env=PYTHON_LIB_PATH=$BazelPythonLibPath"
    $BuildArguments += "--action_env=PYTHON_LIB_PATH=$BazelPythonLibPath"
}
if ($env:BAZEL_SH) {
    $BuildArguments += "--action_env=BAZEL_SH=$($env:BAZEL_SH)"
}
if (-not $Python3Shim -or -not (Test-Path $Python3Shim.Executable)) {
    throw "python3.exe shim is missing before the Bazel repository phase."
}

$BridgeTarget = "//track_obs_bridge:track_mediapipe.dll"
Write-Host "Bazel target:    $BridgeTarget"
Write-Host "MSVC C mode:     /std:c11 + /experimental:c11atomics"
Write-Host "MSVC C++ mode:   /std:c++20 + /Zc:preprocessor (target and host C++ sources)"
$BuildArguments += $BridgeTarget

Invoke-BootstrapCommand -FilePath $BazelExecutable -Arguments $BuildArguments `
    -WorkingDirectory $MediaPipeRoot -LogPath $BuildLog

$ExpectedDll = Join-Path $MediaPipeRoot "bazel-bin\track_obs_bridge\track_mediapipe.dll"
if (-not $ExpectedDll -or -not (Test-Path $ExpectedDll)) {
    throw "Bazel reported success, but track_mediapipe.dll was not found under bazel-bin."
}

$OutputDll = Join-Path $WindowsOutput "track_mediapipe.dll"
Copy-Item -Force $ExpectedDll $OutputDll

if (!$OpenCvRuntimeDll) { $OpenCvRuntimeDll = 'C:\opencv\build\x64\vc15\bin\opencv_world3410.dll' }
if ([IO.Path]::GetFileName($OpenCvRuntimeDll) -ne 'opencv_world3410.dll') {
    throw 'Expected opencv_world3410.dll (OpenCV 3.4.10 x64).'
}
$OutputOpenCvRuntime = Join-Path $WindowsOutput 'opencv_world3410.dll'
Assert-TrackDll $OpenCvRuntimeDll
if ((Resolve-Path -LiteralPath $OpenCvRuntimeDll).Path -ne $OutputOpenCvRuntime) {
    Copy-Item -Force -LiteralPath $OpenCvRuntimeDll -Destination $OutputOpenCvRuntime
}
Assert-TrackDll $OutputDll
Get-TrackBridgeHashes $ProjectRoot | Set-Content -LiteralPath (Join-Path $WindowsOutput 'bridge.sha256') -Encoding ASCII

$PdbCandidate = [System.IO.Path]::ChangeExtension($ExpectedDll, ".pdb")
if (Test-Path $PdbCandidate) {
    Copy-Item -Force $PdbCandidate (Join-Path $WindowsOutput "track_mediapipe.pdb")
}

Write-Host ""
Write-Host "MediaPipe bridge is ready:" -ForegroundColor Green
Write-Host "  $OutputDll"
Write-Host "OpenCV runtime:"
Write-Host "  $OutputOpenCvRuntime"
Write-Host "Pose model:"
Write-Host "  $ModelPath"
Write-Host ""
