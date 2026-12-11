## Requirements

- Windows 10 or later with Developer Mode enabled
- [OBS Studio 30](https://github.com/obsproject/obs-studio/releases/tag/30.0.0) for x64 and [OBS Studio 31.1.0](https://github.com/obsproject/obs-studio/releases/tag/31.1.0) for ARM64
- Visual Studio 2026 with the **Desktop development with C++** workload, MSVC build tools for x64 and ARM64, Git, and the Windows SDK
- [Python 3.12](https://www.python.org/downloads/release/python-3120/), [OpenCV 3.4.10](https://github.com/opencv/opencv/releases/tag/3.4.10), and [Bazel 7.4.1](https://github.com/bazelbuild/bazel/releases/tag/7.4.1).

## Preparation

Extract OpenCV. In the `\opencv\x64\vc15` directory, verify that `\bin\opencv_world3410.dll` and `\lib\opencv_world3410.lib` are present. The build also requires the header files from `.\build\include`.
Place the project source files in the `dev\` directory.

## Build

Open PowerShell as an administrator and navigate to the source directory. Install the dependencies and start the build:

```powershell
cd \path\to\dev\obs-track
.\scripts\windows\Setup.cmd
.\scripts\windows\Build.cmd
```

- `Setup.cmd` downloads the dependencies and the model, then builds OpenCV.
- `Build.cmd` builds the plugin, runs the tests, and checks frame processing. The initial build may take several tens of minutes.

If the OBS SDK has already been built, specify its directory during setup:

```powershell
.\scripts\windows\Setup.cmd -ObsCMakePrefixPath "C:\dev\obs-studio-30.0.0\build_x64\libobs"
```

If CMake is installed in a different directory, specify its full path during setup:

```powershell
.\scripts\windows\Setup.cmd -CMakePath "C:\Program Files\CMake\bin\cmake.exe"
```

Once the build completes successfully, the plugin directory and its archive will be available in `stage\`.

## Installation and Uninstallation

Close OBS Studio and run the following command from the project directory:

```powershell
.\scripts\windows\Install.cmd
```

To update, close OBS Studio and repeat the installation using the new package.

To uninstall, close OBS Studio and run:

```bash
.\scripts\windows\Uninstall.cmd
```

## Rebuilding After Changes

A standard rebuild uses the existing dependency cache:

```powershell
.\scripts\windows\Rebuild.cmd
```

If only files in `src/` have changed, you can skip building the MediaPipe bridge:

```powershell
.\scripts\windows\Rebuild.cmd -PluginOnly
```

After changing the OpenCV build options, run `Setup.cmd` again using the same OBS Studio and cache paths, then start the build. If you have moved the project directory, repeat the setup process as well.

After rebuilding, close OBS Studio and run `Install.cmd`.

## Packaging

After building, run:

```powershell
.\scripts\windows\Package.cmd -Revision 1
```

The distribution archive will be available in `dist\`. It contains installation and uninstallation commands, supporting files, and the plugin archive. For the next release, specify a new version number.