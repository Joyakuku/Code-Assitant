<p align="center">
  <img src="mobile/harmony/artwork/code-assistant.svg" width="94" alt="Code Assitant">
</p>

# Code Assitant

**在手机和平板上接着电脑里的 AI 编程会话工作。**

在电脑上交给 Codex 的任务还在运行？用手机看进度、回答问题、审批下一步，或者在平板上打开项目文件、检查 Git 差异。任务仍由电脑上的原客户端执行，切回电脑时可以继续同一段对话。

**[首次使用](docs/getting-started.md)** · **[下载与校验](docs/downloads.md)** · [English](README_EN.md) · [更新记录](CHANGELOG.md) · [文档中心](docs/README.md) · [开发指南](CONTRIBUTING.md) · [多平台协作](docs/architecture/coordination.md)

### 当前正式版

[主线 v0.13.4](https://github.com/Joyakuku/Code-Assitant/releases/tag/v0.13.4) 更新 Android、鸿蒙和 Windows。双端从侧栏搜索框右侧新建对话，点标题打开工作区，文件引用随正文显示。Windows 从应用图标查看接入状态和处理建议。见[下载与核对](docs/downloads.md)。

| 平台 | 下载 | 操作说明 |
| --- | --- | --- |
| Android | [0.5.3（10）官方签名 APK](https://github.com/Joyakuku/Code-Assitant/releases/latest/download/Code-Assitant-Android.apk) | [安装与最近主聊](mobile/flutter/README.md) |
| Windows x64 | [v0.13.4 桌面便携版](https://github.com/Joyakuku/Code-Assitant/releases/tag/windows-v0.13.4) | [完整解压后打开 Code-Assitant.exe](docs/windows-app.md) |
| Linux x86_64 | [v0.13.1 原生网关](https://github.com/Joyakuku/Code-Assitant/releases/tag/linux-v0.13.1) | [系统 Serve 与托盘](docs/gateway-hosts.md) |
| HarmonyOS | [2.6.2（151）未签名 HAP](https://github.com/Joyakuku/Code-Assitant/releases/latest/download/Code-Assitant-HarmonyOS-arm64-unsigned.hap) | [用原设备证书签名](mobile/harmony/INSTALL.md) |

**Android 升级提示**　0.5.3 沿用原本机版包名与证书。使用 0.5.2 公开版的用户请保留旧应用和草稿，并排安装新包后重新授权。

macOS 尚未发布正式包。[移动端联合版](https://github.com/Joyakuku/Code-Assitant/releases/tag/mobile-v0.13.4) · [最新发行清单](https://github.com/Joyakuku/Code-Assitant/releases/latest) · [更新与签名授权](docs/private-releases.md) · [网关迁移与回退](docs/gateway-upgrade.md)

**本分支使用私网协议 v2。** 从 v0.12.3 网关和对应移动端[首次切换](docs/private-releases.md#首次切换到私网协议-v2)时，先备齐匹配的两端安装包，再手动升级。保留原签名和应用数据。新版网关与旧版移动端不能混用。

此后在「设置 → 关于 → 版本更新」检查、下载和确认安装。默认只检查。需要本机签名的设备可在网关概览中点「更新授权」。Windows 便携版按[桌面版更新说明](docs/windows-app.md#更新电脑网关)操作。源码版升级在电脑命令行确认。

连接后，在手机或平板的「设置 → 电脑与连接 → 测试当前网络」查看到这台电脑的延迟、波动与成功次数。电脑托盘的「设置 → 测试当前网络」检查本机到中继的连接。[如何判断测试结果](docs/architecture/private-link.md#测试当前网络)

> [!IMPORTANT]
> 仅面向个人 Tailscale 私网。策略允许访问网关 HTTPS 443 的设备可以操作工作台，包括文件和终端。请先限制设备与用户的访问范围，关闭 Funnel。网关没有额外的登录密码或配对码。

## 选择你的工作台

| | 适合做什么 | 使用条件 |
| --- | --- | --- |
| [电脑网关](docs/tailscale.md) | 连接本机开发工具，统一处理会话、审批、项目文件和终端 | Windows 或 Linux 正式版，移动接入需要系统 Tailscale Serve。源码部署需 Python |
| [Android](mobile/flutter/README.md) | 手机上追踪进度、搜索消息、引用代码，离线整理草稿与待发内容 | Flutter，Android 8.0+，ARM64 或 x86_64 |
| [HarmonyOS](mobile/harmony/README.md) | 平板上连续阅读、管理主侧聊、审阅代码，按需用草图回答 | ArkTS / ArkUI，ARM64，主要适配 8.8 英寸 MatePad Mini |

Android 与鸿蒙均内嵌 Tailscale 节点，无需另装系统 Tailscale。Android 提供已签名安装包。鸿蒙需[自行签名并安装](mobile/harmony/INSTALL.md)。

**从旧版本升级前**，请在旧浏览器工作台自行保存草稿及书签信息。本版只提供私网 API，旧网址不再显示网页。应用不会读取、迁移或删除浏览器本地数据。

## 从一段对话开始

- **[让 Codex 自动接入](docs/gateway-hosts.md#codex-启动后的连接)**　在新版电脑网关的托盘中选择“下次启动 Codex 时自动接入”。登记一次即可。以后从登记入口打开 Codex，网关和应用可以按任意顺序启动。
- **接续原会话**　先按项目找到历史，再显式继续或发送。只读浏览不会唤醒执行器。Codex 桌面、CLI、Claude 和 DeepSeek Harness 的操作范围取决于接入方式与当前权限。Linux 下 Claude Desktop 暂不支持自动连接。
- **核对修改**　在工作台打开代码、图片和 Markdown，查看 Git 差异。需要时进入原项目终端，或开一条侧聊讨论独立问题。
- **[回到刚才的对话](docs/getting-started.md#7-切回应用或断线后继续工作)**　切回应用或短暂断网时，本机核验通过后可接着阅读，在允许编辑的输入框里继续写。发送和审批要等原账号、会话和权限核验通过。发送结果不明时，先查原会话，应用不会自动重发。
- **平板上的实验功能**　鸿蒙支持[草图回答与单应用串流](docs/architecture/harmony-sketch-stream.md)。串流需要兼容的 Linux 图形环境、已登记应用和平板端明确授权。性能目标和真机待验项见[验收记录](docs/architecture/harmony-workbench-polish.md)。

| 能力 | Android | HarmonyOS |
| --- | :---: | :---: |
| 会话、审批、文件、Git、终端 | ✓ | ✓ |
| 内嵌 tsnet、设备端离线归档 | ✓ | ✓ |
| 重连期间在原会话继续编辑 | 本机核验通过后 | 需能核对原稿归属 |
| 应用重启后的草稿与待发 | 核验后恢复已保存草稿，本机待发需手动处理 | 普通输入仅在内存中，退出前请另存 |
| 双向草图、单应用串流 | — | 实验性 |

功能表描述源码覆盖。侧聊、审批和写操作仍以实际客户端能力为准，具体测试范围见[验证记录](VERIFICATION.md)。

## 快速开始

第一次使用请按[完整操作说明](docs/getting-started.md)逐步操作。已部署网关的用户可以从第 3 项开始。

1. [准备电脑网关](docs/getting-started.md#1-在电脑上准备网关)，[注册 Tailscale 并添加电脑](docs/getting-started.md#2-注册-tailscale-并添加电脑)，开启 MagicDNS 和 HTTPS，限制私网访问权限。
2. Windows 便携版按[桌面版说明](docs/windows-app.md)自动配置转发。源码版[启动网关并配置 Serve](docs/getting-started.md#3-启动网关并配置-serve)，按系统选择转发目标。[Windows](docs/getting-started.md#windows-启动) 使用 `127.0.0.1:8788`，[macOS](docs/getting-started.md#macos-安装) 使用 Homebrew 开源版 tailscaled，与 [Linux](docs/getting-started.md#linux-安装) 一样转发到 `.local/serve.sock`。`8787` 仅用于本机健康检查。
3. 在电脑运行 `tailscale serve status`，[复制电脑设备网址](docs/getting-started.md#4-获取电脑设备网址)，格式如 `https://workpc.example.ts.net`。
4. [下载应用](docs/getting-started.md#5-下载和安装应用)，填入网址并[完成设备授权](docs/getting-started.md#6-连接设备并核对会话)。

[网关自启与排查](docs/tailscale.md) · [Codex CLI](docs/codex-cli.md) · [DeepSeek Harness](docs/deepseek-harness.md) · [移动端发布流程](docs/mobile-release.md)

## 连接方式

```mermaid
flowchart LR
  A[Android · Flutter] --> T[内嵌 tsnet]
  H[HarmonyOS · ArkUI] --> T
  T -->|HTTPS 443| S[系统 Tailscale Serve]
  S -->|核验本机进程| G[Windows · macOS · Linux 网关]
  G --> C[原桌面客户端与 CLI]
  G --> F[项目文件 · Git · 终端]
  G -->|可选业务会话| R[SSH 开发主机]
```

网关校验本机 tailscaled 对端和私网来源，写入另行检查 Origin 与 CSRF。移动端只连接选定主机并校验证书。开发会话可以使用 SSH，网关接入仅使用 Serve。私网限制的是设备到网关的路径，模型请求仍遵循原开发工具的服务商和账号配置。

## 项目来源与许可

Code Assitant 从 [try2love/codex-mobile-bridge](https://github.com/try2love/codex-mobile-bridge) 的[个人 Fork](https://github.com/Joyakuku/codex-mobile-bridge) 演进而来。独立维护的重点是跨平台私网网关、Flutter Android 客户端与鸿蒙原生工作台。感谢原作者和贡献者打下的基础。

鸿蒙的部分界面组织参考了 [dsh-Go](https://github.com/ccch1mneyyy/dsh-Go)。Android 的状态点和滚动跟随逻辑改编自该项目，具体来源见[第三方声明](mobile/flutter/THIRD_PARTY_NOTICES.md)。

项目采用 [AGPL-3.0-only](LICENSE)。原作者版权、历史 MIT 声明和其他组件许可见 [NOTICE](NOTICE) 与[移动端声明](mobile/NOTICE.md)。
