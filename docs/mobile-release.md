# 发布 Android 和鸿蒙安装包

[安装与连接](getting-started.md) · [GitHub Releases](https://github.com/Joyakuku/Code-Assitant/releases)

在 Linux 上从干净的主线发布提交构建。先核对[当前版本与文件](downloads.md)、[Android](../mobile/flutter/README.md#构建)和[鸿蒙](../mobile/harmony/README.md#构建与验证)。只递增发生变更的应用版本和构建号。鸿蒙 `versionName` 与根目录 `package.json` 保持一致。未变更的产品沿用已经验签的原附件，保留来源、版本、签名和文件摘要。

### 单独更新 Android

以 [v0.13.3](https://github.com/Joyakuku/Code-Assitant/releases/tag/v0.13.3) 为例。移动端来源 `mobile-v0.13.3`，主线签名来源 `v0.13.3`。两者的 `mobile/` 内容相同，提交可以不同。Android 构建号从 8 变为 9，鸿蒙仍为 150。

1. 在 mobile 更新 `pubspec.yaml` 和「关于」的版本回退值，验证后合入 main。核对 `gateway-version.json` 的主线标签，保留 `scripts/gateway-candidates.json` 已批准的原生记录。用 `git diff --exit-code mobile-v0.13.3 v0.13.3 -- mobile/` 复查本批来源。
2. 从上次正式标签下载并核验两份签名清单，逐一对照 HAP、Linux 和 Windows 原生包的版本、大小和 SHA-256。将这三个原件复制到新附件目录。只构建 Android 双架构 APK，并由主线生成兼容源码包。切勿重签或替换未升级的其他产品。
3. 移动端草稿放正式 APK、未签名 APK 和原 HAP。主线草稿放四份兼容附件、`SHA256SUMS` 和两个获准原生网关。按下文签名并复下载后，将主线 `update.json` 及其签名原样附到移动端草稿。逐个比较同名文件的摘要。
4. 先公开移动端页并明确指定 `--latest=false`，确认原 Latest 仍在，再公开主线并设为 Latest。用[旧版更新器复核路径](../tests/README.md#单端发行后的更新检查)，记录实际获取的版本。保留全部旧标签，避免改动上一批的产品页。

## 独立产品与主线索引

主线 vX.Y.Z 是唯一 Latest。兼容客户端继续从同一标签读取完整附件和两套签名清单。Linux 和 Windows 原生包在平台页和主线使用相同的字节。Windows 便携包保留原平台标签及文件。同批发布便携包时才在主线签名说明中写入两个摘要，原生包来源另见 v2 清单。平台页不设 Latest，不移动已经公开的标签。

Android 和鸿蒙在 mobile-vX.Y.Z 合发，标签表示关联的主线批次。应用各自按版本与构建号判断更新。只在移动端发生变化或首次建立联合下载页时发布。复制已签名批次的同版文件前，逐一核对原始摘要与包身份。应用签名和更新索引签名分开验证。鸿蒙设备专用材料不得公开。

发布前核对主线草稿的四个兼容包、SHA256SUMS 和所有获准原生包。签名后将对应清单及签名同步到产品页。先核验各产品页，再将主线设为 Latest。macOS 完整链路尚未验收，暂不建发行标签或原生清单项。

## 准备文件

以下示例展示双端重建。按需跳过未变更端的工具检查和构建步骤，改用已核验的原件。在仓库根目录执行。按本次版本设置 `TAG`、`ANDROID_BUILD`，并将 `HARMONY_TOOLS` 指向 HarmonyOS Command Line Tools 根目录。Android 继续使用首次公开发行时的 PKCS12 密钥和密码文件，二者只在本机保存并另作安全备份。密钥丢失会影响已有安装的覆盖升级。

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
# 先把审核清单中的每个原生 ZIP 放入 out，保留官方文件名。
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

发行说明使用不含本机信息的纯文本。工作流复核所选草稿和摘要，签署两份清单的原始字节并附上 `update.json`、`update-v2.json` 及各自的 `.sig`。复核目录只放完整发行附件，说明和日志放在目录外。签名任务成功后，下载草稿并独立复核。范围、标签、签名、兼容协议或审核出现异常时保留草稿。经本次发布授权和验证后才公开，再从公开地址复下载。

```bash
gh release download "$TAG" --repo "$repo" --dir "$out/review"
python3 -B scripts/release.py verify "$out/review" --tag "$TAG" --commit "$commit" --notes "$out/reviewed.txt"
python3 -B scripts/native_inventory.py verify "$out/review"
```

复核主线草稿后，先完成本批涉及的产品页附件比对与公开，确认产品页没有改变 Latest。再执行以下命令。

```bash
gh release edit "$TAG" --repo "$repo" --draft=false --latest
gh release download "$TAG" --repo "$repo" --dir "$out/public"
python3 -B scripts/release.py verify "$out/public" --tag "$TAG" --commit "$commit" --notes "$out/reviewed.txt"
python3 -B scripts/native_inventory.py verify "$out/public"
```

已发布文件不原地替换。公开后出现问题时停止继续分发问题版本，已迁移的网关按[回退步骤](gateway-upgrade.md)恢复旧版本，移动端使用同证书和更高构建号发布修复。

### Windows 便携版

**仅在便携包与主线批次匹配时发布其摘要。** 旧更新器按主线标签拼出 Windows 便携包的文件名和下载地址，还会核对解压目录的版本。v0.13.3 没有同号便携包，沿用旧摘要会指向不存在的文件。本批保留 [Windows v0.13.2](https://github.com/Joyakuku/Code-Assitant/releases/tag/windows-v0.13.2) 下载页和原签名证明。独立原生网关仍由 v2 清单选版。

用 `windows-vX.Y.Z` 独立发行版分发 `Code-Assitant-vX.Y.Z-Windows-x64.zip` 和同名 `.sha256`。验收解压包并逐字节复核草稿后，将一行 `Windows-x64-SHA256: <64 位小写十六进制摘要>` 写进对应正式版说明。自 v0.12.3 起，另写一行打包脚本输出的 `Windows-native-SHA256: <64 位小写十六进制摘要>`，在 Windows 上复算解压后 `gateway/native` 完整目录摘要。两行分别授权安装包和已登记的桌面接入组件，必须纳入签名前的人工审核。发布前确认签名清单中的摘要与预发行版下载一致。先公开便携包，再公开正式版。缺失或重复摘要均不可自动安装。便携包不加入正式版附件和原生候选列表。
