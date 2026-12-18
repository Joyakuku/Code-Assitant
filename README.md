<p align="center">
  <img src="mobile/harmony/artwork/code-assistant.svg" width="94" alt="Code Assitant">
</p>

# Code Assitant

**在手机和平板上接着电脑里的 AI 编程会话工作。**

在电脑上交给 Codex 的任务还在运行？用手机看进度、回答问题、审批下一步，或者在平板上打开项目文件、检查 Git 差异。任务仍由电脑上的原客户端执行，切回电脑时可以继续同一段对话。

**v0.9 源码里程碑** · [English](README_EN.md) · [更新记录](CHANGELOG.md) · [文档中心](docs/README.md) · [开发指南](CONTRIBUTING.md)

> [!IMPORTANT]
> 仅面向个人 Tailscale 私网。策略允许访问网关 HTTPS 443 的设备可以操作工作台，包括文件和终端。请先限制设备与用户的访问范围，关闭 Funnel。网关没有额外的登录密码或配对码。

## 选择你的工作台

| | 适合做什么 | 使用条件 |
| --- | --- | --- |
| [Linux 网关](docs/tailscale.md) | 连接本机开发工具，统一处理会话、审批、项目文件和终端 | Linux、Python、系统 Tailscale Serve |
| [Android](mobile/flutter/README.md) | 手机上追踪进度、搜索消息、引用代码，离线整理草稿与待发内容 | Flutter，Android 8.0+，ARM64 或 x86_64 |
| [HarmonyOS](mobile/harmony/README.md) | 平板上连续阅读、管理主侧聊、审阅代码，按需用草图回答 | ArkTS / ArkUI，ARM64，主要适配 8.8 英寸 MatePad Mini |
| [浏览器](web/README.md) | 在获准设备上直接打开工作台，浏览项目、对照文件和会话 | 浏览器所在设备已能访问同一私网 |

Android 与鸿蒙均内嵌 Tailscale 节点。v0.9 提供源码与构建说明，安装包需自行构建。应用内的版本号沿用各端现有构建配置。

## 从一段对话开始

- **接续原会话**　先按项目找到历史，再显式继续或发送。只读浏览不会唤醒执行器。Codex 桌面、CLI、Claude 和 DeepSeek Harness 的操作范围取决于接入方式与当前权限。Linux 下 Claude Desktop 暂不支持自动连接。
- **核对修改**　在工作台打开代码、图片和 Markdown，查看 Git 差异。需要时进入原项目终端，或开一条侧聊讨论独立问题。
- **断线后恢复**　移动端可阅读已保存在设备上的内容。恢复连接时先核验电脑、身份与会话。发送结果不明时请核对原会话，客户端不会自动重发。
- **平板上的实验功能**　鸿蒙支持[草图回答与单应用串流](docs/architecture/harmony-sketch-stream.md)。串流需要兼容的 Linux 图形环境、已登记应用和平板端明确授权。性能目标和真机待验项见[验收记录](docs/architecture/harmony-workbench-polish.md)。

| 能力 | Android | HarmonyOS | 浏览器 |
| --- | :---: | :---: | :---: |
| 会话、审批、文件、Git、终端 | ✓ | ✓ | ✓ |
| 内嵌 tsnet、设备端离线归档 | ✓ | ✓ | — |
| 普通输入离线草稿与本机待发 | ✓ | 切换前请保存输入 | 依赖浏览器存储 |
| 双向草图、单应用串流 | — | 实验性 | — |

功能表描述源码覆盖。侧聊、审批和写操作仍以实际客户端能力为准，具体测试范围见[验证记录](VERIFICATION.md)。

## 快速开始

### 1. 准备电脑

在 Linux 上登录系统 Tailscale，确认 MagicDNS、HTTPS 和支持 Unix 套接字目标的 Serve 可用。准备要接续的开发客户端和已有账号。以下命令适用于首次部署，已有网关时先核对进程、任务与转发目标。

```sh
git clone https://github.com/Joyakuku/Code-Assitant.git
cd Code-Assitant
python3 -B run.py --port 8787
```

### 2. 在私网开放工作台

保持网关运行，在同一仓库目录另开终端。首次配置前先检查现有 Serve 规则，避免覆盖其他服务。

```sh
tailscale serve status
curl --fail http://127.0.0.1:8787/api/health
sudo tailscale serve --bg --https=443 "unix:$PWD/.local/serve.sock"
tailscale serve status
```

8787 只用于本机健康检查。业务请求由 Serve 转发到 Unix 套接字。长期运行、更新和排错见 [Linux 部署手册](docs/tailscale.md)。

### 3. 打开工作台

- **最快体验**　在已获准的设备上，用浏览器打开 Serve 显示的 HTTPS 根地址。
- **移动端**　按 [Android 构建指南](mobile/flutter/README.md#构建) 或 [鸿蒙构建指南](mobile/harmony/README.md#构建与验证) 准备应用。输入同一地址，在浏览器批准内嵌节点加入私网。回到应用，先打开已有会话核对来源。
- **配置接入**　查看 [Codex CLI](docs/codex-cli.md) 和 [DeepSeek Harness](docs/deepseek-harness.md)。需要执行原桌面任务时，对应电脑客户端必须可用。

## 连接方式

```mermaid
flowchart LR
  A[Android · Flutter] --> T[内嵌 tsnet]
  H[HarmonyOS · ArkUI] --> T
  T -->|HTTPS 443| S[Linux · Tailscale Serve]
  W[私网浏览器] -->|HTTPS 443| S
  S -->|Unix socket| G[Code Assitant 网关]
  G --> C[原桌面客户端与 CLI]
  G --> F[项目文件 · Git · 终端]
  G -->|可选业务会话| R[SSH 开发主机]
```

网关校验本机 tailscaled 对端和私网来源，写入另行检查 Origin 与 CSRF。移动端只连接选定主机并校验证书。开发会话可以使用 SSH，网关接入仅使用 Serve。私网限制的是设备到网关的路径，模型请求仍遵循原开发工具的服务商和账号配置。

## 项目来源与许可

Code Assitant 从 [try2love/codex-mobile-bridge](https://github.com/try2love/codex-mobile-bridge) 的[个人 Fork](https://github.com/Joyakuku/codex-mobile-bridge) 演进而来。独立维护的重点是 Linux 私网网关、Flutter Android 客户端与鸿蒙原生工作台。感谢原作者和贡献者打下的基础。

鸿蒙的部分界面组织参考了 [dsh-Go](https://github.com/ccch1mneyyy/dsh-Go)。Android 的状态点和滚动跟随逻辑改编自该项目，具体来源见[第三方声明](mobile/flutter/THIRD_PARTY_NOTICES.md)。

项目采用 [AGPL-3.0-only](LICENSE)。原作者版权、历史 MIT 声明和其他组件许可见 [NOTICE](NOTICE) 与[移动端声明](mobile/NOTICE.md)。
