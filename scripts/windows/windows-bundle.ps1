param([ValidateSet('x64','arm64')][string]$TrackArchitecture = 'x64')
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

$TrackName = 'obs-track-filter'
$TrackArchitecture = $TrackArchitecture.ToLowerInvariant()
$TrackArchName = if ($TrackArchitecture -eq 'x64') { 'x86_64' } else { $TrackArchitecture }
$TrackZipName = "$TrackName-$TrackArchName.zip"
function Get-TrackStage([ValidateSet('x64','arm64')][string]$Architecture) {
    return "stage/windows-$($Architecture.ToLowerInvariant())"
}
$TrackStage = Get-TrackStage $TrackArchitecture
$TrackSettings = if ($TrackArchitecture -eq 'arm64') { '.deps/windows-arm64-settings.json' } else { '.deps/windows-settings.json' }
$TrackFiles = @(
    'bin/64bit/obs-track-filter.dll'
    'bin/64bit/track_mediapipe.dll'
    'data/effects/track_crop.effect'
    'data/locale/en-US.ini'
    'data/locale/ru-RU.ini'
    'data/mediapipe/pose_landmarker_lite.task'
    'data/licenses/Tracking-Person.txt'
    'data/licenses/README.md'
    'data/licenses/MediaPipe.txt'
    'data/licenses/SIMDe.txt'
)

if ($TrackArchitecture -eq 'arm64') {
    $TrackFiles += 'bin/64bit/libmediapipe.dll'
} else {
    $TrackFiles += 'bin/64bit/opencv_world3410.dll','data/licenses/OpenCV.txt','data/licenses/zlib.txt'
}

function Read-TrackMachine([IO.Stream]$Stream, [switch]$Dll) {
    $reader = [IO.BinaryReader]::new($Stream)
    try {
        $dos = $reader.ReadBytes(64)
        if ($dos.Length -ne 64 -or [BitConverter]::ToUInt16($dos,0) -ne 0x5a4d) { throw 'Invalid DOS header' }
        $offset = [BitConverter]::ToInt32($dos,60)
        if ($offset -lt 64) { throw 'Invalid PE offset' }
        $skip = $offset - 64
        while ($skip -gt 0) {
            $part = $reader.ReadBytes([Math]::Min(8192,$skip))
            if (!$part.Length) { throw 'Truncated PE header' }
            $skip -= $part.Length
        }
        if ($reader.ReadUInt32() -ne 0x4550) { throw 'Invalid PE signature' }
        $machine = $reader.ReadUInt16()
        $null = $reader.ReadBytes(16)
        $flags = $reader.ReadUInt16()
        if (($Dll -and !($flags -band 0x2000)) -or $reader.ReadUInt16() -ne 0x20b) {
            throw 'Expected a 64-bit PE image'
        }
        switch ($machine) {
            0x8664 { return 'x64' }
            0xaa64 { return 'arm64' }
            default { throw ('Unsupported PE machine 0x{0:X4}' -f $machine) }
        }
    } finally { $reader.Dispose() }
}

function Get-TrackPayloadArchitecture([string]$Archive) {
    $zip = [IO.Compression.ZipFile]::OpenRead($Archive)
    try {
        $entry = $zip.GetEntry("$TrackName/bin/64bit/obs-track-filter.dll")
        if (!$entry -or $entry.Length -gt 512MB) { throw "Invalid plugin module in $Archive" }
        Read-TrackMachine $entry.Open() -Dll
    } finally { $zip.Dispose() }
}

function Get-TrackWindowsArchitecture {
    $native = Get-ItemPropertyValue -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Environment' -Name PROCESSOR_ARCHITECTURE -ErrorAction SilentlyContinue
    if (!$native) { $native = $env:PROCESSOR_ARCHITEW6432 }
    if (!$native) { $native = $env:PROCESSOR_ARCHITECTURE }
    if ($native -eq 'ARM64') { return 'arm64' }
    if ($native -eq 'AMD64') { return 'x64' }
    throw "Unsupported Windows architecture: $native"
}

function Get-TrackObsExecutables([string]$ObsExecutable) {
    if ($ObsExecutable) {
        Get-Item -LiteralPath $ObsExecutable -ErrorAction Stop
        return
    }
    $dirs = @()
    $reg = Get-Item -LiteralPath 'HKLM:\SOFTWARE\OBS Studio' -ErrorAction SilentlyContinue
    if ($reg -and $reg.GetValue('')) { $dirs += $reg.GetValue('') }
    if ($env:ProgramW6432) { $dirs += Join-Path $env:ProgramW6432 'obs-studio' }
    if ($env:ProgramFiles) { $dirs += Join-Path $env:ProgramFiles 'obs-studio' }
    foreach ($dir in ($dirs | Select-Object -Unique)) {
        Get-Item -LiteralPath (Join-Path $dir 'bin/64bit/obs64.exe') -ErrorAction SilentlyContinue
    }
}

function Assert-TrackObsTarget([string]$ObsExecutable) {
    if ($TrackArchitecture -eq 'arm64' -and (Get-TrackWindowsArchitecture) -ne 'arm64') {
        throw 'This payload requires Windows on Arm and ARM64 OBS.'
    }
    foreach ($exe in (Get-TrackObsExecutables $ObsExecutable)) {
        $actual = Read-TrackMachine ([IO.File]::OpenRead($exe.FullName))
        if ($actual -ne $TrackArchitecture) {
            throw "OBS at $($exe.FullName) is $actual. Select the $actual plugin, or pass -ObsExecutable for another OBS installation."
        }
    }
}

function New-TrackTempDirectory([string]$Parent) {
    $path = Join-Path $Parent ('.track-' + [guid]::NewGuid().ToString('N'))
    return [IO.Directory]::CreateDirectory($path).FullName
}

function Assert-TrackDll([string]$Path) {
    $actual = Read-TrackMachine ([IO.File]::OpenRead($Path)) -Dll
    if ($actual -ne $TrackArchitecture) { throw "Expected a $TrackArchitecture DLL, found $actual in $Path" }
    if ([IO.Path]::GetFileName($Path) -eq 'opencv_world3410.dll') {
        $info = [Diagnostics.FileVersionInfo]::GetVersionInfo($Path)
        if ($info.FileVersion -and ($info.FileMajorPart -ne 3 -or
                $info.FileMinorPart -ne 4 -or $info.FileBuildPart -ne 10)) {
            throw "Expected OpenCV 3.4.10 x64, found $($info.FileVersion) in $Path"
        }
    }
}

function Assert-TrackModel([string]$Path) {
    $task = [IO.Compression.ZipFile]::OpenRead($Path)
    try {
        foreach ($name in 'pose_detector.tflite','pose_landmarks_detector.tflite') {
            $entry = $task.GetEntry($name)
            if (!$entry -or $entry.Length -lt 8) { throw "Missing $name in $Path" }
            $reader = [IO.BinaryReader]::new($entry.Open())
            try {
                $bytes = $reader.ReadBytes(8)
                if ([Text.Encoding]::ASCII.GetString($bytes,4,4) -ne 'TFL3') {
                    throw "Invalid model: $name"
                }
            } finally { $reader.Dispose() }
        }
    } finally { $task.Dispose() }
}

function Assert-TrackBundle([string]$Bundle) {
    foreach ($rel in $TrackFiles) {
        $path = Join-Path $Bundle $rel
        if (![IO.File]::Exists($path) -or [IO.FileInfo]::new($path).Length -eq 0) {
            throw "Missing or empty plugin file: $path"
        }
        if ($rel.EndsWith('.dll')) { Assert-TrackDll $path }
        if ($rel.EndsWith('.task')) { Assert-TrackModel $path }
    }
}

function New-TrackZip([string]$Bundle, [string]$Archive) {
    Assert-TrackBundle $Bundle
    $zip = [IO.Compression.ZipFile]::Open($Archive, [IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($rel in $TrackFiles) {
            $null = [IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
                $zip, (Join-Path $Bundle $rel), "$TrackName/$rel", [IO.Compression.CompressionLevel]::Optimal)
        }
    } finally { $zip.Dispose() }
}

function Expand-TrackZip([string]$Archive, [string]$Work) {
    $bundle = Join-Path $Work $TrackName
    if (Test-Path -LiteralPath $bundle) { throw "Expected a clean extraction directory: $Work" }
    $zip = [IO.Compression.ZipFile]::OpenRead($Archive)
    try {
        $files = @{}
        foreach ($entry in $zip.Entries) {
            $name = $entry.FullName.Replace('\','/')
            if ($name.EndsWith('/') -and $entry.Length -eq 0) { continue }
            if ($files.ContainsKey($name)) { throw "Duplicate ZIP entry: $name" }
            $files[$name] = $entry
        }
        if ($files.Count -ne $TrackFiles.Count) { throw "Unexpected file list in $Archive" }
        foreach ($rel in $TrackFiles) {
            $entry = $files["$TrackName/$rel"]
            if (!$entry -or $entry.Length -le 0 -or $entry.Length -gt 512MB) {
                throw "Missing or invalid ZIP entry: $TrackName/$rel"
            }
            $file = Join-Path $bundle $rel
            $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($file))
            [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $file, $false)
        }
    } finally { $zip.Dispose() }
    Assert-TrackBundle $bundle
    return $bundle
}

function Assert-PlainDirectory([string]$Path) {
    if (Test-Path -LiteralPath $Path) {
        $item = Get-Item -LiteralPath $Path -Force
        if (!$item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Expected a regular directory: $Path"
        }
    }
}

function Assert-PlainTree([string]$Path) {
    Assert-PlainDirectory $Path
    foreach ($child in Get-ChildItem -LiteralPath $Path -Force) {
        if ($child.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            throw "Cannot replace or remove a linked path: $($child.FullName)"
        }
        if ($child.PSIsContainer) { Assert-PlainTree $child.FullName }
    }
}

function Publish-TrackFolder([string]$NewBundle, [string]$Parent, [string]$StageZip) {
    $destination = Join-Path $Parent $TrackName
    $previous = Join-Path $Parent ('.previous-' + [guid]::NewGuid().ToString('N'))
    $existed = Test-Path -LiteralPath $destination
    if ($existed) {
        Assert-PlainTree $destination
        [IO.Directory]::Move($destination, $previous)
    }
    $published = $false
    try {
        [IO.Directory]::Move($NewBundle, $destination)
        $published = $true
        if ($StageZip) { Publish-TrackFile $StageZip (Join-Path $Parent $TrackZipName) }
    } catch {
        if ($published) { [IO.Directory]::Move($destination, $NewBundle) }
        if ($existed) {
            Write-Verbose "Restoring previous installation from $previous"
            [IO.Directory]::Move($previous, $destination)
        }
        throw
    }
    if ($existed) { Remove-Item -LiteralPath $previous -Recurse -Force }
}

function Publish-TrackFile([string]$Source, [string]$Destination) {
    if ([IO.File]::Exists($Destination)) {
        [IO.File]::Replace($Source, $Destination, ($Source + '.bak'))
    } else {
        [IO.File]::Move($Source, $Destination)
    }
}

function Install-TrackArchive([string]$Archive, [string]$Parent) {
    Assert-PlainDirectory $Parent
    $work = New-TrackTempDirectory $Parent
    try {
        $bundle = Expand-TrackZip $Archive $work
        Publish-TrackFolder $bundle $Parent
    } finally { Remove-Item -LiteralPath $work -Recurse -Force }
    Write-Host "Installed: $(Join-Path $Parent $TrackName)"
}

function Remove-TrackFolder([string]$Parent) {
    Assert-PlainDirectory $Parent
    $target = Join-Path $Parent $TrackName
    if (!(Test-Path -LiteralPath $target)) {
        Write-Host "Plugin already absent: $target"
        return
    }
    Assert-PlainTree $target
    Remove-Item -LiteralPath $target -Recurse -Force
    Write-Host "Removed: $target"
}

function Invoke-TrackDeployment {
    param([string]$Script, [string]$Archive, [string]$ObsExecutable, [switch]$Uninstall, [switch]$NoElevation)
    if ($env:OS -ne 'Windows_NT') { throw 'Use this installer on Windows.' }
    if (Get-Process -Name obs64,obs32 -ErrorAction SilentlyContinue) {
        throw 'Close OBS Studio and retry.'
    }
    if (!$Uninstall) { Assert-TrackObsTarget $ObsExecutable }
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $admin = [Security.Principal.WindowsPrincipal]::new($id).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator)
    if (!$admin -and !$NoElevation) {
        $exe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $params = '-NoLogo -NoProfile -ExecutionPolicy Bypass -File "' + $Script + '" -NoElevation'
        if (!$Uninstall) { $params += ' -Archive "' + $Archive + '"' }
        if ($ObsExecutable) { $params += ' -ObsExecutable "' + $ObsExecutable + '"' }
        $process = Start-Process -FilePath $exe -ArgumentList $params -Verb RunAs -Wait -PassThru
        if ($process.ExitCode -ne 0) { throw "Installer failed (exit code $($process.ExitCode))." }
        return
    }
    $common = [Environment]::GetFolderPath([Environment+SpecialFolder]::CommonApplicationData)
    if (!$common) { throw 'Windows did not return the ProgramData directory.' }
    $obs = Join-Path $common 'obs-studio'
    $parent = Join-Path $obs 'plugins'
    $mutex = [Threading.Mutex]::new($false, 'Global\OBS.TrackPerson.Deployment')
    $locked = $false
    try {
        try { $locked = $mutex.WaitOne(0) }
        catch [Threading.AbandonedMutexException] { $locked = $true }
        if (!$locked) { throw 'Another install or uninstall is in progress.' }
        Assert-PlainDirectory $obs
        if ($Uninstall) { Remove-TrackFolder $parent }
        else { Install-TrackArchive $Archive $parent }
    } finally {
        if ($locked) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}
