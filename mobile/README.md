# 移动端

[移动端联合发行页](https://github.com/Joyakuku/Code-Assitant/releases/tag/mobile-v0.13.3) 提供 Android 0.5.2（9）和 HarmonyOS 2.6.1（150）。已在使用私网协议 v2 的用户，本批只需更新 Android。两端各自比较构建号。首次接入见[操作说明](../docs/getting-started.md)，后续升级见[签名与授权](../docs/private-releases.md)。

| 要做的事 | Android | HarmonyOS |
| --- | --- | --- |
| 安装正式包 | 选择不带 `unsigned` 的 APK，原调试版沿用原密钥 | 在电脑用原签名材料签署 HAP |
| 返回原会话 | 可选加密保留上次主聊和阅读位置 | 先读可用预览，回到前台后核验 |
| 留下未发文字 | 保存草稿或存入本机待发，手动发送 | 关窗、切换会话或升级前另存重要输入 |
| 后台同步 | 按模式和系统许可做只读同步 | 当前签名退后台暂停联网 |

- [Android · Flutter](flutter/README.md) 提供手机与宽屏布局、离线草稿和待发队列。
- [HarmonyOS · ArkUI](harmony/README.md) 面向 ARM64 平板，含草图与单应用工作台。
- 两端共同使用 [Go tsnet 模块](harmony/tsnet/)，按平台编译，不共享设备身份或本地数据。

另见[私网部署](../docs/tailscale.md)和[第三方声明](NOTICE.md)。
