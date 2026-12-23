# 下载与版本核对

[官方索引 v0.13.3](https://github.com/Joyakuku/Code-Assitant/releases/tag/v0.13.3) · 2026-12-23 · [以后查看最新批次](https://github.com/Joyakuku/Code-Assitant/releases/latest)

**这次只更新 Android。** 已在使用下面任一稳定网关、且两端都支持私网协议 v2 时，可以单独更新手机。主线批次号、网关版本和应用构建号各自独立。首次从旧协议迁移请先看[两端切换顺序](private-releases.md#首次切换到私网协议-v2)。

## 选择安装包

| 使用场景 | 已核对的文件 | 下载后怎么做 |
| --- | --- | --- |
| Android 8.0+，ARM64 或 x86_64 | [Android 0.5.2（9）正式 APK](https://github.com/Joyakuku/Code-Assitant/releases/download/v0.13.3/Code-Assitant-Android.apk) | 保留原应用和数据，确认原版使用相同证书后覆盖安装 |
| Windows x64 桌面用户 | [Windows v0.13.2 便携版](https://github.com/Joyakuku/Code-Assitant/releases/download/windows-v0.13.2/Code-Assitant-v0.13.2-Windows-x64.zip) | 完整解压，按[桌面版说明](windows-app.md)打开 `Code-Assitant.exe` |
| Linux x86_64 | [Linux v0.13.1 原生网关](https://github.com/Joyakuku/Code-Assitant/releases/download/linux-v0.13.1/Code-Assitant-Gateway-linux-x86_64.zip) | 完整解压，配置[系统 Serve](getting-started.md#linux-安装)及[可选托盘](gateway-hosts.md#打开托盘) |
| HarmonyOS ARM64，API 21 | [HarmonyOS 2.6.1（150）未签名 HAP](https://github.com/Joyakuku/Code-Assitant/releases/download/v0.13.3/Code-Assitant-HarmonyOS-arm64-unsigned.hap) | 同版无需更新。首次安装或覆盖请用[设备签名材料](../mobile/harmony/INSTALL.md) |
| 已部署 Windows 独立原生网关 | [Windows v0.13.2 原生网关](https://github.com/Joyakuku/Code-Assitant/releases/download/windows-v0.13.2/Code-Assitant-Gateway-windows-x86_64.zip) | 沿用原生部署流程。需要桌面启动器时选上面的便携版 |

macOS 尚无正式网关安装包。仓库中的 macOS 步骤供源码开发和验证使用。请勿在同一台电脑并行启动两套网关或覆盖正在使用的配置目录。

- **原调试签名 Android** 使用[未签名 APK](https://github.com/Joyakuku/Code-Assitant/releases/download/v0.13.3/Code-Assitant-Android-unsigned.apk)和[原电脑签名授权](private-releases.md#首次授权本机签名)。未签名文件不能直接安装。遇到签名冲突先保留原应用，核对安装渠道。
- **兼容源码渠道** 使用 [Code-Assitant-Gateway.zip](https://github.com/Joyakuku/Code-Assitant/releases/download/v0.13.3/Code-Assitant-Gateway.zip) 和[受管升级流程](gateway-upgrade.md)。GitHub 自动生成的 Source code 供开发者使用。
- **应用内更新** 在「设置 → 关于 → 版本更新」检查。网关读取主线 Latest，移动端通过所选电脑获取结果。下载和安装分别确认。旧 Windows 便携版若提示没有可核验的便携包，请看[当前批次限制](windows-app.md#更新电脑网关)。

## 核对文件

以下 SHA-256 对应上表的固定发行文件。下载完成后、解压或自行签名前计算。哈希一致可检查文件是否变化。正式更新还要用受信任的公钥验证清单，具体见[验签流程](mobile-release.md#发布与复核)。

| 文件 | SHA-256 |
| --- | --- |
| `Code-Assitant-Android.apk` | `0d1ee4025a6e54f9a64e61410ab25d1d3573317deb427bd919d38c99b447aca0` |
| `Code-Assitant-v0.13.2-Windows-x64.zip` | `4d826a9e7ef900e99d6c5da0a90b35064941744cb39f26025d5fcee6f643cba7` |
| `Code-Assitant-Gateway-linux-x86_64.zip` | `acb0937ef73647af2cf0f7156392fd9770043999639666e58944babdab9ae13f` |
| `Code-Assitant-HarmonyOS-arm64-unsigned.hap` | `efe7adcd8c18414af2d12a88d7a80fbc1ff99eb0bc0d03f36d3a3b47ed6c8ee3` |
| `Code-Assitant-Gateway-windows-x86_64.zip` | `270a912ab4258e8da942560370028e8770169c2d7438ea16fb6f86d4e3a93912` |

在下载目录执行对应命令，按实际文件名替换参数。摘要不匹配时停止安装，回到同一发行页重新核对。

```powershell
Get-FileHash .\Code-Assitant-v0.13.2-Windows-x64.zip -Algorithm SHA256
```

```sh
sha256sum Code-Assitant-Android.apk
```

**签名范围**　Android 正式 APK 已使用原发行证书签名。两个原生网关的摘要在主线 `update-v2.json` 中，该清单与同批 `update.json` 绑定。Windows 桌面便携包和内置组件的摘要由 [v0.13.2 的签名说明](https://github.com/Joyakuku/Code-Assitant/releases/tag/v0.13.2)授权，未做 Authenticode 代码签名。主线 `SHA256SUMS` 仅列四个兼容附件。鸿蒙的发布摘要只适用于签名前的 HAP。
