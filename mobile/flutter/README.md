# Code Assitant · Android

Android 8.0（API 26）及以上，支持 ARM64 和 x86_64。Flutter 工程使用独立包名 `io.github.try2love.code_assistant`，可与早期 WebView 应用并存。旧应用数据不会自动迁移。

[下载已签名 APK](https://github.com/Joyakuku/Code-Assitant/releases/latest/download/Code-Assitant-Android.apk) · [首次使用操作说明](../../docs/getting-started.md) · [发布流程](../../docs/mobile-release.md)

## 连接与使用

1. 在 Linux 电脑上[配置 Serve](../../docs/tailscale.md)。在应用中填写电脑的 HTTPS 根地址，按浏览器提示授权内嵌 Tailscale 节点。
2. 回到应用，选择电脑和项目。手机通过会话抽屉导航，满足宽度要求的平板窗口常驻会话栏。打开历史核对账号与会话后，再执行发送或审批。
3. 点右上角放大镜搜索当前对话。在线消息自动刷新。点对话标题或从屏幕右缘向左滑打开工作区，使用项目文件、Git、终端、侧聊和子智能体等工具。设置和切换电脑在左侧对话列表底部。
4. 需要离线阅读时，在工作区点「保存离线记录」。默认加密保存消息、执行摘要和附件名称。可按需补入更早消息、执行详情或附件内容。再次保存会替换原副本。
5. 断网时从电脑列表打开对应电脑的离线记录。在线时可在「设置 → 数据与存储 → 管理离线记录」查看、搜索或删除本机副本。自动更新已保存的对话默认关闭，开启后仅为前台当前对话的已有副本追加新消息。断线后若发送结果不明，先查看原会话和回执。

鸿蒙的草图与单应用串流未移植到 Android。系统通知、真实网络切换和不同设备的恢复行为应单独验收。

## 后台保持

在「设置 → 通用」选择[后台保持模式](../../docs/getting-started.md#后台保持)，默认智能保持。运行中由 Android 的 dataSync 前台服务提供执行时间。同步通知和任务提醒分开管理。点「停止本次同步」或划掉最近任务结束本轮保持，不会停止电脑任务。系统可能限制前台服务时长和后台网络。

电脑网关需要公告 `backgroundTasks: 1` 和 `tasks` 订阅。旧网关回到前台再同步。接入状态无法完整确认时会提示受限。未开启本机阅读保留、目标无法核验或缺少可用投影时，正文等回前台再核对。后台不会打开新会话、查询附件或清除未读。

## 回到原会话

- 退到后台后再回来，本机核验通过即可继续阅读。主聊、普通侧聊和临时侧聊分别保留当前输入与选区。系统可能收起软键盘，轻点原输入框即可继续。
- 已经提交一条消息时，可以继续写下一条。上一条的回执只处理对应的原稿。若发送中断，先在原会话核对结果，应用不会自动重发。
- 系统回收进程后，按启动偏好显示空白页或可用预览。只有已保存、且通过设备和账号核验的内容可以恢复。临时侧聊不进入启动预览。「本机待发」里的消息需要手动处理，重新联网不会自动提交。

参见[重连时可进行的操作](../../docs/getting-started.md#7-切回应用或断线后继续工作)和[模拟器与真机验证范围](../../VERIFICATION.md)。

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

在「设置 → 关于 → 版本更新」检查应用和电脑网关的新版本。默认自动检查应用版本，手动下载。发现更新后，对话列表和设置入口会出现标记。可按版本跳过提醒、查看更新日志或开启自动下载。下载依赖当前电脑私网，回到前台可继续。网关安装始终由电脑端命令行确认。

公开版沿用发行证书。调试签名安装需在电脑上[授权原密钥](../../docs/private-releases.md)，升级后使用不可调试的正式构建。安装前先完成正在进行的操作，保存输入。Android 若要求授权安装来源，允许后返回更新页重新确认，再由系统安装器完成覆盖。签名不符时保留原应用并核对原密钥。

覆盖前核对包名、原签名和版本号，保留未发内容。请勿在个人设备使用模拟数据入口。若启用了 `CODE_ASSISTANT_EMULATOR`，综合脚本还会操作指定模拟器。仅执行上述命令即可完成无设备验证。

[工程决策](../../.agents/notes/implemented/architecture/2026-12-17-android-flutter.md) · [第三方声明](THIRD_PARTY_NOTICES.md) · [测试说明](../../tests/README.md)
