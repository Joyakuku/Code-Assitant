#!/usr/bin/env bash
set -eu
umask 077
cd "$(dirname "$0")/../../../.."
root=$PWD
out=$root/.tmp/recovery-lab
mkdir -p "$out"
stage=$(mktemp -d "$out/build.XXXXXXXX")
git ls-files -z --cached --others --exclude-standard mobile/flutter mobile/shared | tar --null -T - -cf - | tar -xf - -C "$stage"
src=$root/mobile/flutter
cd "$stage/mobile/flutter"
cp "$src"/android/{gradlew,local.properties} android/
cp "$src"/android/gradle/wrapper/gradle-wrapper.jar android/gradle/wrapper/
cp -a "$src"/android/app/src/main/jniLibs android/app/src/main/
python3 tool/recovery_lab/stage.py
flutter pub get --offline
flutter analyze --no-pub test/recovery_lab.dart lib/transport.dart
flutter build apk --release --target-platform android-arm64,android-x64 --no-pub -t test/recovery_lab.dart
cp build/app/outputs/flutter-apk/app-release.apk "$out/recovery.apk"
