#!/usr/bin/env bash
# Run the production service against a local, network-free Activity on a dedicated API 30 emulator.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "${1:-}" != --build-only ]]; then
    serial=${CODE_ASSISTANT_EMULATOR:?Use the dedicated API 30 emulator}
    [[ "$serial" =~ ^emulator-[0-9]+$ ]]
    device() { adb -s "$serial" "$@"; }
    [[ "$(device shell getprop ro.kernel.qemu | tr -d '\r')" == 1 ]]
    [[ "$(device shell getprop ro.build.version.sdk | tr -d '\r')" == 30 ]]
fi

build="$PWD/build/syncprobe"
main=android/app/src/main
probe=android/app/src/test/syncprobe
pkg=io.github.try2love.code_assistant
app=$pkg.syncprobe
mkdir -p "$build/src/main/"{java,res/drawable}
cp "$probe/build.gradle.kts" "$build/"
cp "$probe/AndroidManifest.xml" "$build/src/main/"
cp "$probe/MainActivity.kt" "$main/kotlin/io/github/try2love/code_assistant/SessionSyncService.kt" \
    "$main/kotlin/io/github/try2love/code_assistant/AlertRoutes.kt" \
    "$main/java/io/github/try2love/code_assistant/SyncHandoff.java" "$build/src/main/java/"
cp "$main/res/drawable/task_alert.xml" "$build/src/main/res/drawable/"
{
    echo 'pluginManagement { repositories { google(); mavenCentral(); gradlePluginPortal() } }'
    echo 'plugins {'
    grep -E 'id\("(com.android.application|org.jetbrains.kotlin.android)"\)' android/settings.gradle.kts
    echo '}'
    echo 'rootProject.name = "syncprobe"'
} > "$build/settings.gradle.kts"
android/gradlew --offline -p "$build" assembleDebug
apk="$build/build/outputs/apk/debug/syncprobe-debug.apk"
[[ -f "$apk" ]]
if [[ "${1:-}" == --build-only ]]; then exit 0; fi

# Refuse to replace or uninstall any pre-existing package.
if device shell pm path "$app" | grep -q '^package:'; then
    echo 'A previous probe is still installed. Use a fresh dedicated emulator.' >&2
    exit 1
fi
device install "$apk" | grep -F Success
trap 'device uninstall "$app" >/dev/null' EXIT
start() { device shell am start -W -n "$app/$pkg.MainActivity" >/dev/null; }
control() { device shell am broadcast -a "probe.$1" -n "$app/$pkg.ProbeControl" >/dev/null; }
logs() { device logcat -d --pid="$pid" -s SyncProbe:I; }
wait_event() {
    for ((i=0; i<70; i++)); do
        if grep -Fq "$1" <<<"$(logs)"; then return; fi
        sleep 0.2
    done
    logs >&2
    return 1
}
wait_service() {
    local state
    for ((i=0; i<70; i++)); do
        state=$(device shell dumpsys activity services "$app")
        if [[ "$1" == running && "$state" == *SessionSyncService* && "$state" == *isForeground=true* ]]; then return; fi
        if [[ "$1" == stopped && "$state" != *SessionSyncService* ]]; then return; fi
        sleep 0.2
    done
    echo "Foreground service did not reach $1" >&2
    return 1
}
start
pid=$(device shell pidof "$app" | tr -d '\r')
[[ "$pid" =~ ^[0-9]+$ ]]
wait_event 'alert receipts verified'
for generation in 1 2 3; do
    wait_event "visible $generation"
    wait_service stopped
    device shell input keyevent HOME
    wait_event "granted $generation"
    wait_service running
    case "$generation" in
        1) start ;;
        2) control stop; wait_event 'stopped user'; wait_service stopped; start ;;
        3) control remove; wait_service stopped ;;
    esac
done
# A configuration change releases the old owner. Only the newly visible
# Activity may hand off to a subsequent service, and a system stop stays final.
start
pid=$(device shell pidof "$app" | tr -d '\r')
[[ "$pid" =~ ^[0-9]+$ ]]
control recreate
wait_event 'old owner detached'
for ((i=0; i<70; i++)); do
    if logs | awk '/old owner detached/ {old=1} old && /visible 1/ {ok=1} END {exit !ok}'; then break; fi
    sleep 0.2
done
[[ "$i" -lt 70 ]]
wait_service stopped
device shell input keyevent HOME
wait_service running
device shell am force-stop "$app"
wait_service stopped
[[ -z "$(device shell pidof "$app" || true)" ]]
start
next=$(device shell pidof "$app" | tr -d '\r')
[[ "$next" =~ ^[0-9]+$ && "$next" != "$pid" ]]
pid=$next
wait_event 'visible 1'
wait_service stopped
echo 'Verified alert receipts, foreground service grant, return, notification stop, task removal, recreation, force-stop and explicit restart with synthetic work.'
