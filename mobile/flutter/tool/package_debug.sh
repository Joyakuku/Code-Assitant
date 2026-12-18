#!/usr/bin/env bash
# Always rebuild the production entry after preview or integration testing.
set -euo pipefail
cd "$(dirname "$0")/.."
out=../../.tmp/android-preview
apk=build/app/outputs/flutter-apk/app-debug.apk
signer="${ANDROID_HOME:?Set ANDROID_HOME}/build-tools/${BUILD_TOOLS_VERSION:-35.0.0}/apksigner"
mkdir -p "$out"
scratch=$(mktemp -d "$out/.check.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT

flutter build apk --no-pub --debug --target-platform android-arm64 -t lib/main.dart
"$signer" verify --verbose "$apk" | tee "$scratch/signature"
grep -Fq 'Verified using v2 scheme (APK Signature Scheme v2): true' "$scratch/signature"
unzip -tq "$apk"
unzip -Z1 "$apk" > "$scratch/files"
grep -Fx lib/arm64-v8a/libbridge_tsnet.so "$scratch/files"
grep -Fx lib/arm64-v8a/libflutter.so "$scratch/files"
for resource in index.html frame.html render.js compat.js mermaid-renderer.js mermaid-render-frame.js vendor/katex/katex.min.js vendor/katex/katex.min.css vendor/katex/fonts/KaTeX_Main-Regular.woff2 vendor/mermaid/mermaid.min.js vendor/katex/LICENSE vendor/mermaid/LICENSE; do
  grep -Fxq "assets/reading/$resource" "$scratch/files"
done
if grep -E '^lib/' "$scratch/files" | grep -Ev '^lib/arm64-v8a/'; then
  echo "Unexpected ABI" >&2
  exit 1
fi
unzip -p "$apk" assets/flutter_assets/kernel_blob.bin > "$scratch/kernel"
grep -aFq 'code_assistant/private' "$scratch/kernel"
if grep -aEq 'studio[.]demo[.]ts[.]net|test/network_preview[.]dart|DeviceStartupFixture|StartupFixture|test/startup_preview[.]dart|DeviceUsageFixture|test/usage_(preview|fixture)[.]dart|test/(queue|receipt|document|directory|quotes|outbox|position)_preview[.]dart|RootFeedFixture|test/root_feed_fixture[.]dart|ObservedQueue|test/queue_follow_fixture[.]dart|RailFixture|test/rail_fixture[.]dart|ChildFeedFixture|test/child_feed_fixture[.]dart|SideResumeFixture|test/side_resume_(preview|fixture)[.]dart|ParkFixture|TabFixture|DocumentFixture|test/document_fixture[.]dart|PickerFixture|test/picker_(preview|fixture)[.]dart|CreationFixture|test/creation_(preview|fixture)[.]dart|ThumbnailFixture|test/thumbnail_(preview|fixture)[.]dart|TailFixture|test/tail_(preview|fixture)[.]dart|BodyFixture|test/body_(preview|fixture)[.]dart|test/storage_preview[.]dart|PREVIEW_VERIFIED|DevicePreviewFixture|WslFixture|test/wsl_(preview|fixture)[.]dart|DesktopFixture|test/desktop_fixture[.]dart|PreviewFixture|test/preview_fixture[.]dart|test/live_preview[.]dart|ProcessFixture|test/process_(preview|fixture)[.]dart|FoldingFixture|test/folding_(preview|fixture)[.]dart|WindowMediaFixture|WindowFixture|test/window_(preview|fixture)[.]dart|DeltaFixture|test/delta_fixture[.]dart|TurnFixture|test/turn_(preview|fixture)[.]dart|AlertFixture|test/alert_(preview|fixture)[.]dart|TerminalFixture|test/terminal_(preview|fixture)[.]dart|SideReplyFixture|SideFixture|test/side_(reply_fixture|preview|fixture)[.]dart|DeepSessionFixture|DeepFixture|test/deep_(session_fixture|preview|fixture)[.]dart|ProjectFixture|ReplyFixture|test/reply_fixture[.]dart|test/reading_demo[.]dart|RESUME_OK|test/resume_preview[.]dart|TransferFixture|test/transfer_(preview|fixture)[.]dart|ArchiveFixture|test/archive_fixture[.]dart|ControlFixture|test/control_fixture[.]dart|FileFixture|test/file_fixture[.]dart|test/preview[.]dart|test/project_fixture[.]dart' "$scratch/kernel"; then
  echo "Unexpected test marker in debug build" >&2
  exit 1
fi
cp "$apk" "$scratch/Code-Assitant-arm64-debug.apk"
mv "$scratch/Code-Assitant-arm64-debug.apk" "$out/"
(cd "$out" && sha256sum Code-Assitant-arm64-debug.apk > SHA256SUMS && sha256sum -c SHA256SUMS && cat SHA256SUMS)
