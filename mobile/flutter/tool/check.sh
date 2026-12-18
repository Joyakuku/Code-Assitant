#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
flutter pub get
flutter analyze --no-pub
flutter test --no-pub -r expanded
tool/check_node.sh
tool/build_tsnet.sh
if [[ -n "${CODE_ASSISTANT_EMULATOR:-}" ]]; then
  [[ "$CODE_ASSISTANT_EMULATOR" =~ ^emulator-[0-9]+$ ]]
  [[ "$(adb -s "$CODE_ASSISTANT_EMULATOR" shell getprop ro.kernel.qemu | tr -d '\r')" == 1 ]]
  flutter test --no-pub -d "$CODE_ASSISTANT_EMULATOR" integration_test/chat_test.dart
  tool/check_resume.sh
fi
tool/package_debug.sh
