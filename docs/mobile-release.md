# 发布 Android 和鸿蒙安装包

[安装与连接](getting-started.md) · [GitHub Releases](https://github.com/Joyakuku/Code-Assitant/releases)

在 Linux 上用干净的发布提交构建。运行 [Android](../mobile/flutter/README.md#构建) 和 [鸿蒙](../mobile/harmony/README.md#构建与验证) 的对应检查。GitHub 标签描述整套发行物，各端应用版本独立。重新构建移动端发布包前递增 Android 的构建号和鸿蒙的 `versionCode`。鸿蒙 `versionName` 与根目录 `package.json` 保持一致。v0.9.1 对应 Android 0.1.0（2）和 HarmonyOS 2.2.3（144）。

仅更新网关时可以沿用上一版已核验的移动端附件，版本号、签名和文件散列保持不变。标签保留对应移动端源码，发行说明标注原版本。每次新标签都要生成独立清单。用户操作见[私网更新](private-releases.md)与[网关迁移](gateway-upgrade.md)。

## 独立产品与主线索引

主线 vX.Y.Z 是唯一 Latest。兼容客户端继续从同一标签读取完整附件和两套签名清单。Linux 和 Windows 原生包在平台页和主线使用相同的字节。Windows 便携包保留原平台标签及文件，两个摘要写入主线签名说明，原生包来源另见 v2 清单。平台页不设 Latest，不移动已经公开的标签。

Android 和鸿蒙在 mobile-vX.Y.Z 合发，标签表示关联的主线批次。应用各自按版本与构建号判断更新。只在移动端发生变化或首次建立联合下载页时发布。复制已签名批次的同版文件前，逐一核对原始摘要与包身份。应用签名和更新索引签名分开验证。鸿蒙设备专用材料不得公开。

发布前核对主线草稿的四个兼容包、SHA256SUMS 和所有获准原生包。签名后将对应清单及签名同步到产品页。先核验各产品页，再将主线设为 Latest。macOS 完整链路尚未验收，暂不建发行标签或原生清单项。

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
cp mobile/flutter/build/app/outputs/apk/release/app-release-unsigned.apk "$out/Code-Assitant-Android-unsigned.apk"
python3 -B scripts/release.py archive "$out"
python3 -B scripts/check-artifact-privacy.py "$out"/*.apk "$out"/*.hap "$out"/*.zip
python3 -B scripts/release.py checksums "$out" --tag "$TAG" --commit "$(git rev-parse HEAD)"
(cd "$out" && sha256sum -c SHA256SUMS)
```

Android 发布构建让 Flutter 重新生成插件注册表，避免带入调试环境的集成测试插件。核对包名、两种 ABI、版本号和签名证书。首次公开 APK 的签名证书 SHA-256 为 `673fe0b48847a15c9d20fb6d4fd442a9f7f191e09af6decf1f106e5fcab991df`。签名不符时先检查原密钥。鸿蒙只上传上述构建脚本输出的未签名 HAP，禁止上传绑定私有设备的调试包、描述文件或签名资料。

## 发布与复核

[签名任务](../.github/workflows/release.yml)只从 main 运行。首次配置 release-manifest 环境，限定 main 分支，独立的 Ed25519 清单私钥保存为 UPDATE_MANIFEST_KEY。公钥同时固定在网关和双端。密钥轮换先在旧密钥签发的版本加入新公钥和编号，再切换签名。未验证的公钥不能通过下载清单引入。

核对 main、轻量标签和发布提交完全相同。`gateway-version.json` 的 tag 必须对应目标版本。网关发布序号按主版本乘一百万、次版本乘一千再加修订号计算。核对 APK 证书、包名、版本、两种 ABI、HAP 元数据和网关资源后，上传四个公开安装文件、SHA256SUMS 和审核清单内的原生包。未签名 APK 供原调试签名渠道在本机签名，不能直接安装。设备专用签名文件、原签名参考和工具目录留在本机。

```bash
repo=Joyakuku/Code-Assitant
commit=$(git rev-parse HEAD)
gh release create "$TAG" --repo "$repo" --verify-tag --draft --title "Code Assitant $TAG" --notes-file "$out/notes.md" "$out"/Code-Assitant-* "$out/SHA256SUMS"
gh release view "$TAG" --repo "$repo" --json body --template '{{.body}}' > "$out/reviewed.txt"
inventory=$(cat "$out/SHA256SUMS" "$out/reviewed.txt" | sha256sum | cut -d' ' -f1)
gh workflow run release.yml --repo "$repo" --ref main -f tag="$TAG" -f inventory="$inventory"
```

发行说明使用不含本机信息的纯文本。工作流复核所选草稿和摘要，签署原始清单字节并附上 update.json 与 update.json.sig。签名任务成功后，下载草稿并独立复核。范围、标签、签名、兼容协议或审核出现异常时保留草稿。经本次发布授权和验证后才公开，再从公开地址复下载。

```bash
gh release download "$TAG" --repo "$repo" --dir "$out/review"
python3 -B scripts/release.py verify "$out/review" --tag "$TAG" --commit "$commit" --notes "$out/reviewed.txt"
gh release edit "$TAG" --repo "$repo" --draft=false --latest
gh release download "$TAG" --repo "$repo" --dir "$out/public"
python3 -B scripts/release.py verify "$out/public" --tag "$TAG" --commit "$commit" --notes "$out/reviewed.txt"
```

已发布文件不原地替换。公开后出现问题时停止继续分发问题版本，已迁移的网关按[回退步骤](gateway-upgrade.md)恢复旧版本，移动端使用同证书和更高构建号发布修复。

### Windows 便携版

用 `windows-vX.Y.Z` 独立发行版分发 `Code-Assitant-vX.Y.Z-Windows-x64.zip` 和同名 `.sha256`。验收解压包并逐字节复核草稿后，将一行 `Windows-x64-SHA256: <64 位小写十六进制摘要>` 写进对应正式版说明。自 v0.12.3 起，另写一行打包脚本输出的 `Windows-native-SHA256: <64 位小写十六进制摘要>`，在 Windows 上复算解压后 `gateway/native` 完整目录摘要。两行分别授权安装包和已登记的桌面接入组件，必须纳入签名前的人工审核。发布前确认签名清单中的摘要与预发行版下载一致。先公开便携包，再公开正式版。缺失或重复摘要均不可自动安装。便携包不加入正式版附件和原生候选列表。
