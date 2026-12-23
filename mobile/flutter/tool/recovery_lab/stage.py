"""Stage only the throwaway Android project. No experiment hooks ship in the app."""
from pathlib import Path
import shutil

base = "io.github.try2love.code_assistant"
pkg = base + ".recoverylab"
if Path.cwd().parents[2].name != "recovery-lab" or not Path.cwd().parents[1].name.startswith("build."):
    raise SystemExit("Use build.sh in a disposable checkout")


def replace(path, old, new):
    p = Path(path)
    data = p.read_text()
    if data.count(old) != 1:
        raise SystemExit(f"Unexpected source in {path}")
    p.write_text(data.replace(old, new))


shutil.copyfile("tool/recovery_lab/entry.dart.in", "test/recovery_lab.dart")
replace("pubspec.yaml", "  integration_test:\n    sdk: flutter\n", "")
replace("android/app/build.gradle.kts", f'applicationId = "{base}"',
        f'applicationId = "{pkg}"')
replace("android/app/build.gradle.kts", "    defaultConfig {",
        '    buildTypes.getByName("release") { signingConfig = signingConfigs.getByName("debug") }\n    defaultConfig {')
manifest = "android/app/src/main/AndroidManifest.xml"
replace(manifest, 'android:label="Code Assitant"', 'android:label="CA Recovery Lab"')
replace(manifest, 'android:name=".MainActivity"',
        f'android:name="{base}.MainActivity" android:permission="android.permission.DUMP"')
replace(manifest, 'android:name=".SessionSyncService"', f'android:name="{base}.SessionSyncService"')
replace(manifest, '    <uses-permission android:name="android.permission.REQUEST_INSTALL_PACKAGES"/>', '')
kt = Path("android/app/src/main/kotlin", *base.split("."), "MainActivity.kt")
replace(kt, "        detached = false", """
        check(packageName == "io.github.try2love.code_assistant.recoverylab")
        MethodChannel(engine.dartExecutor.binaryMessenger, "lab/report").setMethodCallHandler { call, result ->
            when (call.method) {
                "target" -> result.success(intent.getStringExtra("target") ?: "")
                "report" -> {
                    val value = call.arguments as String
                    if (value.matches(Regex("[a-zA-Z0-9 ]{1,130}"))) {
                        if (samples.size >= 400) samples.removeFirst()
                        samples.addLast(value)
                    }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        detached = false""")
replace(kt, "    override fun onResume() {", """
    private val samples = java.util.ArrayDeque<String>()
    private var stops = 0
    private var resumes = 0
    private var hiddenAt = 0L
    private var duration = 0L
    override fun dump(prefix: String, fd: java.io.FileDescriptor?, writer: java.io.PrintWriter, args: Array<out String>?) {
        writer.println("RECOVERY state $stops $resumes $duration")
        for (value in samples) writer.println("RECOVERY $value")
    }
    override fun onResume() {
        resumes++
        if (hiddenAt > 0) duration = android.os.SystemClock.elapsedRealtime() - hiddenAt""")
replace(kt, "    override fun onStop() {", """    override fun onStop() {
        stops++
        hiddenAt = android.os.SystemClock.elapsedRealtime()""")

# Test-only generation receipt, captured before the OS grant is released.
replace(kt, '                "target" -> result.success(intent.getStringExtra("target") ?: "")', '''
                "target" -> result.success(intent.getStringExtra("target") ?: "")
                "paired" -> result.success(intent.getBooleanExtra("paired", false))
                "receipt" -> {
                    val expected = call.argument<Number>("id")?.toLong()
                    val valid = foreground && expected != null && expected == returnedGeneration
                    returnedGeneration = null
                    result.success(valid)
                }''')
replace(kt, "    private var stops = 0", """    private var activeGeneration: Long? = null
    private var returnedGeneration: Long? = null
    private var activeHost = ""
    private var stops = 0""")
replace(kt, "                if (accepted) cancelSyncDeadline()", """                if (accepted) {
                    activeGeneration = generation
                    activeHost = host
                    cancelSyncDeadline()
                }""")
replace(kt, "        sync.resumed()", """        returnedGeneration = activeGeneration?.takeIf { sync.permitsAlert(activeHost, it) }
        activeGeneration = null
        activeHost = ""
        sync.resumed()""")
with Path("lib/transport.dart").open("a") as f:
    f.write("\n" + Path("tool/recovery_lab/handoff.dart.in").read_text())
