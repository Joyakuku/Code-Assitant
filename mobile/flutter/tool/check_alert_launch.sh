#!/usr/bin/env bash
# API 30 dedicated emulator only. Real Android notifications, synthetic gateway.
set -euo pipefail
cd "$(dirname "$0")/.."
serial=${CODE_ASSISTANT_EMULATOR:?Use the isolated emulator}
[[ "$serial" =~ ^emulator-[0-9]+$ ]]
device() { adb -s "$serial" "$@"; }
[[ "$(device shell getprop ro.kernel.qemu | tr -d '\r')" == 1 ]]
[[ "$(device shell getprop ro.build.version.sdk | tr -d '\r')" == 30 ]]
app=io.github.try2love.code_assistant.preview
capture() {
  if [[ -n "${ALERT_SHOTS:-}" ]]; then
    device exec-out screencap -p > "$ALERT_SHOTS/notify-$1.png"
  fi
}
wait_for() {
  for ((i=0;i<30;i++)); do
    pid=$(device shell pidof "$app" | tr -d '\r' || true)
    if [[ -n "$pid" ]] && device logcat -d --pid="$pid" -s flutter | grep -F "$1 pid=$pid"; then return; fi
    sleep 1
  done
  echo "Timed out waiting for $1" >&2
  exit 1
}
tap() {
  device shell uiautomator dump /data/local/tmp/code-assistant-alert.xml >/dev/null
  local xy
  xy=$(device exec-out cat /data/local/tmp/code-assistant-alert.xml | python -c '
import re,sys,xml.etree.ElementTree as ET
nodes=[n for n in ET.fromstring(sys.stdin.buffer.read()).iter("node")
       if n.get("package")==sys.argv[1] and sys.argv[2] in [n.get("text"), n.get("content-desc")]]
assert len(nodes)==1, sys.argv[2]
x,y,X,Y=map(int,re.findall("[0-9]+",nodes[0].get("bounds")))
print((x+X)//2,(y+Y)//2)' "$1" "$2")
  read -r x y <<< "$xy"
  device shell input tap "$x" "$y"
}
for other in false true; do
  flutter build apk --no-pub --debug --target-platform android-x64 --dart-define="OTHER_COMPUTER=$other" -t test/alert_launch_preview.dart
  device install -r build/app/outputs/flutter-apk/app-debug.apk
  device shell am force-stop "$app"
  device shell am start -W -n "$app/io.github.try2love.code_assistant.MainActivity" >/dev/null
  wait_for ALERT_POSTED
  first=$pid
  if [[ "$other" == false ]]; then
    device shell input keyevent HOME
    sleep 2
    device shell am kill "$app"
    sleep 1
    if device shell pidof "$app"; then echo 'Process not evicted' >&2; exit 1; fi
  fi
  device shell cmd statusbar expand-notifications
  sleep 1
  capture "tray-$other"
  tap com.android.systemui 'Atlas 回归完成'
  if [[ "$other" == true ]]; then
    sleep 2
    capture switch
    tap "$app" '切换电脑'
  fi
  wait_for ALERT_OPENED
  if [[ "$other" == false ]]; then [[ "$first" != "$pid" ]]; else [[ "$first" == "$pid" ]]; fi
  sleep 1
  capture "opened-$other"
  echo "ALERT_VERIFIED other=$other from=$first to=$pid"
done
