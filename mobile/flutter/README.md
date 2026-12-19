# Code Assitant · Android

Android 8.0（API 26）及以上，支持 ARM64 和 x86_64。Flutter 工程使用独立包名 `io.github.try2love.code_assistant`，可与早期 WebView 应用并存。旧应用数据不会自动迁移。

[下载已签名 APK](https://github.com/Joyakuku/Code-Assitant/releases/latest/download/Code-Assitant-Android.apk) · [首次使用操作说明](../../docs/getting-started.md) · [发布流程](../../docs/mobile-release.md)

## 连接与使用

1. 在 Linux 电脑上[配置 Serve](../../docs/tailscale.md)。在应用中填写电脑的 HTTPS 根地址，按浏览器提示授权内嵌 Tailscale 节点。
2. 回到应用，选择电脑和项目。手机通过会话抽屉导航，满足宽度要求的平板窗口常驻会话栏。打开历史核对账号与会话后，再执行发送或审批。
3. 在对话中搜索、引用或查看过程。工作区提供项目文件、Git、终端和侧聊，写入能力随当前会话变化。
4. 需要离线阅读时，提前保存会话及所需附件。草稿和本机待发按电脑与身份隔离。断线后若发送结果不明，先查看原会话和回执。

鸿蒙的草图与单应用串流未移植到 Android。系统通知、真实网络切换和不同设备的恢复行为应单独验收。

## 构建

本次使用 Flutter 3.38.5、Dart 3.10.4、JDK 17、Android Platform 36、Build Tools 35.0.0、NDK 28.2.13676358 和 Go 1.27.5。使用 Linux x86_64，设置 `JAVA_HOME`、`ANDROID_HOME`、`ANDROID_NDK_HOME`，将 Flutter、Go、JDK、Python 3 和 Android SDK 工具加入 PATH。保留完整仓库以读取共享 tsnet、KaTeX 和 Mermaid 资源。

```sh
cd mobile/flutter
flutter pub get
flutter analyze --no-pub
flutter test --no-pub -r expanded
tool/check_node.sh
tool/build_tsnet.sh
tool/package_debug.sh
```

最后两步分别生成两个 ABI 的 tsnet 库和 ARM64 调试 APK。打包脚本校验签名、ABI、渲染资源与测试标记。输出到仓库的 `.tmp/android-preview/`，附 SHA256SUMS。调试签名仅供本地验证。x86_64 构建使用 `flutter build apk --no-pub --debug --target-platform android-x64 -t lib/main.dart`。

## 验证与升级

覆盖前核对包名、原签名和版本号，保留未发内容。请勿在个人设备使用模拟数据入口。若启用了 `CODE_ASSISTANT_EMULATOR`，综合脚本还会操作指定模拟器。仅执行上述命令即可完成无设备验证。

[工程决策](../../.agents/notes/implemented/architecture/2026-12-17-android-flutter.md) · [第三方声明](THIRD_PARTY_NOTICES.md) · [测试说明](../../tests/README.md)
