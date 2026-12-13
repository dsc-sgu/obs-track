import json
import os
import plistlib
import re
import shutil
import stat
import tempfile
import zipfile
from pathlib import Path

import common as c

OBS_RPATH = "@executable_path/../Frameworks"


def libraries(path):
    lines = c.run("otool", "-L", path, capture=True).splitlines()[1:]
    return [s.strip().split(" (compatibility version", 1)[0] for s in lines if s.strip()]


def rpaths(path):
    data = c.run("otool", "-l", path, capture=True)
    return re.findall(r"cmd LC_RPATH\s+cmdsize \d+\s+path (.*?) \(offset \d+\)", data)


def is_system(lib):
    return lib.startswith(("/usr/lib/", "/System/Library/"))


def edit(path, *args):
    c.run("install_name_tool", *args, path)


def check_deployment_target(path):
    commands = c.run("otool", "-arch", c.ARCH, "-l", path, capture=True)
    match = re.search(r"(?m)^\s*minos\s+([0-9.]+)", commands)
    if not match:
        match = re.search(r"cmd LC_VERSION_MIN_MACOSX\s+cmdsize \d+\s+version ([0-9.]+)", commands)
    c.check(match, f"Missing macOS deployment target in {path.name}")

    def numbers(value):
        return tuple((list(map(int, value.split("."))) + [0, 0, 0])[:3])

    c.check(
        numbers(match[1]) <= numbers(c.MIN_OS),
        f"{path.name} requires macOS {match[1]}. Rebuild it for macOS {c.MIN_OS}.",
    )


def relocate(bundle, obs):
    contents = bundle / "Contents"
    main, bridge, cv = [contents / f for f in c.CODES]
    frameworks = next(x for x in obs.parents if x.name == "Frameworks")
    obsrel = obs.relative_to(frameworks).as_posix()
    frontend = c.frontend_library(frameworks.parent.parent)
    frontdest = "@rpath/" + frontend.relative_to(frameworks).as_posix()
    obsdest = "@rpath/" + obsrel
    cvdest = "@loader_path/" + c.CV
    for binary in (main, bridge, cv):
        c.check_arch(binary)
        check_deployment_target(binary)
        binary.chmod(0o755)
        for rp in dict.fromkeys(rpaths(binary)):
            if binary != main or rp != OBS_RPATH:
                edit(binary, "-delete_rpath", rp)
        if binary == main and OBS_RPATH not in rpaths(main):
            edit(main, "-add_rpath", OBS_RPATH)
        if binary != main:
            edit(binary, "-id", "@rpath/" + binary.name)
        for dep in libraries(binary):
            if is_system(dep) or (binary != main and dep == "@rpath/" + binary.name):
                continue
            if binary == main and (
                "libobs.framework/" in dep or Path(dep).name.startswith("libobs.")
            ):
                new = obsdest
            elif binary == main and "obs-frontend-api" in Path(dep).name:
                new = frontdest
            elif binary == main and ("Qt" in Path(dep).name or re.search(r"Qt\w+\.framework/", dep)):
                match = re.search(r"(Qt\w+\.framework/.*)$", dep)
                candidate = frameworks / (match[1] if match else Path(dep).name)
                c.check(candidate.is_file(), f"Qt library not shipped with OBS: {dep}")
                c.check_arch(candidate)
                new = "@rpath/" + candidate.relative_to(frameworks).as_posix()
            elif binary == bridge and "libopencv_world" in Path(dep).name:
                new = cvdest
            else:
                raise RuntimeError(f"Unbundled dependency of {binary.name}: {dep}")
            if dep != new:
                edit(binary, "-change", dep, new)
    c.check(obsdest in libraries(main), "The module is not linked to the expected OBS framework.")
    c.check(
        cvdest in libraries(bridge),
        "OpenCV 4.10 is not linked from the private Frameworks directory.",
    )
    symbols = set(c.run("nm", "-gUj", bridge, capture=True).splitlines())
    needed = set((c.ROOT / "bridge/macos.exports").read_text().split())
    c.check(not (needed - symbols), f"Bridge exports missing: {sorted(needed - symbols)}")
    module_symbols = set(c.run("nm", "-gUj", main, capture=True).splitlines())
    for sym in ("_obs_module_load", "_obs_module_ver", "_obs_module_set_pointer"):
        c.check(
            sym in module_symbols,
            f"Missing OBS entry point {sym}.",
        )


def sign(bundle, identity="-"):
    opts = ["--force", "--sign", identity]
    if identity != "-":
        opts += ["--timestamp", "--options", "runtime"]
    for file in (
        bundle / "Contents/Frameworks" / c.CV,
        bundle / "Contents/Frameworks" / c.BRIDGE,
        bundle,
    ):
        c.run("codesign", *opts, file)
    c.run("codesign", "--verify", "--strict", "--deep", bundle)


def validate(bundle):
    base = bundle / "Contents"
    c.check(not bundle.is_symlink() and bundle.is_dir(), f"Missing or linked bundle: {bundle}")
    actual = set()
    for path in bundle.rglob("*"):
        c.check(not path.is_symlink(), f"Unexpected symbolic link: {path}")
        if path.is_file():
            c.check(path.stat().st_size > 0, f"Empty file: {path}")
            actual.add(path.relative_to(bundle).as_posix())
    expected = {"Contents/" + p for p in c.FILES}
    c.check(actual == expected, f"Unexpected or missing bundle files: {sorted(expected ^ actual)}")
    plist = plistlib.loads((base / "Info.plist").read_bytes())
    c.check(
        plist["CFBundleExecutable"] == c.NAME
        and plist["CFBundlePackageType"] == "BNDL"
        and plist["CFBundleShortVersionString"] == c.VERSION
        and plist["CFBundleIdentifier"] == "org.obs-tracking-person.obs-track-filter",
        "Invalid Info.plist",
    )
    for rel in c.CODES:
        path = base / rel
        c.check(os.access(path, os.X_OK), f"Not executable: {rel}")
        c.check_arch(path)
    bridge = base / "Frameworks" / c.BRIDGE
    c.check(
        any("/Metal.framework/" in lib for lib in libraries(bridge))
        and "_track_mp_metal_model_count" in c.run("nm", "-gUj", bridge, capture=True).split(),
        "Staged bridge has no Metal support. Run ./scripts/macos/Rebuild.command before packaging.",
    )
    c.verify_model(base / "Resources/mediapipe" / c.MODEL)
    c.run("codesign", "--verify", "--strict", "--deep", bundle)


def zip_tree(folder, dest):
    c.check(not folder.is_symlink(), "Refusing to package a symbolic link.")
    with zipfile.ZipFile(dest, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as z:
        for f in sorted(folder.rglob("*")):
            c.check(not f.is_symlink(), f"Symlink not allowed: {f}")
            if f.is_file():
                z.write(f, f.relative_to(folder.parent).as_posix())
    with zipfile.ZipFile(dest) as z:
        c.check(z.testzip() is None, "Damaged ZIP: " + str(dest))


def payload(bundle, dest):
    validate(bundle)
    archive = dest / c.PAYLOAD
    zip_tree(bundle, archive)
    with zipfile.ZipFile(archive) as z:
        c.check(
            set(z.namelist()) == {c.BUNDLE + "/Contents/" + f for f in c.FILES},
            "Unexpected ZIP contents.",
        )
        for item in z.infolist():
            c.check(
                stat.S_ISREG(item.external_attr >> 16), f"Invalid archive entry {item.filename}"
            )
    (dest / (c.PAYLOAD + ".sha256")).write_text(c.sha(archive) + "\n")
    return archive


def verify_stage():
    bundle = c.STAGE / c.BUNDLE
    validate(bundle)
    archive = c.STAGE / c.PAYLOAD
    c.check(
        c.sha(archive) == (c.STAGE / (c.PAYLOAD + ".sha256")).read_text().strip(),
        "Stage archive changed. Rebuild first.",
    )
    with zipfile.ZipFile(archive) as z:
        expected = {c.BUNDLE + "/Contents/" + f for f in c.FILES}
        c.check(
            len(z.namelist()) == len(expected) and set(z.namelist()) == expected,
            "Incomplete stage archive.",
        )
        for name in expected:
            c.check(z.read(name) == (c.STAGE / name).read_bytes(), f"Stale staged file: {name}")
    return bundle


def publish_stage(work):
    target = c.STAGE
    old = work.parent / "prev"
    c.check(not target.is_symlink(), f"Refusing a linked stage: {target}")
    if target.exists():
        c.check(
            target.is_dir() and (target / c.BUNDLE).is_dir(),
            f"Unexpected stage directory: {target}",
        )
        target.rename(old)
    try:
        work.rename(target)
    except BaseException:
        if old.exists() and not target.exists():
            old.rename(target)
        raise


def notarize(archive, profile):
    print("Submitting to Apple for notarization:", archive.name, flush=True)
    result = json.loads(c.run(
        "xcrun", "notarytool", "submit", archive,
        "--keychain-profile", profile, "--wait", "--output-format", "json",
        capture=True,
    ))
    c.check(result.get("status") == "Accepted", f"Apple notarization failed: {result}")
    print("Apple accepted submission", result.get("id", ""))


def disk_image(folder, output, identity=None, profile=None):
    c.run("hdiutil", "create", "-volname", "OBS Tracking Person",
          "-srcfolder", folder, "-fs", "HFS+", "-format", "UDZO", output)
    c.run("hdiutil", "verify", output)
    if identity and identity != "-":
        c.run("codesign", "--force", "--sign", identity, output)
        c.run("codesign", "--verify", "--strict", output)
    if profile:
        notarize(output, profile)
        c.run("xcrun", "stapler", "staple", output)
        c.run("xcrun", "stapler", "validate", output)


def release(revision, identity=None, profile=None, release_format="zip"):
    c.check(release_format in ("zip", "dmg", "both"), "Unknown release format.")
    if release_format in ("dmg", "both"):
        c.check(shutil.which("hdiutil"), "hdiutil is required to create a DMG on macOS.")
    c.check(re.fullmatch(r"[1-9][0-9]*", revision), "Revision must be a positive integer.")
    c.check(
        not profile or (identity and identity != "-"),
        "--notary-profile requires a Developer ID signing identity.",
    )
    staged = verify_stage()
    name = f"{c.NAME}-{revision}_macos-{c.ARCH}"
    out = c.ROOT / "dist"
    out.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=out) as temp_dir:
        tmp = Path(temp_dir)
        folder = tmp / name
        folder.mkdir()
        bundle = tmp / c.BUNDLE
        shutil.copytree(staged, bundle)
        if identity:
            sign(bundle, identity)
        archive = payload(bundle, folder)
        if profile:
            notarize(archive, profile)
        else:
            print("Test distribution. Apple notarization was not requested.")
        scripts = folder / "scripts"
        scripts.mkdir(exist_ok=True)
        for entry in ("Install.command", "Uninstall.command", "plugin.sh"):
            target = scripts / entry
            shutil.copy2(c.ROOT / "scripts/macos" / entry, target)
            if entry.endswith(".command"):
                target.chmod(target.stat().st_mode | 0o111)
        release_licenses = folder / "licenses"
        release_licenses.mkdir()
        for entry in c.LICENSES:
            shutil.copy2(bundle / "Contents/Resources/licenses" / entry, release_licenses / entry)
        (folder / "INSTALL.txt").write_text(
            "OBS Tracking Person — macOS\n\n"
            "Quit OBS Studio (Command-Q), then open scripts/Install.command.\n"
            "For a DMG, run it directly from the mounted image.\n"
            "For a ZIP, extract the entire archive before installing.\n"
            "Keep the scripts, plugin ZIP and .sha256 file together.\n\n"
            "The plugin is installed for the current user in:\n"
            "~/Library/Application Support/obs-studio/plugins/obs-track-filter.plugin\n\n"
            "To uninstall, quit OBS and run scripts/Uninstall.command.\n",
            encoding="utf-8",
        )
        expected = {
            c.PAYLOAD, c.PAYLOAD + ".sha256", "INSTALL.txt",
            "scripts/Install.command", "scripts/Uninstall.command", "scripts/plugin.sh",
            *("licenses/" + entry for entry in c.LICENSES),
        }
        c.check({p.relative_to(folder).as_posix() for p in folder.rglob("*") if p.is_file()}
                == expected, "Unexpected release contents.")
        for entry in ("scripts/Install.command", "scripts/Uninstall.command"):
            c.check((folder / entry).stat().st_mode & 0o111, "Lost executable permissions.")
        results = []
        if release_format in ("zip", "both"):
            result = tmp / (name + ".zip")
            zip_tree(folder, result)
            with zipfile.ZipFile(result) as z:
                c.check(set(z.namelist()) == {name + "/" + entry for entry in expected},
                        "Unexpected release contents.")
                for entry in ("scripts/Install.command", "scripts/Uninstall.command"):
                    c.check((z.getinfo(name + "/" + entry).external_attr >> 16) & 0o111,
                            "Lost executable permissions.")
            results.append(result)
        if release_format in ("dmg", "both"):
            result = tmp / (name + ".dmg")
            disk_image(folder, result, identity, profile)
            results.append(result)
        for result in results:
            dest = out / result.name
            os.replace(result, dest)
            digest = c.sha(dest)
            c.atomic_write(out / (dest.name + ".sha256"), f"{digest}  {dest.name}\n")
            print("Release:", dest, "\nSHA-256:", digest)
