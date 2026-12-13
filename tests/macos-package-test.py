"""Packaging checks; macOS image/notary commands are simulated, not executed."""

import contextlib
import io
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts/macos"))
import bundle
import common as c


class PackageTest(unittest.TestCase):
    def setUp(self):
        stack = self.stack = contextlib.ExitStack()
        self.addCleanup(stack.close)
        root = Path(stack.enter_context(tempfile.TemporaryDirectory()))
        shutil.copytree(c.ROOT / "scripts/macos", root / "scripts/macos")
        stage = root / "stage" / c.ARCH
        stage.mkdir(parents=True)
        for name, value in (("ROOT", root), ("STAGE", stage)):
            stack.enter_context(patch.object(c, name, value))
        # Use fixture contents in place of Mach-O binaries and the model.
        # Real archive composition and stage consistency checks still run.
        stack.enter_context(patch.object(bundle, "validate"))
        for entry in c.FILES:
            file = stage / c.BUNDLE / "Contents" / entry
            file.parent.mkdir(parents=True, exist_ok=True)
            file.write_bytes(b"fixture")
        bundle.payload(stage / c.BUNDLE, stage)
        stack.enter_context(patch.object(shutil, "which", return_value="/usr/bin/hdiutil"))
        self.calls = []
        stack.enter_context(patch.object(c, "run", side_effect=self.run_tool))
        stack.enter_context(contextlib.redirect_stdout(io.StringIO()))

    def run_tool(self, *args, **kwargs):
        self.calls.append(tuple(map(str, args)))
        if args[:2] == ("hdiutil", "create"):
            folder = Path(args[args.index("-srcfolder") + 1])
            self.assertTrue((folder / "INSTALL.txt").is_file())
            self.assertTrue((folder / "scripts/Install.command").stat().st_mode & 0o111)
            self.assertEqual((folder / (c.PAYLOAD + ".sha256")).read_text().strip(),
                             c.sha(folder / c.PAYLOAD))
            Path(args[-1]).write_bytes(b"simulated disk image")
        if args[:3] == ("xcrun", "notarytool", "submit"):
            return '{"status":"Accepted","id":"test"}'

    def test_formats_and_checksums(self):
        for fmt in ("zip", "dmg", "both"):
            with self.subTest(format=fmt):
                bundle.release("1", release_format=fmt)
                out = c.ROOT / "dist"
                formats = ("zip", "dmg") if fmt == "both" else (fmt,)
                for extension in formats:
                    file = out / f"{c.NAME}-1_macos-{c.ARCH}.{extension}"
                    self.assertEqual((out / (file.name + ".sha256")).read_text(),
                                     f"{c.sha(file)}  {file.name}\n")
                    if extension == "zip":
                        with zipfile.ZipFile(file) as archive:
                            entry = f"{file.stem}/scripts/Install.command"
                            self.assertTrue(archive.getinfo(entry).external_attr >> 16 & 0o111)
                shutil.rmtree(out)

    def test_failed_image_verification_preserves_existing_release(self):
        out = c.ROOT / "dist"
        out.mkdir()
        dest = out / f"{c.NAME}-1_macos-{c.ARCH}.dmg"
        dest.write_bytes(b"previous release")
        def fail_verify(*args, **kwargs):
            if args[:2] == ("hdiutil", "verify"):
                raise subprocess.CalledProcessError(1, args)
            return self.run_tool(*args, **kwargs)
        with patch.object(c, "run", side_effect=fail_verify):
            with self.assertRaises(subprocess.CalledProcessError):
                bundle.release("1", release_format="both")
        self.assertEqual(dest.read_bytes(), b"previous release")
        self.assertFalse(dest.with_suffix(".zip").exists())

    def test_notarized_image_is_signed_and_stapled(self):
        with patch.object(bundle, "sign"):
            bundle.release("1", "Developer ID", "profile", "dmg")
        verbs = [call[:3] for call in self.calls]
        self.assertIn(("codesign", "--force", "--sign"), verbs)
        self.assertIn(("xcrun", "notarytool", "submit"), verbs)
        self.assertEqual(verbs[-2:], [("xcrun", "stapler", "staple"),
                                      ("xcrun", "stapler", "validate")])

    def test_notary_rejection_does_not_publish_release(self):
        with patch.object(bundle, "sign"), patch.object(
                c, "run", return_value='{"status":"Invalid"}'):
            with self.assertRaisesRegex(RuntimeError, "notarization failed"):
                bundle.release("1", "Developer ID", "profile", "dmg")
        self.assertEqual(list((c.ROOT / "dist").iterdir()), [])


if __name__ == "__main__":
    unittest.main()
