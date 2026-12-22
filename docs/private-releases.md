# 通过自己的电脑更新

开发者从同一提交发布网关、Android 和鸿蒙安装文件。每台电脑独立访问 GitHub，手机和平板只访问当前电脑的 Tailscale HTTPS 443。旧版客户端先通过[原有渠道](mobile-release.md)安装一次带更新入口的同签名版本。

在「设置 → 关于 → 版本更新」查看更新日志、手动检查或跳过当前版本。默认自动检查，点击下载才取得安装包。选择自动下载也要单独确认安装。更新不授予业务写入权限。

## 首次授权本机签名

电脑网关概览底部点 **更新授权**，或从托盘右键菜单打开 **版本更新授权**。选择最近 15 分钟在本机签名渠道检查过更新的设备，或手动输入平台和 16 位设备编号。请在手机上核对编号后再选择可信的本机 JSON 配置并确认。配置中的工具将在电脑上运行。授权后请让设备重新检查更新。已授权设备可在同一窗口撤销授权。手机端无权直接批准，原命令行操作仍可用。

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

## 支持边界

网关通过固定仓库地址获取清单、签名和已列入清单的附件。自动检查约每六小时一次，失败时退避。移动端自动检查开关只影响当前设备，网关独立检查不预取安装包。完全待机不唤醒设备。若网关缺少 Ed25519 验签支持，请在运行网关的 Python 环境安装 `cryptography`，也可以使用 OpenSSL 3。验签不可用时停止更新，保留会话功能。
