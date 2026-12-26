"""Run with python -B -m unittest discover -s tool/ui_review."""

from pathlib import Path
import tempfile
import unittest
import xml.etree.ElementTree as ET

import stage


class ReviewProjectTest(unittest.TestCase):
    def test_only_synthetic_host_and_no_production_entry(self):
        stage.SCRATCH.mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(dir=stage.SCRATCH, prefix="ui-review-check-") as directory:
            root = Path(directory)
            project = stage.prepare(root)
            with self.assertRaises(FileExistsError):
                stage.prepare(root)
            self.assertEqual(
                (project / "lib/review_app.dart").read_bytes(),
                (stage.SOURCE / "lib/main.dart").read_bytes(),
            )
            self.assertNotIn("main(", (project / "lib/main.dart").read_text("utf8"))
            self.assertTrue((project / "test/ui_review_test.dart").is_file())
            self.assertTrue((project / "tool/ui_review/review.dart").is_file())
            self.assertNotIn("integration_test:", (project / "pubspec.yaml").read_text("utf8"))
            self.assertIn("integration_test:", (stage.SOURCE / "pubspec.yaml").read_text("utf8"))
            self.assertIn("flutter_test:", (project / "pubspec.yaml").read_text("utf8"))
            android = project / "android"
            app = android / "app"
            declaration = f'applicationId = "{stage.APP_ID}"'
            self.assertIn(declaration, (app / "build.gradle.kts").read_text("utf8"))
            self.assertNotIn(declaration, (stage.SOURCE / "android/app/build.gradle.kts").read_text("utf8"))
            self.assertFalse((android / "local.properties").exists())
            self.assertFalse(list(android.rglob("*.so")))
            host, = android.rglob("*.kt")
            self.assertEqual(
                host.read_text("utf8").strip().splitlines()[-1],
                "class MainActivity : io.flutter.embedding.android.FlutterActivity()",
            )
            manifest = ET.parse(app / "src/main/AndroidManifest.xml")
            self.assertFalse(manifest.findall("application/service"))
            self.assertFalse(manifest.findall("application/provider"))
            permission, = manifest.findall("uses-permission")
            self.assertEqual(permission.get("{http://schemas.android.com/apk/res/android}name"),
                             "android.permission.INTERNET")
            self.assertEqual(permission.get("{http://schemas.android.com/tools}node"), "remove")


if __name__ == "__main__":
    unittest.main()
