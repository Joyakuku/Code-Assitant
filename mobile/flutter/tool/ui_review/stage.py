"""Prepare a fresh, non-networked UI-review project. Never build or install here."""

from pathlib import Path
import shutil
import tempfile


SOURCE = Path(__file__).resolve().parents[2]
ROOT = SOURCE.parents[1]
SCRATCH = ROOT / ".tmp"
PACKAGE = "io.github.try2love.code_assistant"
APP_ID = PACKAGE + ".preview.unifiedqa"

# A standalone Flutter host. No native gateway, method channels, background
# workers, file providers or release signing configuration enter this project.
GRADLE = """plugins {
    id("com.android.application")
    id("kotlin-android")
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "@namespace@"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = JavaVersion.VERSION_17.toString() }
    defaultConfig {
        applicationId = "@app_id@"
        minSdk = 26
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }
    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}
flutter { source = "../.." }
"""

MANIFEST = """<manifest xmlns:android="http://schemas.android.com/apk/res/android"
    xmlns:tools="http://schemas.android.com/tools">
    <uses-permission android:name="android.permission.INTERNET" tools:node="remove"/>
    <application android:label="UI 验收" android:icon="@drawable/code_assistant"
        android:allowBackup="false" android:usesCleartextTraffic="false">
        <activity android:name=".MainActivity" android:exported="true"
            android:launchMode="singleTop" android:taskAffinity=""
            android:theme="@style/LaunchTheme" android:hardwareAccelerated="true"
            android:windowSoftInputMode="adjustResize"
            android:configChanges="orientation|keyboardHidden|keyboard|screenSize|smallestScreenSize|locale|layoutDirection|fontScale|screenLayout|density|uiMode">
            <meta-data android:name="io.flutter.embedding.android.NormalTheme"
                android:resource="@style/NormalTheme"/>
            <intent-filter>
                <action android:name="android.intent.action.MAIN"/>
                <category android:name="android.intent.category.LAUNCHER"/>
            </intent-filter>
        </activity>
        <meta-data android:name="flutterEmbedding" android:value="2"/>
    </application>
</manifest>
"""


def checked(path: Path, base: Path = ROOT) -> Path:
    if (not path.is_relative_to(base) or ".." in path.parts or
            path.resolve(strict=True) != path or path.is_symlink()):
        raise ValueError("Only regular in-tree review inputs are allowed")
    return path


def empty_project(root: Path, scratch: Path) -> Path:
    checked(root, scratch)
    if root == scratch or any(root.iterdir()):
        raise FileExistsError("Expected a fresh review directory")
    project = root / "mobile/flutter"
    project.mkdir(parents=True, exist_ok=False)
    return project


def prepare(root: Path) -> Path:
    """Populate only a newly allocated directory. No current checkout or index is edited."""
    project = empty_project(root, SCRATCH)
    assets = (
        "drawable/code_assistant.xml", "drawable/launch_background.xml",
        "drawable-v21/launch_background.xml", "values/styles.xml", "values-night/styles.xml",
    )
    paths = [
        ".metadata", "pubspec.yaml", "pubspec.lock", "THIRD_PARTY_NOTICES.md",
        "analysis_options.yaml", "tool/ui_review/review.dart", "test/ui_review_test.dart",
        "test/fixture.dart", "test/project_fixture.dart", "test/file_fixture.dart",
        "test/control_fixture.dart", "test/archive_fixture.dart",
        "android/settings.gradle.kts", "android/build.gradle.kts", "android/gradle.properties",
        "android/gradle/wrapper/gradle-wrapper.properties",
        *("android/app/src/main/res/" + item for item in assets),
        *(item.relative_to(SOURCE) for item in (SOURCE / "assets").glob("*.png")),
        *(item.relative_to(SOURCE) for item in (SOURCE / "lib").rglob("*.dart")),
    ]
    for name in paths:
        src = checked(SOURCE / name, SOURCE)
        # The copied application remains byte-identical. The default entry
        # deliberately cannot start production if --target was omitted.
        dest = project / ("lib/review_app.dart" if name == Path("lib/main.dart") else name)
        dest.parent.mkdir(exist_ok=True, parents=True)
        shutil.copyfile(src, dest)
    # This APK is a standalone synthetic viewer. The integration_test host
    # plugin only belongs to the separate instrumented emulator project.
    pubspec = project / "pubspec.yaml"
    definition = pubspec.read_text("utf8")
    dependency = "  integration_test:\n    sdk: flutter\n"
    if definition.count(dependency) != 1:
        raise ValueError("Unexpected integration_test dependency in review project")
    pubspec.write_text(definition.replace(dependency, ""), "utf8")
    (project / "lib/main.dart").write_text("export 'review_app.dart' show AssistantApp;\n", "utf8")
    app = project / "android/app"
    (app / "build.gradle.kts").write_text(
        GRADLE.replace("@namespace@", PACKAGE).replace("@app_id@", APP_ID), "utf8"
    )
    main = app / "src/main"
    (main / "AndroidManifest.xml").write_text(MANIFEST, "utf8")
    kotlin = main / "kotlin" / PACKAGE.replace(".", "/")
    kotlin.mkdir(parents=True)
    (kotlin / "MainActivity.kt").write_text(
        f"package {PACKAGE}\n\nclass MainActivity : io.flutter.embedding.android.FlutterActivity()\n",
        "utf8",
    )
    return project


if __name__ == "__main__":
    SCRATCH.mkdir(exist_ok=True)
    print(prepare(Path(tempfile.mkdtemp(prefix="ui-review-android-", dir=checked(SCRATCH)))))
