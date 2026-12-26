# 通过自己的电脑更新

[下载与版本对照](downloads.md) · [首次连接](getting-started.md) · [本次发行核验](../VERIFICATION.md#v0134-发行核验)

主线 Latest 汇总独立验收的网关和移动端文件。网关读取 `releases/latest/download/update.json`，再按清单中的主线标签获取签名和对应附件。独立平台分支或标签不改变检查地址。每台电脑独立访问 GitHub，手机和平板只访问当前电脑的 Tailscale HTTPS 443。

## 首次切换到私网协议 v2

**先备齐支持同一私网协议的网关和移动端安装包。** v0.12.3 网关与本分支的私网协议不同。第一次切换需要通过[原有发行渠道](mobile-release.md)手动升级电脑和每台移动设备。旧版更新接口也已停止提供。两端都在新版并重新连接后，才可以继续通过应用内更新。

1. 核对应用包名、原签名与版本号。官方 Android、原调试签名 APK 和本机签名 HAP 各自需要匹配原签名。无法确认覆盖条件时保留当前安装和数据。
2. 保存输入和临时侧聊，先核对待确认操作和运行中任务。保留电脑的 `.local`、原网关身份、桌面登记、私网配置和移动端受保护的数据。等任务安全结束后再切换网关。
3. 安装匹配的客户端，选回原电脑，重新核对账号、应用入口和会话。核验通过前不要重发上一次结果未知的操作。遇到版本不匹配时核对电脑上实际运行的版本。需要回退时两端一起回退，保留原数据。

## 同一协议内更新

从 v0.13.4 起，Android 0.5.3（10）的正式包使用原本机版包名与证书。原公开版 0.5.2（9）无法跨包名更新，检查更新时可能提示不兼容。请保留旧应用、保存未发内容，从[下载表](downloads.md)安装新版并重新授权。使用同包名自签渠道时，请先更新电脑网关并保留原签名材料。鸿蒙 2.6.2（151）使用原设备签名，Linux 原生网关沿用 v0.13.1。

在「设置 → 关于 → 版本更新」查看更新日志、手动检查或跳过当前版本。默认自动检查，点击下载才取得安装包。选择自动下载也要单独确认安装。更新不授予业务写入权限。

## 首次授权本机签名

在手机或平板的版本更新页检查更新。在电脑网关点 **更新授权**，或从托盘打开 **版本更新授权**。窗口自动检查最近 15 分钟通过身份核验的本机签名请求。核对平台和设备编号后，在该设备旁点 **允许** 即可。无需输入或选择文件。设备端重新检查更新后即可看到结果。可在同一窗口撤销授权。手机端无权批准。

### 电脑如何找到签名

**换电脑时**，官方签名 Android 版只需要新网关能获取正式更新。旧调试版 Android 或本机签名的鸿蒙版需要在新电脑恢复原签名材料。只安装 SDK、重新生成调试密钥或复制网关授权记录都无法代替原私钥。请勿卸载应用或清除数据来尝试解决签名不一致。

- Android 标准调试安装使用当前用户的原有 `debug.keystore` 和标准调试别名。网关检查用户配置的 Android SDK、常用 SDK 安装路径及 Flutter 的 SDK 设置，使用 Build Tools 35 或更新版本和 JDK。网关不会新建密钥或使用公开发行密钥。手机安装前仍会核对新旧签名。
- 鸿蒙使用原有 DevEco SDK 与唯一的 HDC 目标，核验安装身份和原始签名包。可从网关数据目录的 `releases/harmony/` 读取当前用户私有的 `build-profile.json5` 和对应已安装版本的 `reference.hap`。Unix 上签名配置权限为 0600。
- 已有自定义签名环境可在网关数据目录保留可信的 `releases/android.json` 或 `releases/harmony.json`。网关优先核验这些本机配置。配置会指定本机执行的工具，请勿使用设备发送的文件。找不到原签名或核验失败时不写入授权。

### 兼容的命令行操作

公开签名的 Android 应用直接使用开发者签过的 APK。原调试签名安装和鸿蒙需要在电脑上授权一次。设备编号在移动端版本更新页显示，绑定电脑、私网来源和当前登录。退出登录、重新配对或更换私网身份后可能需要重新授权。使用对应电脑的实际配置目录。以下命令从新版本根目录执行，托管安装也可使用[稳定入口](gateway-upgrade.md)。

```sh
python3 -B manage.py --config /path/to/config.json devices grant android DEVICE_ID --profile /private/android.json
python3 -B manage.py --config /path/to/config.json devices grant harmony DEVICE_ID --profile /private/harmony.json
python3 -B manage.py --config /path/to/config.json devices list
python3 -B manage.py --config /path/to/config.json devices revoke android DEVICE_ID
```

Android 配置使用绝对路径。准备 JDK 和 SDK Build Tools 35 或兼容版本，使用自己的原调试证书和同证书的已安装 APK 副本。密钥库和密钥使用同一密码，密码文件仅当前用户可读。无需 Flutter 或 NDK。请勿用公开发行密钥作为本机调试密钥。

```json
{
  "tools": "/private/android-sdk/build-tools/35.0.0",
  "keystore": "/private/debug.keystore",
  "alias": "androiddebugkey",
  "password": "/private/debug-password",
  "reference": "/private/original.apk"
}
```

鸿蒙签名环境见[鸿蒙覆盖安装](../mobile/harmony/INSTALL.md)。电脑验证原始 HAP，平板确认后才调用本机签名工具和 HDC。只连接目标设备。Tailscale 在线不等于 HDC 已授权。签后摘要和公开原件摘要不同。安装失败不要卸载，也不要换密钥或清除应用数据。

## 操作结果不明

先检查设备实际安装版本。电脑端用 `manage.py devices receipts` 查看操作编号。确认原操作已结束且未成功时，用 `manage.py devices resolve --operation ID` 在本机解除等待。中断的进行中操作至少等待 15 分钟才可处理。此命令只记录人工核对结果，下一次安装仍须用户确认。

## 没有看到预期更新时

1. 比较「关于」里的产品版本、构建号和[正式包清单](downloads.md)，检查是否跳过了该版本。确认使用的电脑和签名渠道正确。
2. 在前台重新连接原电脑，手动检查一次。手机能连接网关和电脑能下载 GitHub 资产是两段独立链路。电脑端检查网络与验签依赖，保留上次可用清单。
3. 已装官方版 Android 无需请求电脑签名。出现授权请求先核对原安装来源。不要通过卸载、改签或关闭证书核验来解决下载问题。

## 支持边界

网关通过固定仓库地址获取清单、签名和已列入清单的附件。自动检查约每六小时一次，失败时退避。移动端自动检查开关只影响当前设备，网关独立检查不预取安装包。完全待机不唤醒设备。若网关缺少 Ed25519 验签支持，请在运行网关的 Python 环境安装 `cryptography`，也可以使用 OpenSSL 3。验签不可用时停止更新，保留会话功能。
