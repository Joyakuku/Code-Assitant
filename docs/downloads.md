# 下载与版本核对

[官方索引 v0.13.4](https://github.com/Joyakuku/Code-Assitant/releases/tag/v0.13.4) · 2026-12-26 · [以后查看最新批次](https://github.com/Joyakuku/Code-Assitant/releases/latest)

**本批更新 Android、鸿蒙和 Windows。** Linux 沿用已核实的 v0.13.1。产品分别比较安装版本和构建号。旧私网协议请先看[两端切换顺序](private-releases.md#首次切换到私网协议-v2)。

**Android 先看包名。** 正式版沿用本机安装身份 `io.github.try2love.code_assistant.preview`。原公开版 0.5.2 包名不同，请保留原应用和未发内容，并排安装新包后重新连接。系统不会跨包名迁移本机数据。

## 选择安装包

| 使用场景 | 已核对的文件 | 下载后怎么做 |
| --- | --- | --- |
| Android 8.0+，ARM64 或 x86_64 | [Android 0.5.3（10）正式 APK](https://github.com/Joyakuku/Code-Assitant/releases/download/v0.13.4/Code-Assitant-Android.apk) | 仅同包名、同证书可直接覆盖 |
| Windows x64 桌面用户 | [Windows v0.13.4 便携版](https://github.com/Joyakuku/Code-Assitant/releases/download/windows-v0.13.4/Code-Assitant-v0.13.4-Windows-x64.zip) | 完整解压，按[桌面版说明](windows-app.md)打开 `Code-Assitant.exe` |
| Linux x86_64 | [Linux v0.13.1 原生网关](https://github.com/Joyakuku/Code-Assitant/releases/download/linux-v0.13.1/Code-Assitant-Gateway-linux-x86_64.zip) | 完整解压，配置[系统 Serve](getting-started.md#linux-安装)及[可选托盘](gateway-hosts.md#打开托盘) |
| HarmonyOS ARM64，API 21 | [HarmonyOS 2.6.2（151）未签名 HAP](https://github.com/Joyakuku/Code-Assitant/releases/download/v0.13.4/Code-Assitant-HarmonyOS-arm64-unsigned.hap) | 使用原[设备签名材料](../mobile/harmony/INSTALL.md) |
| 已部署 Windows 独立原生网关 | [Windows v0.13.4 原生网关](https://github.com/Joyakuku/Code-Assitant/releases/download/windows-v0.13.4/Code-Assitant-Gateway-windows-x86_64.zip) | 沿用原生部署流程。需要桌面启动器时选上面的便携版 |

macOS 尚无正式网关安装包。仓库中的 macOS 步骤供源码开发和验证使用。请勿在同一台电脑并行启动两套网关或覆盖正在使用的配置目录。

- **同包名自签 Android** 使用[未签名 APK](https://github.com/Joyakuku/Code-Assitant/releases/download/v0.13.4/Code-Assitant-Android-unsigned.apk)和[原电脑签名授权](private-releases.md#首次授权本机签名)。未签名文件不能直接安装。遇到签名冲突先保留原应用，核对安装渠道。
- **兼容源码渠道** 使用 [Code-Assitant-Gateway.zip](https://github.com/Joyakuku/Code-Assitant/releases/download/v0.13.4/Code-Assitant-Gateway.zip) 和[受管升级流程](gateway-upgrade.md)。GitHub 自动生成的 Source code 供开发者使用。
- **应用内更新** 在「设置 → 关于 → 版本更新」检查。网关读取主线 Latest，移动端通过所选电脑获取结果。下载和安装分别确认。旧 Windows 便携版若提示没有可核验的便携包，请看[电脑更新说明](windows-app.md#更新电脑网关)。

## 核对文件

以下 SHA-256 对应上表的固定发行文件。下载完成后、解压或自行签名前计算。哈希一致可检查文件是否变化。正式更新还要用受信任的公钥验证清单，具体见[验签流程](mobile-release.md#发布与复核)。

| 文件 | SHA-256 |
| --- | --- |
| `Code-Assitant-Android.apk` | `e94abc75de9717b4fcce8ee9f9198e6a8a217e1c3ceb21b4a644378ed97ff16b` |
| `Code-Assitant-v0.13.4-Windows-x64.zip` | `9e9453f6cfd59f93726a9cecc29f4375f3517380973d1e041acaa411369198de` |
| `Code-Assitant-Gateway-linux-x86_64.zip` | `acb0937ef73647af2cf0f7156392fd9770043999639666e58944babdab9ae13f` |
| `Code-Assitant-HarmonyOS-arm64-unsigned.hap` | `ba35c85dab6698efbe9b3860f8fe3192d152477db13975a04fa176914cee89fc` |
| `Code-Assitant-Gateway-windows-x86_64.zip` | `3202ed1ec8ad2a43d5952bbfcf52be3a9a8bf5bb2fc8c76633ded178f66024ba` |
| `Code-Assitant-Android-unsigned.apk` | `e9c1f6823deb012b1d0691983629eb1f3542b1c235c37e7b06473af6b7c5a838` |
| `Code-Assitant-Gateway.zip` | `4e403ce4f35cac3943f047fa5fbe6829f453cc0f39376ab05d4a78bd3ece50ba` |

在下载目录执行对应命令，按实际文件名替换参数。摘要不匹配时停止安装，回到同一发行页重新核对。

```powershell
Get-FileHash .\Code-Assitant-v0.13.4-Windows-x64.zip -Algorithm SHA256
```

```sh
sha256sum Code-Assitant-Android.apk
```

**签名范围**　Android 正式 APK 使用原本机版证书，指纹见[发行核对](mobile-release.md#准备文件)。两个原生网关的摘要在主线 `update-v2.json` 中，该清单与同批 `update.json` 绑定。Windows 桌面便携包、文件清单和原生组件的摘要由 [v0.13.4 的签名说明](https://github.com/Joyakuku/Code-Assitant/releases/tag/v0.13.4)授权，未做 Authenticode 代码签名。主线 `SHA256SUMS` 仅列四个兼容附件。鸿蒙的发布摘要只适用于签名前的 HAP。
