"""Build a permission-free storage test APK and run it only on an explicit target."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import threading

HERE = Path(__file__).resolve().parent
FLUTTER = HERE.parents[1]
BASE = "io.github.try2love.code_assistant"
APP = BASE + ".continuitystorage"
EXPECTED = {"prefsWrite", "prefsRead", "append", "growing", "checkpoint",
            "read1", "read8", "read32", "read64", "read128"}


def strategy_counts():
    expected = {}
    for name, count in (("normal", 128), ("large", 32)):
        for mode in ("early", "tail", "tree", "flat"):
            if mode == "flat" and name == "large":
                continue
            expected[name + "Write" + mode] = count
            expected[name + str(count) + mode] = 30
            if mode != "flat":
                expected[name + str(count - 1) + mode] = 30
    return expected


def command(*args, timeout=60):
    result = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            text=True, timeout=timeout, stdin=subprocess.DEVNULL)
    if result.returncode:
        code = re.search(r'INSTALL_[A-Z_]+', result.stdout)
        raise RuntimeError(code.group() if code else Path(args[0]).name + " failed")
    return result.stdout.strip()


def build(folder):
    sdk = Path(os.environ["ANDROID_HOME"])
    tools = sdk / "build-tools" / "35.0.0"
    jar = sdk / "platforms" / "android-36" / "android.jar"
    classes = folder / "classes"
    classes.mkdir()
    journal = FLUTTER / "android/app/src/main/java" / BASE.replace(".", "/") / "ReadingJournal.java"
    command("javac", "-encoding", "UTF-8", "-source", "17", "-target", "17", "-cp", jar,
            "-d", classes, HERE / "StorageProbe.java", HERE / "ProbeActivity.java", HERE / "StrategyProbe.java", journal)
    command(tools / "d8", "--lib", jar, "--min-api", "26", "--output", folder,
            *classes.rglob("*.class"))
    raw, aligned, apk = (folder / name for name in ("raw.apk", "aligned.apk", "lab.apk"))
    command(tools / "aapt2", "link", "-I", jar, "--manifest", HERE / "AndroidManifest.xml", "-o", raw)
    command("jar", "uf", raw, "-C", folder, "classes.dex")
    command(tools / "zipalign", "-f", "4", raw, aligned)
    # Ephemeral test identity, never read release or developer signing material.
    key = folder / "lab.p12"
    password = os.urandom(24).hex()
    command("keytool", "-genkeypair", "-alias", "lab", "-keystore", key, "-storepass", password,
            "-keyalg", "RSA", "-keysize", "2048", "-validity", "2", "-dname", "CN=Storage Lab")
    command(tools / "apksigner", "sign", "--ks", key, "--ks-pass", "pass:" + password,
            "--out", apk, aligned)
    command(tools / "apksigner", "verify", apk)
    manifest = command(tools / "aapt", "dump", "badging", apk)
    if not manifest.startswith("package: name='" + APP + "'") or "uses-permission" in manifest:
        raise RuntimeError("unexpected package or permission")
    print("Verified isolated APK, no permissions", flush=True)
    return apk


def parse(lines, strategies=False):
    counts = strategy_counts() if strategies else dict.fromkeys(EXPECTED, 30)
    metrics = {}
    for line in lines:
        if not line.startswith("metric "):
            continue
        _, name, median, p95, values = line.split(" ", 4)
        samples = json.loads(values)
        if (name not in counts or name in metrics or not isinstance(samples, list)
                or len(samples) != counts[name] or any(type(x) is not int or x < 0 for x in samples)):
            raise ValueError("invalid metric")
        ordered = sorted(samples)
        if [int(median), int(p95)] != [ordered[(len(samples) - 1) // 2], ordered[(95 * len(samples) - 1) // 100]]:
            raise ValueError("incorrect quantile")
        metrics[name] = samples
    if set(metrics) != set(counts):
        raise ValueError("incomplete run")
    return metrics


def run_probe(adb, visible, stall, strategies=False):
    args = ["shell", "am", "instrument", "--user", "0", "-w", "-r",
            "-e", "strategies", "yes" if strategies else "no",
            "-e", "visible", "yes" if visible else "no",
            "-e", "testTimeout", "yes" if stall else "no", APP + "/" + BASE + ".StorageProbe"]
    lines = []
    with subprocess.Popen(adb + args, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                          text=True, stdin=subprocess.DEVNULL) as process:
        limit = threading.Timer(240, process.kill)
        limit.start()
        try:
            for raw in process.stdout:
                line = raw.strip()
                if line.startswith("INSTRUMENTATION_STATUS: lab="):
                    value = line.split("=", 1)[1]
                    lines.append(value)
                    print(value, flush=True)
                elif line.startswith(("INSTRUMENTATION_RESULT: phase=", "INSTRUMENTATION_RESULT: result=",
                                      "INSTRUMENTATION_CODE: ")):
                    lines.append(line)
                    print(line, flush=True)
            if process.wait():
                raise RuntimeError("host timeout or transport failure")
        finally:
            limit.cancel()
            if process.poll() is None:
                process.kill()
    if stall:
        if "INSTRUMENTATION_RESULT: result=timeout" not in lines:
            raise RuntimeError("watchdog self-test failed")
        return
    if ("INSTRUMENTATION_RESULT: result=verified" not in lines or
            "INSTRUMENTATION_CODE: -1" not in lines or "stage erase" not in lines):
        raise RuntimeError("probe did not verify")
    metrics = parse(lines, strategies)
    if strategies:
        totals = [line.split() for line in lines if line.startswith("bytes ")]
        labels = {k.replace("Write", "") for k in metrics if "Write" in k}
        if (len(totals) != len(labels) or {t[1] for t in totals} != labels
                or any(len(t) != 3 or int(t[2]) <= 0 for t in totals)):
            raise ValueError("missing byte totals")
    print("Verified", len(metrics), "metrics", sum(map(len, metrics.values())), "samples", flush=True)


def test(apk, args):
    adb = ["adb", "-s", os.environ["ANDROID_SERIAL"]]

    def shell(*parts):
        return command(*adb, "shell", *parts, timeout=12)

    def installed():
        return "package:" + APP in shell("pm", "list", "packages", "--user", "0", APP).splitlines()

    if shell("am", "get-current-user") != "0" or installed():
        raise RuntimeError("wrong user or existing test package")
    if args.self_test and shell("getprop", "ro.kernel.qemu") != "1":
        raise RuntimeError("timeout self-test requires emulator")
    print("Requesting CA Storage Lab installation", flush=True)
    digest = hashlib.sha256(apk.read_bytes()).hexdigest()

    def verify_install():
        path = shell("pm", "path", "--user", "0", APP)
        if not re.fullmatch(r"package:/[a-zA-Z0-9_./=+~-]+/base.apk", path):
            raise RuntimeError("cannot identify lab APK")
        if shell("sha256sum", path[8:]).split()[0] != digest:
            raise RuntimeError("installed APK changed")

    try:
        result = command(*adb, "install", "--no-incremental", "-t", "--user", "0", apk, timeout=90)
        if "Success" not in result:
            raise RuntimeError("installation not confirmed")
        verify_install()
        if args.self_test:
            run_probe(adb, False, True)
        run_probe(adb, not args.headless, False, args.strategies)
    finally:
        if installed():
            verify_install()
            processes = shell("ps", "-A")
            tasks = shell("dumpsys", "activity", "activities", APP)
            if any(line.endswith(" " + APP) for line in processes.splitlines()) or APP in tasks:
                shell("am", "force-stop", "--user", "0", APP)
            if "Success" not in command(*adb, "uninstall", "--user", "0", APP) or installed():
                raise RuntimeError("cleanup not confirmed")
            print("Removed verified test package", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--run", action="store_true", help="use ANDROID_SERIAL explicitly")
    parser.add_argument("--headless", action="store_true")
    parser.add_argument("--self-test", action="store_true", help="inject a timeout on emulator first")
    parser.add_argument("--strategies", action="store_true", help="compare checkpoint and packed suffix policies")
    options = parser.parse_args()
    work = FLUTTER.parents[1] / ".tmp"
    work.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=work) as temp:
        package = build(Path(temp))
        if options.run:
            test(package, options)
