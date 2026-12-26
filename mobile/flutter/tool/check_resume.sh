#!/usr/bin/env bash
# Run only on the dedicated emulator. Both launches use the synthetic transport.
set -euo pipefail
cd "$(dirname "$0")/.."
serial=${CODE_ASSISTANT_EMULATOR:?Use the isolated emulator}
[[ "$serial" =~ ^emulator-[0-9]+$ ]]
device() { adb -s "$serial" "$@"; }
[[ "$(device shell getprop ro.kernel.qemu | tr -d '\r')" == 1 ]]
app=io.github.try2love.code_assistant.preview
flutter build apk --no-pub --debug --target-platform android-x64 -t test/resume_preview.dart
device install -r build/app/outputs/flutter-apk/app-debug.apk
previous=''
for state in STAGED_OK RESUME_OK; do
  device shell am force-stop "$app"
  device shell am start -W -n "$app/io.github.try2love.code_assistant.MainActivity" >/dev/null
  pid=$(device shell pidof "$app" | tr -d '\r')
  [[ -n "$pid" && "$pid" != "$previous" ]]
  previous=$pid
  for ((i=0;i<60;i++)); do
    logs=$(device logcat -d --pid="$pid" -s flutter)
    if grep -Fq "$state pid=$pid" <<<"$logs"; then break; fi
    if grep -Fq 'RESUME_FAILED' <<<"$logs"; then echo "$logs"; exit 1; fi
    sleep 1
  done
  expected=200
  if [[ "$state" == RESUME_OK ]]; then expected=304; fi
  active=1
  if [[ "$state" == RESUME_OK ]]; then active=0; fi
  resumed=false
  if [[ "$state" == RESUME_OK ]]; then resumed=true; fi
  grep -F "STARTUP_VERIFIED $resumed pid=$pid" <<<"$logs"
  grep -F "ACCOUNTS_VERIFIED $resumed pid=$pid" <<<"$logs"
  grep -F "EDIT_VERIFIED $resumed pid=$pid" <<<"$logs"
  grep -F "RETAINED_VERIFIED $resumed pid=$pid" <<<"$logs"
  grep -F "STYLE_VERIFIED $resumed pid=$pid" <<<"$logs"
  grep -F "LOCKED_VERIFIED $resumed pid=$pid" <<<"$logs"
  grep -F "ACCESS_VERIFIED $resumed pid=$pid" <<<"$logs"
  grep -F "DIRECTORY_VERIFIED $resumed pid=$pid" <<<"$logs"
  grep -F "USAGE_VERIFIED $active pid=$pid" <<<"$logs"
  grep -F "PREVIEW_VERIFIED $expected pid=$pid" <<<"$logs"
  grep -F "$state pid=$pid" <<<"$logs"
done
