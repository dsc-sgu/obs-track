function Get-TrackVerifiedFile([string]$Path, [string]$Uri, [string]$Sha256) {
    if (Test-Path -LiteralPath $Path -PathType Leaf) {
        if ((Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash -eq $Sha256) { return }
        throw "SHA-256 mismatch in $Path. Remove that cached file and retry."
    }
    $parent = Split-Path -Parent $Path
    $null = [IO.Directory]::CreateDirectory($parent)
    $tmp = Join-Path $parent ([guid]::NewGuid().ToString('N') + '.download')
    try {
        $ProgressPreference = 'SilentlyContinue'
        Invoke-WebRequest -UseBasicParsing -Uri $Uri -OutFile $tmp -ErrorAction Stop
        if ((Get-FileHash -LiteralPath $tmp -Algorithm SHA256).Hash -ne $Sha256) {
            throw "SHA-256 mismatch for $Uri"
        }
        try { [IO.File]::Move($tmp,$Path) }
        catch {
            if (![IO.File]::Exists($Path) -or (Get-FileHash -LiteralPath $Path).Hash -ne $Sha256) { throw }
        }
    } finally { [IO.File]::Delete($tmp) }
}

function Initialize-TrackArmRuntime([string]$Root) {
    $dir = Join-Path $Root '.deps/windows-arm64'
    $wheel = Join-Path $dir 'mediapipe-0.10.35-py3-none-win_arm64.whl'
    $dll = Join-Path $dir 'libmediapipe.dll'
    $hash = '60fdd90bd2228b880361ec29b3608aea82000d991b5e5a7186843e3229bce1c2'
    if (![IO.File]::Exists($dll) -or (Get-FileHash -LiteralPath $dll).Hash -ne $hash) {
        Get-TrackVerifiedFile $wheel 'https://files.pythonhosted.org/packages/07/b3/5c7fa594c731e8dafab9f1a46ab6cef670fa62dbbfb6248cc70e42ec6fc5/mediapipe-0.10.35-py3-none-win_arm64.whl' '46255326a6213118aaa518a7aa25e35f93337e82677960cc2a945f117bff8444'
        $tmp = New-TrackTempDirectory $dir
        try {
            $archive = [IO.Compression.ZipFile]::OpenRead($wheel)
            $out = Join-Path $tmp 'libmediapipe.dll'
            try {
                $entry = $archive.GetEntry('mediapipe/tasks/c/libmediapipe.dll')
                [IO.Compression.ZipFileExtensions]::ExtractToFile($entry,$out)
            } finally { $archive.Dispose() }
            if ((Get-FileHash -LiteralPath $out).Hash -ne $hash) { throw 'Unexpected MediaPipe ARM64 runtime.' }
            Assert-TrackDll $out
            Publish-TrackFile $out $dll
        } finally { Remove-Item -LiteralPath $tmp -Recurse -Force }
    }
    Assert-TrackDll $dll
    $model = Join-Path $Root '.deps/models/pose_landmarker_lite.task'
    Get-TrackVerifiedFile $model 'https://storage.googleapis.com/mediapipe-models/pose_landmarker/pose_landmarker_lite/float16/1/pose_landmarker_lite.task' '59929e1d1ee95287735ddd833b19cf4ac46d29bc7afddbbf6753c459690d574a'
    Assert-TrackModel $model
}

function Get-TrackQtHost([string]$ObsSource) {
    if ($env:QT_HOST_PATH) { return (Resolve-Path -LiteralPath $env:QT_HOST_PATH).Path }
    $spec = (Get-Content -LiteralPath (Join-Path $ObsSource 'buildspec.json') -Raw | ConvertFrom-Json).dependencies.qt6
    $version = $spec.version
    $key = 'windows-x64'
    $deps = Join-Path $ObsSource '.deps'
    $folder = Join-Path $deps "obs-deps-qt6-$version-x64"
    if (Test-Path -LiteralPath (Join-Path $folder 'bin/moc.exe') -PathType Leaf) { return $folder }
    $suffix = ''
    if ($spec.PSObject.Properties['revision'] -and $spec.revision.PSObject.Properties[$key]) {
        $suffix = '-v' + $spec.revision.$key
    }
    $name = "windows-deps-qt6-$version-x64$suffix.zip"
    $zip = Join-Path $deps $name
    Get-TrackVerifiedFile $zip "$($spec.baseUrl)/$version/$name" $spec.hashes.$key
    $work = New-TrackTempDirectory $deps
    try {
        [IO.Compression.ZipFile]::ExtractToDirectory($zip,$work)
        if (!(Test-Path -LiteralPath (Join-Path $work 'bin/moc.exe'))) { throw "Missing moc.exe in $name" }
        if ([IO.Directory]::Exists($folder)) { throw "Incomplete Qt host SDK: $folder. Restore it or set QT_HOST_PATH." }
        [IO.Directory]::Move($work,$folder)
    } finally { if ([IO.Directory]::Exists($work)) { Remove-Item -LiteralPath $work -Recurse -Force } }
    return $folder
}
