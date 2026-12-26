"""The emulator workflow is tested entirely offline. No ADB command is executed."""

from contextlib import redirect_stderr, redirect_stdout
from io import StringIO
import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import emulator as ui


BOOT = "b268700d-5134-46b3-bf3f-00e9683b86a5"
STAMP = "review-" + "a" * 32
SERIAL = "emulator-5578"


class FakeAdb:
    def __init__(self):
        self.installed = {"android", ui.PRODUCT + ".unifiedqa"}
        self.boot, self.marker, self.qemu = BOOT, STAMP, "1"
        self.removed = []

    def __call__(self, *args):
        if args == ("get-state",):
            return "device"
        if args == ("shell", "getprop", "ro.kernel.qemu"):
            return self.qemu
        if args == ("shell", "cat", "/proc/sys/kernel/random/boot_id"):
            return self.boot
        if args == ("shell", "pm", "list", "packages", "-u"):
            return "\n".join("package:" + pkg for pkg in self.installed)
        if args == ("shell", "dumpsys", "package", ui.TEST_ID):
            return "Package section\n    versionName=" + self.marker
        if args == ("uninstall", ui.TEST_ID):
            self.removed.append(ui.TEST_ID)
            self.installed.remove(ui.TEST_ID)
            return "Success"
        raise AssertionError(args)


class EmulatorTest(unittest.TestCase):
    def test_requires_authorized_emulator_before_any_process(self):
        with patch.object(subprocess, "run") as run, redirect_stderr(StringIO()):
            for args in ([], ["chat"], ["chat", "--authorized-avd", "phone"],
                         ["chat", "--authorized-avd", "emulator-5580x"],
                         ["other", "--authorized-avd", SERIAL]):
                with self.assertRaises(SystemExit):
                    ui.main(args)
            with patch.dict(os.environ, {"ADB_SERVER_SOCKET": "remote"}), self.assertRaises(SystemExit):
                ui.main(["chat", "--authorized-avd", SERIAL])
            run.assert_not_called()

    def test_reject_physical_device_existing_package_and_invalid_inventory(self):
        for name in (ui.PACKAGE, ui.PRODUCT, ui.TEST_ID):
            adb = FakeAdb()
            adb.installed.add(name)
            with self.assertRaises(RuntimeError):
                ui.probe(adb)
            self.assertFalse(adb.removed)
        adb = FakeAdb()
        adb.qemu = "0"
        with self.assertRaises(RuntimeError):
            ui.probe(adb)
        adb.qemu = "1"
        adb.installed.clear()
        with self.assertRaises(RuntimeError):
            ui.probe(adb)

    def test_cleanup_requires_same_boot_and_exact_marker(self):
        for change in ("boot", "qemu", "marker", "default", "duplicate"):
            adb = FakeAdb()
            adb.installed.add(ui.TEST_ID)
            if change == "default":
                adb.installed.add(ui.PACKAGE)
            elif change == "duplicate":
                adb.marker += "\nversionName=" + STAMP
            elif change == "boot":
                adb.boot = "a" + BOOT[1:]
            else:
                setattr(adb, change, "other")
            with self.assertRaises(RuntimeError):
                ui.cleanup(adb, BOOT, STAMP)
            self.assertFalse(adb.removed)
        adb = FakeAdb()
        ui.cleanup(adb, BOOT, STAMP)
        self.assertFalse(adb.removed)
        adb.installed.add(ui.TEST_ID)
        def replaced(*args):
            result = adb(*args)
            if "dumpsys" in args:
                adb.marker = "review-" + "b" * 32
            return result
        with self.assertRaises(RuntimeError):
            ui.cleanup(replaced, BOOT, STAMP)
        self.assertFalse(adb.removed)
        adb.marker = STAMP
        ui.cleanup(adb, BOOT, STAMP)
        self.assertEqual(adb.removed, [ui.TEST_ID])

    def test_reject_traversal_links_and_wrong_template(self):
        with self.assertRaises(ValueError):
            ui.checked(ui.SCRATCH / "../mobile/flutter", ui.SCRATCH)
        with self.assertRaises(ValueError):
            ui.checked(ui.SOURCE, ui.SCRATCH)
        with patch.object(Path, "is_symlink", return_value=True), self.assertRaises(ValueError):
            ui.checked(ui.SOURCE)
        with self.assertRaises(ValueError):
            ui.exact("duplicate duplicate", "duplicate", "unsafe")

    def test_isolated_native_project_and_cleanup_even_on_test_failure(self):
        ui.SCRATCH.mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(dir=ui.SCRATCH, prefix="ui-avd-check-") as temp:
            scratch = Path(temp)
            sdk = scratch / "android-sdk/platform-tools"
            sdk.mkdir(parents=True)
            adb_bin = sdk / ("adb.exe" if os.name == "nt" else "adb")
            adb_bin.touch()
            flutter = scratch / "fake-flutter"
            flutter.touch()
            jni = scratch / "preview/mobile/flutter" / ui.MAIN / "jniLibs"
            for abi, machine in ui.ABI.items():
                (jni / abi).mkdir(parents=True)
                (jni / abi / "libbridge_tsnet.so").write_bytes(
                    b"\x7fELF\x02\x01" + bytes(12) + machine.to_bytes(2, "little"))
            adb = FakeAdb()
            projects = []

            def fake(cmd, **kwargs):
                self.assertEqual(kwargs["env"]["ANDROID_SERIAL"], SERIAL)
                if cmd[0] == adb_bin:
                    self.assertEqual(cmd[1:3], ["-s", SERIAL])
                    return subprocess.CompletedProcess(cmd, 0, adb(*cmd[3:]))
                self.assertEqual(cmd[0], str(flutter))
                project = kwargs["cwd"]
                self.assertTrue(project.is_relative_to(scratch))
                self.assertTrue(Path(kwargs["stdout"].name).is_relative_to(scratch))
                if cmd[1:] == ["pub", "get", "--offline"]:
                    return subprocess.CompletedProcess(cmd, 0)
                self.assertEqual(cmd[1], "test")
                self.assertEqual(cmd[-3:], ["-d", SERIAL, f"integration_test/{suite}_test.dart"])
                projects.append(project)
                self.assertTrue((project / cmd[-1]).is_file())
                self.assertIn("integration_test:", (project / "pubspec.yaml").read_text("utf8"))
                self.assertFalse((project / "android/local.properties").exists())
                self.assertFalse(list(project.rglob("GeneratedPluginRegistrant.java")))
                manifest = (project / ui.MAIN / "AndroidManifest.xml").read_text("utf8")
                self.assertIn(ui.PACKAGE + ".MainActivity", manifest)
                gradle = (project / "android/app/build.gradle.kts").read_text("utf8")
                for name in ("namespace", "applicationId"):
                    self.assertIn(f'{name} = "{ui.TEST_ID}"', gradle)
                adb.marker, = re.findall(r'versionName = "(review-[a-f0-9]{32})"', gradle)
                adb.installed.add(ui.TEST_ID)
                return subprocess.CompletedProcess(cmd, 1 if suite == "chat" else 0)

            with (patch.object(ui, "SCRATCH", scratch), patch.dict(os.environ, {}, clear=True),
                  patch.object(ui.shutil, "which", return_value=str(flutter)),
                  patch.object(subprocess, "run", side_effect=fake), redirect_stdout(StringIO())):
                for suite in ui.SUITES:
                    self.assertEqual(ui.main([suite, "--authorized-avd", SERIAL]), int(suite == "chat"))
            self.assertEqual(len(set(projects)), 2)
            self.assertEqual(adb.removed, [ui.TEST_ID, ui.TEST_ID])


if __name__ == "__main__":
    unittest.main()
