# 发布 Android 和鸿蒙安装包

[安装与连接](getting-started.md) · [GitHub Releases](https://github.com/Joyakuku/Code-Assitant/releases)

在 Linux 上用干净的发布提交构建。运行 [Android](../mobile/flutter/README.md#构建) 和 [鸿蒙](../mobile/harmony/README.md#构建与验证) 的对应检查。GitHub 标签描述整套发行物，各端应用版本独立。重新构建移动端发布包前递增 Android 的构建号和鸿蒙的 `versionCode`。鸿蒙 `versionName` 与根目录 `package.json` 保持一致。v0.9.1 对应 Android 0.1.0（2）和 HarmonyOS 2.2.3（144）。

仅更新网关的版本可以沿用上一版已核验的移动端附件。此时保持应用版本号、签名和文件散列不变，标签保留对应的移动端源码，发行说明标注原版本。跳过重建，校验原文件后按[发布与复核](#发布与复核)上传三个同名附件，保持 README 的下载入口有效。

## 准备文件

在仓库根目录执行。按本次版本设置 `TAG`、`ANDROID_BUILD`，并将 `HARMONY_TOOLS` 指向 HarmonyOS Command Line Tools 根目录。Android 继续使用首次公开发行时的 PKCS12 密钥和密码文件，二者只在本机保存并另作安全备份。密钥丢失会影响已有安装的覆盖升级。

```bash
set -euo pipefail
: "${TAG:?}" "${ANDROID_BUILD:?}" "${HARMONY_TOOLS:?}" "${ANDROID_HOME:?}"
out="$PWD/.tmp/releases/$TAG"
keys="$PWD/.local/signing/code-assitant-android"
tools="$ANDROID_HOME/build-tools/35.0.0"
mkdir -p "$PWD/.tmp/releases"
mkdir "$out"
(
  cd mobile/flutter
  flutter pub get
  tool/build_tsnet.sh
  flutter build apk --release --target-platform android-arm64,android-x64 \
    --build-number "$ANDROID_BUILD" -t lib/main.dart
)
apk="$out/Code-Assitant-Android.apk"
"$tools/apksigner" sign --ks "$keys/release.p12" --ks-key-alias code-assitant \
  --ks-pass "file:$keys/password" --v4-signing-enabled false --out "$apk" \
  mobile/flutter/build/app/outputs/apk/release/app-release-unsigned.apk
"$tools/apksigner" verify --verbose --print-certs "$apk"
"$tools/zipalign" -c -P 16 4 "$apk"
"$tools/aapt" dump badging "$apk" | grep -E '^package:|^native-code:'
python3 -B scripts/build-mobile-harmony.py --tools "$HARMONY_TOOLS" --output-dir "$out/build"
cp "$out"/build/*-HarmonyOS-unsigned.hap "$out/Code-Assitant-HarmonyOS-arm64-unsigned.hap"
python3 -B scripts/check-artifact-privacy.py "$out"/*.apk "$out"/*.hap
(cd "$out" && sha256sum *.apk *.hap > SHA256SUMS && sha256sum -c SHA256SUMS)
```

Android 发布构建让 Flutter 重新生成插件注册表，避免带入调试环境的集成测试插件。核对包名、两种 ABI、版本号和签名证书。首次公开 APK 的签名证书 SHA-256 为 `673fe0b48847a15c9d20fb6d4fd442a9f7f191e09af6decf1f106e5fcab991df`。签名不符时先检查原密钥。鸿蒙只上传上述构建脚本输出的未签名 HAP，禁止上传绑定私有设备的调试包、描述文件或签名资料。

## 发布与复核

在获得当次发布授权后，确认目标仓库、发布提交和新标签。把版本说明写入 `$out/notes.md`，注明安装条件、变化和未做的设备验证。先推送新标签并上传草稿，只选三个公开附件。

```bash
repo=Joyakuku/Code-Assitant
git tag "$TAG" HEAD
git push origin "refs/tags/$TAG"
gh release create "$TAG" --repo "$repo" --verify-tag --draft \
  --title "Code Assitant $TAG" --notes-file "$out/notes.md" \
  "$out/Code-Assitant-Android.apk" "$out/Code-Assitant-HarmonyOS-arm64-unsigned.hap" "$out/SHA256SUMS"
gh release view "$TAG" --repo "$repo" --json tagName,isDraft,assets
```

核对草稿的附件名称、大小、SHA-256 和版本说明。确认发布为最新正式版后执行以下命令。README 使用 `releases/latest/download/` 和固定文件名，更新版本时继续使用相同文件名。旧版本保留原附件。

```bash
gh release edit "$TAG" --repo "$repo" --draft=false --latest
gh release download --repo "$repo" --dir "$out/check" --pattern 'Code-Assitant-*' --pattern SHA256SUMS
cmp "$out/SHA256SUMS" "$out/check/SHA256SUMS"
(cd "$out/check" && sha256sum -c SHA256SUMS)
```

此流程更新 GitHub 下载入口。设备端仍由用户下载并安装，网关不代为推送或安装应用。
