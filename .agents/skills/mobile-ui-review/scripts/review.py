"""Run repeatable mobile UI checks in the registered mobile checkout. No devices."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time


ROOT = Path(__file__).resolve().parents[4]
FLUTTER = Path("mobile/flutter")
FOLDER = Path(".tmp/mobile-ui-review")
SMOKE = {
    "android": "ui_review agent_notice agent_capsule agent_projection task_alerts composer_goal "
               "quote_selection reference_inline turn_clock turn_review message_paths "
               "change_card answer_change_layout offline_batch",
    "harmony": "ui-review agent-notice agent-capsule composer-sheets reading-quote "
               "command-window answer-files turn-review rail-gesture notifications native-turn-disclosure",
}
RECOVERY = {
    "android": "connection_recovery session_resume resume_evidence resume_handoff "
               "prose_resume side_chat side_resume recovery timeline_window tab_position "
               "foreground_session reference_continuity next_draft passive_prose_anchor",
    "harmony": "reading-recovery message-queue side-directory reading-probe composer-feedback "
               "live-reading session-runtime session-subscription",
}
TASKS = ("analyze", "android", "harmony", "staging")
FLAGS = {"ok": "通过", "failed": "失败", "missing": "环境缺失", "timeout": "超时",
         "incomplete": "结果不完整", "pending": "未执行", "running": "执行中"}
NAMES = dict(zip(TASKS, ["Flutter 静态检查", "Flutter 测试", "Node 前端测试", "安卓样例工程测试"]))


def mobile_checkout():
    sys.path.insert(0, str(ROOT / "scripts"))
    import repo
    path = repo.worktrees().get("mobile")
    if not path or not all((path / f).is_file() for f in
                           ("scripts/test-frontend.cjs", "mobile/flutter/pubspec.yaml",
                            "mobile/harmony/tool/ui_review/prepare.py", "mobile/flutter/tool/ui_review/stage.py")):
        raise ValueError("找不到已登记且包含验收模板的 mobile 工作树。先用 project-coordinator 查看本机状态。")
    return path.resolve()


def local_dir(base, relative):
    dest = base
    for part in Path(relative).parts:
        if part in ("..", ".") or not re.fullmatch(r"[a-zA-Z0-9_.-]+", part):
            raise ValueError("无效的批次路径")
        dest = dest / part
        if dest.resolve() != dest:
            raise ValueError("验收目录不可重定向")
    return dest


def command(task, suite):
    group = SMOKE if suite == "smoke" else RECOVERY
    names = [] if suite == "full" else group.get(task, "").split()
    if task == "android":
        return FLUTTER, ["flutter", "test", "--no-pub", "--reporter", "expanded",
                         *(f"test/{n}_test.dart" for n in names)]
    if task == "harmony":
        args = (["--test", "--test-force-exit", *(f"tests/harmony-{n}.test.cjs" for n in names)]
                if names else ["scripts/test-frontend.cjs"])
        return Path("."), ["node", *args]
    if task == "staging":
        return FLUTTER, ["python", "-B", "-m", "unittest", "discover", "-s", "tool/ui_review"]
    return FLUTTER, ["flutter", "analyze", "--no-pub"]


def executable(name, root):
    if name == "python":
        return sys.executable
    if name == "flutter":
        flutter = "flutter.bat" if os.name == "nt" else "flutter"
        paths = [root / ".tmp/flutter"]
        if os.getenv("FLUTTER_ROOT"):
            paths.insert(0, Path(os.environ["FLUTTER_ROOT"]))
        for base in paths:
            path = base / "bin" / flutter
            if path.is_file():
                return str(path.resolve())
    return shutil.which(name)


def snapshot(root):
    """Fingerprint actual inputs, including untracked code. Do not print file names."""
    digest = hashlib.sha256(Path(__file__).read_bytes())
    sources = (FLUTTER / "lib", FLUTTER / "test", FLUTTER / "tool/ui_review",
               FLUTTER / "android/app/src/main/kotlin", FLUTTER / "android/app/src/main/AndroidManifest.xml",
               FLUTTER / "android/app/build.gradle.kts", FLUTTER / "integration_test",
               FLUTTER / "pubspec.yaml", FLUTTER / "pubspec.lock", Path("mobile/harmony/entry/src/main/ets"),
               Path("mobile/harmony/tool/ui_review"), Path("mobile/harmony/entry/src/main/resources/base"),
               Path("mobile/harmony/AppScope/app.json5"), Path("mobile/harmony/entry/src/main/module.json5"),
               Path("mobile/harmony/build-profile.json5"), Path("scripts/prepare-harmony.py"),
               Path("mobile/shared/sha256.json"), Path("tests"), Path("scripts/test-frontend.cjs"))
    for rel in sources:
        target = root / rel
        for file in sorted(target.rglob("*")) if target.is_dir() else [target]:
            if file.suffix not in (".yaml", ".lock", ".in", ".js", ".ets", ".kt", ".xml", ".kts", ".cjs", ".mjs", ".dart", ".py", ".json", ".json5"):
                continue
            if file.is_file() and file.resolve().is_relative_to(root):
                digest.update(file.relative_to(root).as_posix().encode() + b"\0")
                digest.update(hashlib.sha256(file.read_bytes()).digest())
    return digest.hexdigest()[:16]


def counts(task, log):
    if task == "android":
        records = re.findall(r"(?m)^\d+:\d+(?::\d+)? \+(\d+)(?: ~(\d+))?(?: -(\d+))?: (.*)$", log)
        if records:
            good, skipped, bad, summary = records[-1]
            return int(good), int(bad or 0), int(skipped or 0), summary.startswith(("All tests passed!", "Some tests failed."))
    elif task == "harmony":
        stats = {key: int(num) for key, num in re.findall(
            r"(?m)^(?:ℹ|#) (tests|pass|fail|skipped|cancelled|todo)\s+(\d+)\s*$", log)}
        if {"tests", "pass", "fail", "skipped", "cancelled", "todo"} <= stats.keys():
            values = stats["pass"], stats["fail"] + stats["cancelled"], stats["skipped"] + stats["todo"]
            return (*values, sum(values) == stats["tests"])
    elif task == "staging":
        match = re.search(r"(?m)^Ran (\d+) tests? in ", log)
        if match and re.search(r"(?m)^OK(?: \(skipped=\d+\))?$", log):
            skipped = re.search(r"(?m)^OK \(skipped=(\d+)\)$", log)
            n = int(skipped[1]) if skipped else 0
            return int(match[1]) - n, 0, n, True
    elif task == "analyze":
        return 0, 0, 0, "No issues found!" in log
    return 0, 0, 0, False


def execute(root, directory, task, suite):
    cwd, args = command(task, suite)
    tool = executable(args[0], root)
    if not tool or (args[0] == "flutter" and not (root / cwd / ".dart_tool/package_config.json").is_file()):
        return {"state": "missing"}
    started = time.monotonic()
    logfile = directory / (task + ".log")
    with logfile.open("xb") as stream:
        try:
            process = subprocess.run([tool, *args[1:]], cwd=root / cwd, stdin=subprocess.DEVNULL,
                                     stdout=stream, stderr=subprocess.STDOUT, timeout=1200,
                                     env={**os.environ, "CI": "true", "NO_COLOR": "1", "PYTHONDONTWRITEBYTECODE": "1",
                                          "PATH": str(Path(sys.executable).parent) + os.pathsep + os.getenv("PATH", "")})
        except subprocess.TimeoutExpired:
            return {"state": "timeout"}
        except OSError:
            return {"state": "missing"}
    log = re.sub(r"\x1b\[[\d;]*m", "", logfile.read_text(encoding="utf8", errors="replace"))
    ok, bad, skipped, complete = counts(task, log)
    state = ("failed" if process.returncode or bad else "incomplete" if not complete or
             (not ok and task != "analyze") else "ok")
    return {"state": state, "ok": ok, "fail": bad, "skip": skipped, "seconds": round(time.monotonic() - started, 1)}


def successful(data):
    tasks = data["tasks"]
    if not tasks or data.get("unchanged") is not True:
        return False
    for task, result in tasks.items():
        if task not in TASKS or result.get("state") != "ok" or result.get("fail") != 0:
            return False
        if task != "analyze" and (type(result.get("ok")) is not int or result["ok"] <= 0):
            return False
    return True


def report(data):
    suite = data["suite"]
    if suite not in ("smoke", "recovery", "full"):
        raise ValueError("批次类型不匹配")
    lines = [f"# 双端界面自动化 · {suite}", "", "| 检查 | 状态 | 通过 | 失败 | 跳过或待办 | 秒 |",
             "| --- | --- | ---: | ---: | ---: | ---: |"]
    for task in TASKS:
        item = data["tasks"].get(task, {"state": "pending"})
        row = [NAMES[task], FLAGS[item["state"]]]
        for field in ("ok", "fail", "skip", "seconds"):
            n = item.get(field)
            row.append(str(n) if type(n) in (int, float) and (task != "analyze" or field == "seconds") else "—")
        lines.append("| " + " | ".join(row) + " |")
    if not data.get("unchanged"):
        lines += ["", "运行中、检查未完成或输入发生变化。需要重新核对对应项。"]
    lines += ["", "## 尚需单独核验", "", "- 模拟器的集成测试和多尺寸布局。",
              "- 安卓真机与鸿蒙真机，分别核对构建、安装身份、合成场景与真实联网恢复。",
              "- 对照交互基准，注明截图、设备类型、未触发的场景与未执行的写入。", ""]
    return "\n".join(lines)


def save(directory, data):
    for name, body in [("results.json", json.dumps(data, indent=2) + "\n"), ("report.md", report(data))]:
        temp = directory / (name + ".tmp")
        with temp.open("x", encoding="utf8") as output:
            output.write(body)
        temp.replace(directory / name)


def run(root, suite, tasks):
    base = local_dir(root, FOLDER)
    base.mkdir(parents=True, exist_ok=True)
    directory = Path(tempfile.mkdtemp(prefix="run-", dir=base))
    data = {"suite": suite, "snapshot": snapshot(root), "tasks": {t: {"state": "pending"} for t in tasks}}
    print(f"mobile 工作树 {FOLDER.as_posix()}/{directory.name}", flush=True)
    save(directory, data)
    for task in tasks:
        print(NAMES[task], flush=True)
        data["tasks"][task] = {"state": "running"}
        save(directory, data)
        result = execute(root, directory, task, suite)
        data["tasks"][task] = result
        save(directory, data)
        print(FLAGS[result["state"]], flush=True)
    data["unchanged"] = snapshot(root) == data["snapshot"]
    save(directory, data)
    print(report(data))
    return 0 if successful(data) else 1


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="action", required=True)
    for action in ("plan", "run"):
        child = commands.add_parser(action, help="仅列计划" if action == "plan" else "仅运行本地自动化")
        child.add_argument("--suite", choices=("smoke", "recovery", "full"), default="smoke")
        child.add_argument("--only", action="append", choices=TASKS, help="限制到指定步骤，可重复")
    commands.add_parser("report", help="重读已有批次，未执行项目保持未验").add_argument("batch")
    args = parser.parse_args()
    root = mobile_checkout()
    if args.action == "report":
        if not re.fullmatch(r"run-[a-z0-9_]{8,32}", args.batch):
            parser.error("批次名应为 run- 开头的目录名")
        path = local_dir(root, FOLDER / args.batch / "results.json")
        data = json.loads(path.read_text("utf8"))
        current = data.get("snapshot") == snapshot(root)
        if not current:
            print("当前输入与该批次不同，以下仅为历史结果。请重新执行相关步骤。")
        print(report(data))
        return 0 if current and successful(data) else 1
    tasks = tuple(dict.fromkeys(args.only)) if args.only else TASKS
    if args.action == "plan":
        for task in tasks:
            cwd, cmd = command(task, args.suite)
            print(cwd.as_posix(), "  ", " ".join(cmd))
        return 0
    return run(root, args.suite, tasks)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, KeyError, ValueError, TypeError, AttributeError, subprocess.CalledProcessError) as exc:
        sys.exit(str(exc) if type(exc) is ValueError else "工作树、运行环境或批次文件不可用，请检查本地状态。")
