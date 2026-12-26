"""Run one integration suite on an explicitly authorized, clean Android emulator."""

import argparse
import json
import os
from pathlib import Path
import re
import secrets
import shutil
import subprocess
import tempfile

from stage import PACKAGE, SCRATCH, SOURCE, checked, empty_project

PRODUCT = PACKAGE + ".preview"
TEST_ID = PRODUCT + ".uiintegration"
SUITES = ("timeline", "chat")
MAIN = Path("android/app/src/main")
ABI = {"arm64-v8a": 183, "x86_64": 62}


def exact(text, old, new):
    if text.count(old) != 1:
        raise ValueError("The Android build template changed")
    return text.replace(old, new)


def prepare(root, suite, marker, jni):
    if suite not in SUITES or not re.fullmatch(r"review-[0-9a-f]{32}", marker):
        raise ValueError("Invalid review selection")
    project = empty_project(root, SCRATCH)

    def copy(src, dest, allowed=()):
        checked(src)
        if src.is_dir():
            for item in src.iterdir():
                copy(item, dest / item.name, allowed)
        elif src.name != "GeneratedPluginRegistrant.java" and (not allowed or src.suffix in allowed):
            if not src.is_file():
                raise ValueError("Unexpected review input")
            dest.parent.mkdir(parents=True, exist_ok=True)
            checked(dest.parent, root)
            with src.open("rb") as source, dest.open("xb") as target:
                shutil.copyfileobj(source, target)

    for name in (".metadata", "pubspec.yaml", "pubspec.lock", "THIRD_PARTY_NOTICES.md",
                 "android/settings.gradle.kts", "android/build.gradle.kts", "android/gradle.properties",
                 "android/gradle/wrapper/gradle-wrapper.properties", "android/app/build.gradle.kts",
                 "android/app/src/debug/AndroidManifest.xml", MAIN / "AndroidManifest.xml",
                 f"integration_test/{suite}_test.dart"):
        copy(SOURCE / name, project / name)
    for name, allowed in (("lib", (".dart",)), ("test", (".dart",)), ("assets", (".png",)),
                          (MAIN / "res", (".xml",)), (MAIN / "kotlin", (".kt",)),
                          (MAIN / "java", (".java",)), (MAIN / "assets/reading", (".html", ".js"))):
        copy(SOURCE / name, project / name, allowed)
    shared = SOURCE.parent / "shared"
    for item in json.loads(checked(shared / "sha256.json").read_text("utf8")):
        if item in {"mermaid-render-frame.js", "mermaid-renderer.js"} or item.startswith(
                ("vendor/katex/", "vendor/mermaid/")):
            checked(shared / item, shared)
            copy(shared / item, project.parent / "shared" / item)

    # Retain the existing preBuild check for both ABIs.
    for abi, machine in ABI.items():
        src = checked(jni / abi / "libbridge_tsnet.so", SCRATCH)
        with src.open("rb") as stream:
            header = stream.read(20)
        if header[:6] != b"\x7fELF\x02\x01" or int.from_bytes(header[18:], "little") != machine:
            raise ValueError("Invalid native review library")
        copy(src, project / MAIN / "jniLibs" / abi / src.name)

    # Flutter's test runner can infer the uninstall target from namespace.
    # Match it to the isolated applicationId while retaining the JNI classes.
    gradle = project / "android/app/build.gradle.kts"
    text = exact(gradle.read_text("utf8"), f'namespace = "{PACKAGE}"', f'namespace = "{TEST_ID}"')
    text = exact(text, f'applicationId = "{PRODUCT}"', f'applicationId = "{TEST_ID}"')
    gradle.write_text(exact(text, "versionName = flutter.versionName", f'versionName = "{marker}"'), "utf8")
    manifest = project / MAIN / "AndroidManifest.xml"
    text = manifest.read_text("utf8")
    for name in ("MainActivity", "SessionSyncService"):
        text = exact(text, f'android:name=".{name}"', f'android:name="{PACKAGE}.{name}"')
    manifest.write_text(text, "utf8")
    for name in ("TaskAlerts.kt", "SessionSyncService.kt"):
        src = project / MAIN / "kotlin" / PACKAGE.replace(".", "/") / name
        declaration = f"package {PACKAGE}\n"
        src.write_text(exact(src.read_text("utf8"), declaration, declaration + f"\nimport {TEST_ID}.R\n"), "utf8")
    return project


def probe(adb, expected=None, allow_test=False):
    if adb("get-state") != "device" or adb("shell", "getprop", "ro.kernel.qemu") != "1":
        raise RuntimeError("Expected a connected Android emulator")
    boot = adb("shell", "cat", "/proc/sys/kernel/random/boot_id")
    if not re.fullmatch(r"[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}", boot) or (
            expected is not None and boot != expected):
        raise RuntimeError("Emulator changed during the run")
    inventory = adb("shell", "pm", "list", "packages", "-u").splitlines()
    if "package:android" not in inventory or any(not row.startswith("package:") for row in inventory):
        raise RuntimeError("Cannot verify installed packages")
    installed = {row.removeprefix("package:") for row in inventory}
    if installed.intersection({PACKAGE, PRODUCT}) or not allow_test and TEST_ID in installed:
        raise RuntimeError("An existing app is present. Use a clean emulator.")
    return boot, TEST_ID in installed


def cleanup(adb, boot, marker):
    # Recheck both the running emulator and the installed marker immediately
    # before removal. Flutter may already have removed its own APK.
    for _ in range(2):
        if not probe(adb, boot, allow_test=True)[1]:
            return
        package = adb("shell", "dumpsys", "package", TEST_ID)
        if re.findall(r"(?m)^\s*versionName=(\S+)\s*$", package) != [marker]:
            raise RuntimeError("Package ownership changed. No cleanup attempted.")
    if adb("uninstall", TEST_ID) != "Success":
        raise RuntimeError("Could not remove the test APK")
    probe(adb, boot)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("suite", choices=SUITES)
    parser.add_argument("--authorized-avd", required=True, help="Explicit emulator-N serial")
    args = parser.parse_args(argv)
    serial = args.authorized_avd
    if not re.fullmatch(r"emulator-[1-9][0-9]{3,4}", serial) or int(serial[9:]) > 65535:
        parser.error("Choose an emulator serial explicitly")
    if any(os.environ.get(k) for k in ("ADB_SERVER_SOCKET", "ANDROID_ADB_SERVER_ADDRESS",
                                       "ANDROID_ADB_SERVER_PORT", "ADBHOST")):
        parser.error("Remote ADB overrides are unsupported")
    checked(SCRATCH)
    sdk = Path(os.getenv("ANDROID_HOME") or os.getenv("ANDROID_SDK_ROOT") or SCRATCH / "android-sdk")
    adb_path = sdk / "platform-tools" / ("adb.exe" if os.name == "nt" else "adb")
    flutter = shutil.which("flutter") or SCRATCH / "flutter/bin" / ("flutter.bat" if os.name == "nt" else "flutter")
    if not sdk.is_absolute() or not adb_path.is_file() or not Path(flutter).is_file():
        parser.error("Set ANDROID_HOME and put Flutter on PATH")
    env = dict(os.environ, ANDROID_HOME=str(sdk), ANDROID_SDK_ROOT=str(sdk), ANDROID_SERIAL=serial,
               CI="true", FLUTTER_SUPPRESS_ANALYTICS="true")

    def adb(*args):
        result = subprocess.run([adb_path, "-s", serial, *args], capture_output=True,
                                text=True, timeout=20, env=env)
        if result.returncode:
            raise RuntimeError("ADB check failed")
        return result.stdout.strip()

    lock = SCRATCH / "ui-review-avd.lock"
    lock.mkdir()
    try:
        boot, _ = probe(adb)
        marker = "review-" + secrets.token_hex(16)
        root = Path(tempfile.mkdtemp(prefix="ui-review-avd-", dir=SCRATCH))
        project = prepare(root, args.suite, marker, SCRATCH / "preview/mobile/flutter" / MAIN / "jniLibs")
        log = root / f"{args.suite}.log"
        print(log, flush=True)
        with log.open("xb") as output:
            def run(*cmd):
                return subprocess.run([flutter, *cmd], cwd=project, env=env, stdout=output,
                                      stderr=subprocess.STDOUT).returncode
            if run("pub", "get", "--offline"):
                return 1
            probe(adb, boot)
            try:
                return run("test", "--no-pub", "--reporter", "expanded", "-d", serial,
                           f"integration_test/{args.suite}_test.dart")
            finally:
                cleanup(adb, boot, marker)
    finally:
        lock.rmdir()


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (ValueError, RuntimeError, OSError, subprocess.SubprocessError) as exc:
        raise SystemExit(str(exc) if isinstance(exc, (ValueError, RuntimeError)) else
                         "Review command failed. Check SDK, inputs and any existing run lock.") from None
