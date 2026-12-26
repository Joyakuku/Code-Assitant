#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
serial=${CODE_ASSISTANT_EMULATOR:?Use an isolated Android emulator}
[[ "$serial" =~ ^emulator-[0-9]+$ ]]
device() { adb -s "$serial" "$@"; }
[[ "$(device shell getprop ro.kernel.qemu | tr -d '\r')" == 1 ]]
out=../../.tmp/android-preview
mkdir -p "$out"
flutter build apk --no-pub --debug --target-platform android-x64 -t test/preview.dart
device install -r build/app/outputs/flutter-apk/app-debug.apk
device shell am start -S -n io.github.try2love.code_assistant.preview/io.github.try2love.code_assistant.MainActivity
sleep 5
capture() { sleep 2; device exec-out screencap -p > "$out/$1.png"; }
rotation=$(device shell settings get system user_rotation | tr -d '\r')
auto=$(device shell settings get system accelerometer_rotation | tr -d '\r')
night=$(device shell cmd uimode night | tr -d '\r' | awk '{print $NF}')
restore() {
  device shell wm size reset
  device shell wm density reset
  device shell cmd uimode night "$night"
  device shell settings put system user_rotation "$rotation"
  device shell settings put system accelerometer_rotation "$auto"
}
trap restore EXIT
device shell settings put system accelerometer_rotation 0
device shell settings put system user_rotation 0
device shell cmd uimode night no
capture light
device shell cmd uimode night yes
capture dark
device shell cmd uimode night no
device shell wm size 1920x1200
device shell wm density 240
capture tablet
