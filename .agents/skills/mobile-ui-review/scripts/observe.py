"""Sample an authorized reading page before and after Home, without logging text."""

import argparse
from collections import Counter
from dataclasses import dataclass
import json
import os
import re
import secrets
import subprocess
import sys
import time
from xml.etree import ElementTree

from review import FOLDER, local_dir, mobile_checkout

PACKAGES = {
    "android": ("io.github.try2love.code_assistant.preview",
                "io.github.try2love.code_assistant.preview.unifiedqa"),
    "harmony": ("io.github.try2love.codexbridge.harmony.experimental",
                "io.github.try2love.codexbridge.harmony.uireview"),
}
BACK = {"回到底部", "有新消息，回到底部", "回到最新消息"}
ALERT = {"选择电脑", "正在恢复连接", "重新连接", "无法加载更早消息"}


@dataclass(frozen=True, repr=False)
class Node:
    kind: str
    key: str
    text: str
    y: int
    end: int
    focused: bool


def parse(raw, family, package):
    def node(kind, key, value, props):
        bounds = re.findall(r"-?\d+", props.get("bounds", ""))
        if len(bounds) == 4 and int(bounds[3]) > int(bounds[1]):
            yield Node(kind, key, value, int(bounds[1]), int(bounds[3]), str(props.get("focused")).lower() == "true")

    if family == "android":
        start, end = raw.find("<hierarchy"), raw.rfind("</hierarchy>")
        if start < 0 or end < start:
            return
        tree = ElementTree.fromstring(raw[start:end + len("</hierarchy>")])
        for item in tree.iter("node"):
            props = item.attrib
            if props.get("package") == package:
                kind = props.get("class", "").split(".")[-1]
                value = props["text"] if kind == "EditText" else props.get("content-desc") or props.get("text", "")
                yield from node(kind, props.get("resource-id", ""), value, props)
    else:
        queue = [json.loads(raw)]
        while queue:
            item = queue.pop()
            props = item.get("attributes", {})
            kind = props.get("type")
            value = (props["text"] if kind == "TextArea" else props.get("accessibilityText") or
                     props.get("text") or props.get("description") or "")
            yield from node(kind, props.get("key") or props.get("id"), value, props)
            queue.extend(item.get("children", []))


class Frame:
    def __init__(self, nodes):
        editors = [n for n in nodes if n.kind in ("EditText", "TextArea")]
        heads = [n for n in nodes if n.key == "reading-title" or (n.kind == "Button" and n.text == "对话列表")]
        self.reader = len(editors) == len(heads) == 1 and not any(
            n.key in ("sessions-new", "workspace-close") or n.text in ALERT for n in nodes)
        self.away = any(n.key == "reading-bottom" or n.kind == "Button" and n.text in BACK for n in nodes)
        self.editor = editors[0] if self.reader else None
        self.title = ""
        self.anchors = {}
        if not self.reader:
            return
        top = heads[0]
        title_parts = [n.text for n in nodes if n.kind in ("View", "Text") and
                       n.y >= top.y and n.end <= top.end and n.text]
        self.title = (top.text if top.key == "reading-title" else "") or next(iter(title_parts), "")
        # Exclude the toolbar, controls, clipped blocks, repeated messages and composer.
        end = min((n.y for n in nodes if n.y > heads[0].end and
                   ((n.kind == "Button" and n.text.startswith("目标")) or
                    (n.kind == "Text" and n.text in ("目标", "目标 · 进行中")))), default=self.editor.y)
        body = [n for n in nodes if n.kind in ("View", "Text") and len(n.text) >= 12 and
                heads[0].end < n.y < n.end < end and not (n.key or "").startswith("goal-")]
        counts = Counter(n.text for n in body)
        self.anchors = {n.text: n.y for n in body if counts[n.text] == 1}

    def compare(self, other):
        shared = self.anchors.keys() & other.anchors.keys()
        return {
            "reader": other.reader,
            "title_same": bool(self.title and self.title == other.title),
            "position_mode_same": self.away == other.away,
            "anchors": len(shared),
            "stable": sum(abs(self.anchors[k] - other.anchors[k]) <= 3 for k in shared),
            "dy_px": [other.anchors.get(k, y) - y if k in shared else None
                      for k, y in sorted(self.anchors.items(), key=lambda entry: entry[1])],
            "draft_same": bool(self.editor and other.editor and self.editor.text == other.editor.text),
            "editor_same": bool(self.editor and other.editor and
                                (self.editor.y, self.editor.end) == (other.editor.y, other.editor.end)),
        }


class Device:
    def __init__(self, family, fixture):
        self.family = family
        self.android = family == "android"
        env = "ANDROID_SERIAL" if self.android else "HDC_TARGET"
        target = os.getenv(env, "")
        if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_.:\-]{1,150}", target):
            raise ValueError("missing target")
        self.prefix = ["adb", "-s", target] if self.android else ["hdc", "-t", target]
        self.package = PACKAGES[family][fixture]

    def call(self, *args):
        result = subprocess.run(self.prefix + list(args), capture_output=True, check=True, timeout=20,
                                stdin=subprocess.DEVNULL)
        return result.stdout.decode("utf8", "replace")

    def frame(self):
        if self.android:
            raw = self.call("exec-out", "uiautomator", "dump", "/dev/tty")
        else:
            path = "/data/local/tmp/ui_review_" + secrets.token_hex(16) + ".json"
            try:
                if "saved" not in self.call("shell", "uitest", "dumpLayout", "-b", self.package, "-p", path):
                    raise ValueError("layout unavailable")
                raw = self.call("shell", "cat", path)
            finally:
                self.call("shell", "rm", "-f", path)
        return Frame(list(parse(raw, self.family, self.package)))

    def home(self):
        if self.android:
            self.call("shell", "input", "keyevent", "KEYCODE_HOME")
        else:
            self.call("shell", "uitest", "uiInput", "keyEvent", "Home")

    def launch(self):
        if self.android:
            self.call("shell", "am", "start", "-W", "-n", self.package + "/io.github.try2love.code_assistant.MainActivity")
        else:
            self.call("shell", "aa", "start", "-a", "EntryAbility", "-b", self.package)

    def foreground(self):
        if self.android:
            activity = self.call("shell", "dumpsys", "activity", "activities")
            on_top = any(self.package + "/" in line and re.search(
                "mResumedActivity|topResumedActivity|mFocusedApp", line) for line in activity.splitlines())
            return on_top and not re.search(r"(?:isStatusBarKeyguard|mKeyguardShowing|showing)=true",
                                            self.call("shell", "dumpsys", "window", "policy"))
        missions = self.call("shell", "aa", "dump", "-l").split("Mission ID")[1:]
        return any(re.search(r"(?<![\w.])" + re.escape(self.package) + r"(?![\w.])", item.split("\n", 1)[0])
                   and re.search(r"(?m)^\s*state\s+#?FOREGROUND\b", item) for item in missions)


def measure(device, seconds, draft):
    if not device.foreground():
        raise ValueError("not ready")
    baseline = device.frame()
    if (not baseline.reader or baseline.editor.focused or bool(baseline.editor.text) != draft
            or not device.foreground() or not baseline.title or not baseline.anchors):
        raise ValueError("not ready")
    device.home()
    time.sleep(1)
    if device.foreground():
        raise ValueError("Home not confirmed")
    time.sleep(seconds - 1)
    start = time.monotonic()
    device.launch()
    rows = []
    for index in range(4):
        if index:
            time.sleep(0.35)
        row = baseline.compare(device.frame())
        row["sample_ms"] = round((time.monotonic() - start) * 1000)
        rows.append(row)
    # Tail text may legitimately change. For history, partial anchor matches
    # require inspection. Never infer success from an empty intersection.
    consistent = all(r["reader"] and r["title_same"] and r["editor_same"] and r["draft_same"]
                     and r["position_mode_same"] and r["anchors"] > 0
                     and (not baseline.away or len(baseline.anchors) == r["anchors"] == r["stable"])
                     for r in rows)
    return dict(family=device.family, seconds=seconds, away=baseline.away, draft=draft,
                before=len(baseline.anchors), samples=rows, consistent=consistent)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("platform", choices=PACKAGES)
    parser.add_argument("--authorized", action="store_true", required=True, help="已获本次前后台切换与调试授权")
    parser.add_argument("--seconds", type=int, default=23)
    parser.add_argument("--fixture", action="store_true", help="仅选择隔离样例")
    parser.add_argument("--draft", action="store_true", help="只核对隔离样例的非空草稿")
    args = parser.parse_args()
    if not 5 <= args.seconds <= 300 or args.draft and not args.fixture:
        parser.error("需指定 5 至 300 秒，非空草稿仅限独立样例。")
    base = local_dir(mobile_checkout(), FOLDER)
    base.mkdir(parents=True, exist_ok=True)
    data = measure(Device(args.platform, args.fixture), args.seconds, args.draft)
    data["fixture"] = args.fixture
    path = base / ("observe-" + secrets.token_hex(6) + ".json")
    with path.open("x", encoding="utf8") as stream:
        json.dump(data, stream, indent=2)
    print(path.name, json.dumps(data))
    return 0 if data["consistent"] else 1


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, KeyError, ValueError, TypeError, AttributeError, subprocess.SubprocessError, ElementTree.ParseError):
        sys.exit("采样未完成。核对工具路径、ANDROID_SERIAL 或 HDC_TARGET、解锁与前台阅读状态。"
                 "收起键盘，保留可辨认的完整正文块，勿触动真实草稿。")
