"""Exercise the workflow without starting Flutter, Node, adb, or hdc."""
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock, patch

import observe as view
import review


def node(y, text, kind="Text", key="", focused=False):
    return view.Node(kind, key, text, y, y + 30, focused)


def frame(y=160, *, goal="目标", title="合成样例", draft="", focused=False, tail=False, android=False):
    nodes = [node(1, "对话列表", "Button") if android else node(1, title, key="reading-title"),
             node(y, "不会打印到结果里的合成正文样例", "View"),
             node(225, goal), node(306, draft, "EditText" if android else "TextArea", focused=focused)]
    if not tail:
        nodes.append(node(202, "有新消息，回到底部", "Button") if android else node(202, "", key="reading-bottom"))
    if android:
        nodes.append(node(1, title, "View"))
    return view.Frame(nodes)


class RunTests(unittest.TestCase):
    def test_real_summaries(self):
        self.assertEqual(review.counts("android", "01:47 +27 ~1 -2: Some tests failed."), (27, 2, 1, True))
        self.assertEqual(review.counts("android", "01:47 +3: All tests passed!"), (3, 0, 0, True))
        self.assertFalse(review.counts("android", "01:47 +3: still running")[3])
        for prefix in ("ℹ", "#"):
            source = "\n".join(prefix + " " + s for s in ("tests 10", "pass 7", "fail 1", "cancelled 1",
                                                          "skipped 1", "todo 0"))
            self.assertEqual(review.counts("harmony", source), (7, 2, 1, True))
            self.assertFalse(review.counts("harmony", source.replace("tests 10", "tests 11"))[3])
        self.assertEqual(review.counts("staging", "Ran 5 tests in 0.1s\n\nOK\n"), (5, 0, 0, True))

    def test_output_paths_and_partial_report(self):
        with tempfile.TemporaryDirectory() as temp:
            base = Path(temp).resolve()
            with self.assertRaises(ValueError):
                review.local_dir(base, Path("../not-a-run"))
            data = {"suite": "smoke", "tasks": {"android": {"state": "failed", "ok": 97, "fail": 1}},
                    "unchanged": False}
            review.save(base, data)
            self.assertEqual(json.loads((base / "results.json").read_text()), data)
            summary = (base / "report.md").read_text("utf8")
            self.assertEqual(summary.count("| 未执行 |"), 3)
            self.assertIn("失败 | 97 | 1", summary)
            self.assertIn("输入发生变化", summary)

    def test_only_completed_checks_succeed(self):
        valid = {"state": "ok", "ok": 3, "fail": 0}
        for task in ({}, {"android": {"state": "pending"}}, {"android": {**valid, "ok": 0}},
                     {"android": {**valid, "fail": 1}}, {"other": valid}):
            self.assertFalse(review.successful({"unchanged": True, "tasks": task}))
        self.assertFalse(review.successful({"unchanged": False, "tasks": {"android": valid}}))
        self.assertTrue(review.successful({"unchanged": True, "tasks": {"android": valid}}))

    def test_plan_contains_no_device_command(self):
        for suite in ("smoke", "recovery", "full"):
            for task in review.TASKS:
                _, args = review.command(task, suite)
                self.assertTrue(set(args).isdisjoint({"adb", "hdc", "-d", "install", "build"}))
        self.assertIn("scripts/test-frontend.cjs", review.command("harmony", "full")[1])

    def test_empty_success_is_incomplete(self):
        with tempfile.TemporaryDirectory() as folder, patch("review.executable", return_value="node"), \
                patch("review.subprocess.run", return_value=Mock(returncode=0)):
            root = Path(folder)
            self.assertEqual(review.execute(root, root, "harmony", "full")["state"], "incomplete")


class ReadingTests(unittest.TestCase):
    def test_ui_trees_filter_the_selected_application(self):
        xml = ('<hierarchy><node class="android.view.View" package="wrong" text="other" bounds="[0,1][22,2]"/>'
               '<node class="android.view.View" package="sample" text="match" bounds="[0,3][22,4]"/></hierarchy>')
        self.assertEqual([n.y for n in view.parse(xml, "android", "sample")], [3])
        native = {"attributes": {"type": "TextArea", "text": "", "bounds": "[0,4][45,40]", "focused": "true"}}
        self.assertTrue(next(view.parse(json.dumps(native), "harmony", "sample")).focused)

    def test_accessibility_label_is_not_a_draft(self):
        xml = ('<hierarchy><node class="EditText" package="sample" content-desc="编辑" text="" '
               'bounds="[0,1][1,2]"/></hierarchy>')
        self.assertEqual(next(view.parse(xml, "android", "sample")).text, "")
        node = {"attributes": {"type": "TextArea", "accessibilityText": "编辑", "bounds": "[0,1][1,2]"}}
        with self.assertRaises(KeyError):
            next(view.parse(json.dumps(node), "harmony", "sample"))
        node["attributes"]["text"] = "示例"
        self.assertEqual(next(view.parse(json.dumps(node), "harmony", "sample")).text, "示例")

    @patch("observe.time.sleep")
    def test_nothing_written_from_messages_or_draft(self, _):
        for android in (True, False):
            device = Mock(family="android" if android else "harmony")
            device.foreground.side_effect = [True, True, False]
            device.frame.return_value = frame(android=android, draft="未发送的样例")
            result = view.measure(device, 23, True)
            self.assertTrue(result["consistent"])
            self.assertEqual(len(result["samples"]), 4)
            self.assertNotIn("样例", json.dumps(result, ensure_ascii=False))
            device.home.assert_called_once()
            device.launch.assert_called_once()

    def test_do_not_background_a_populated_or_focused_editor(self):
        for page in (frame(draft="sample"), frame(focused=True), frame(y=2)):
            device = Mock()
            device.frame.return_value = page
            with self.assertRaises(ValueError):
                view.measure(device, 15, False)
            device.home.assert_not_called()

    @patch("observe.time.sleep")
    def test_tail_needs_matching_body_and_title(self, _):
        for new in (frame(y=2, tail=True), frame(title="another", tail=True)):
            device = Mock(family="android")
            device.foreground.side_effect = [True, True, False]
            device.frame.side_effect = [frame(tail=True), new, new, new, new]
            self.assertFalse(view.measure(device, 10, False)["consistent"])

    def test_reflow_missing_anchor_and_changed_mode(self):
        self.assertEqual(frame().compare(frame(170))["dy_px"], [10])
        self.assertEqual(frame().compare(frame(170))["stable"], 0)
        self.assertEqual(frame().compare(frame(260))["dy_px"], [None])
        self.assertFalse(frame().compare(frame(tail=True))["position_mode_same"])
        self.assertFalse(frame().compare(view.Frame([]))["reader"])


if __name__ == "__main__":
    unittest.main()
