## Requirements

- A Linux-based operating system (tested on Ubuntu and Fedora);
- [OBS Studio 30](https://github.com/obsproject/obs-studio/releases/tag/30.0.0);
- Required libraries are installed by running `setup.sh`.

To install a prebuilt package, follow the separate instructions for [DEB](INSTALL-DEB.md) or [RPM](INSTALL-RPM.md).

## Build

Open Terminal and navigate to the source directory. Install the dependencies and start the build:

```bash
cd /path/to/obs-track
TRACK_JOBS=2 bash scripts/linux/setup.sh
TRACK_JOBS=2 TRACK_CHECK_GPU=1 bash scripts/linux/build.sh
```

- `setup.sh` downloads the dependencies and the model, then builds OpenCV.
- `build.sh` builds the plugin, runs the tests, and checks frame processing. The initial build may take several tens of minutes.
- `TRACK_JOBS` specifies the number of parallel build jobs.

Once the build completes successfully, the plugin archive will be available in `stage/`.

### Installation and Uninstallation

Close OBS Studio and run the following command from the project directory:

```bash
python3 scripts/linux/install.py
```

The script detects the system’s package format and invokes `APT` or `DNF`.

To update, close OBS Studio and repeat the installation using the new package.

To uninstall, close OBS Studio and run:

```bash
python3 scripts/linux/uninstall.py
```

## Rebuilding After Changes

A standard rebuild uses the existing dependency cache:

```bash
TRACK_JOBS=2 TRACK_CHECK_GPU=1 bash scripts/linux/rebuild.sh
```

If only files in `src/` have changed, you can skip building the MediaPipe bridge:

```bash
TRACK_JOBS=2 TRACK_CHECK_GPU=1 bash scripts/linux/rebuild.sh --plugin-only
```
After changing the OpenCV build options, run `setup.sh` again using the same OBS Studio and cache paths, then start the build. If you have moved the project directory, repeat the setup process as well.

After rebuilding, close OBS Studio and run `install.sh`.

## Packaging

**DEB** for Ubuntu:

```bash
python3 scripts/linux/package.py --format deb --revision 1
```

**RPM** for Fedora:

```bash
sudo dnf install rpm-build redhat-rpm-config binutils python3 tar gzip
python3 scripts/linux/package.py --format rpm --revision 1
```

The distribution archive will be available in `dist/`. It contains the installer, an uninstall command, instructions, and the plugin package. For the next release, specify a new version number.