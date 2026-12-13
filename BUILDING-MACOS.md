## Requirements

- macOS 13 or later on `arm64` or `x86_64`;
- [OBS Studio 30](https://github.com/obsproject/obs-studio/releases/tag/30.0.0);
- Command Line Tools for Xcode, CMake 3.28 or later, Ninja, and Python 3.12.

## Build

1. Install OBS Studio at `/Applications/OBS.app`.

2. Install the dependencies and wait for the installation to complete:

```bash
xcode-select --install
brew install cmake ninja python@3.12
```

3. Open Terminal and navigate to the source directory.
On Apple silicon, run Terminal without Rosetta.

```bash
cd /path/to/obs-track
export DEVELOPER_DIR=/Library/Developer/CommandLineTools

TRACK_JOBS=2 ./scripts/macos/Setup.command --bazel-root "$PWD/.deps/bazel"
TRACK_JOBS=2 ./scripts/macos/Build.command --check-gpu
```

- `Setup.command` downloads the dependencies and the model, then builds OpenCV.
- `Build.command` builds the plugin, runs the tests, and checks frame processing. The initial build may take several tens of minutes.
- `TRACK_JOBS` specifies the number of parallel build jobs.

If OBS Studio is installed in a different location, specify its path during setup:

```bash
TRACK_JOBS=2 ./scripts/macos/Setup.command \
  --obs "/path/to/OBS.app" \
  --bazel-root "$PWD/.deps/bazel"
```

4. Once the build completes successfully, the plugin archive will be available in `stage`.

## Installation and Uninstallation

For a prebuilt release, choose the ZIP matching your OBS architecture (`arm64` or `x86_64`). Quit OBS with **⌘Q**, extract the entire release, and run `scripts/macos/Install.command` from the extracted directory.

If you built from source, close OBS Studio and run the following command from the project directory:

```bash
./scripts/macos/Install.command
```

To update, close OBS Studio and repeat the installation using the new package.

To uninstall, close OBS Studio and run:

```bash
./scripts/macos/Uninstall.command
```

## Rebuilding After Changes

A standard rebuild uses the existing dependency cache:

```bash
TRACK_JOBS=2 ./scripts/macos/Rebuild.command --check-gpu
```

If only files in `src/` have changed, you can skip building the MediaPipe bridge:

```bash
TRACK_JOBS=2 ./scripts/macos/Rebuild.command --plugin-only --check-gpu
```

After changing the OpenCV build options, run `Setup.command` again using the same OBS Studio and cache paths, then start the build. If you have moved the project directory, repeat the setup process as well.

After rebuilding, close OBS Studio and run `Install.command`.

## Packaging

Package a completed build for the current Mac architecture:

```bash
./scripts/macos/Package.command --architecture native --format dmg --revision 1
```

The compressed, read-only image and its SHA-256 checksum are written to `dist/`:

```text
obs-track-filter-1_macos-arm64.dmg
obs-track-filter-1_macos-arm64.dmg.sha256
```

Upload both files to the GitHub release. Users mount the image, quit OBS Studio,
and open `scripts/Install.command` inside it. Installation instructions are
included as `INSTALL.txt`. This plugin is not installed by dragging it into
Applications.

Use `--format zip` for a ZIP archive (the default), or `--format both` to create
ZIP and DMG distributions in one run. All formats include the plugin ZIP, its
checksum, install and uninstall scripts, and license files.

`--architecture native` packages the current Mac architecture. You can also
specify `arm64`, `x86_64`, or `all` (the default). Each selected architecture
must have a completed build in `stage/`; packaging does not compile the plugin
or create a universal binary. Use a new revision number for each distribution.

For a signed and notarized DMG:

```bash
./scripts/macos/Package.command --architecture native --format dmg --revision 1 \
  --identity "Developer ID Application: NAME (TEAMID)" \
  --notary-profile "PROFILE"
```

The signing certificate and `notarytool` profile must be configured in advance.
The script signs the plugin, submits its ZIP for notarization, creates and signs
the DMG, submits the DMG, and staples and validates its notarization ticket.
Without these options, the plugin retains its ad hoc signature; the disk image
is not signed or notarized. A failure aborts packaging before publishing the
new distribution files.
