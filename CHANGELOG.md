# 更新记录

## v0.9.2 · 2026-12-19

- **电脑网关**　支持 Windows 系统服务与 macOS 开源版 tailscaled。启动时检查节点状态及新平台的服务身份，新增逐连接进程核验及三平台隔离测试。Linux 保留 Unix 套接字和可选的 systemd 接管。三套系统的原生隔离检查通过，真实私网与移动设备连接待实机验证。
- **安装与维护**　[操作说明](docs/getting-started.md)按系统列出安装、转发、地址获取、连接与排查步骤。APK、HAP 和 SHA256SUMS 沿用 v0.9.1，无需重装应用。

## v0.9.1 · 2026-12-19

- **安装与连接**　[操作说明](docs/getting-started.md)串起 Linux 部署、Tailscale 注册、电脑网址、应用下载和首次授权。README 提供最新版本的直达下载入口。
- **移动端发行**　[GitHub Releases](https://github.com/Joyakuku/Code-Assitant/releases/tag/v0.9.1) 提供 Android 0.1.0（2）双架构签名 APK、HarmonyOS 2.2.3（144）ARM64 未签名 HAP 和 SHA256SUMS。鸿蒙原生库移除构建机的 SDK 搜索路径。已检查发布构建、APK 签名、包内资源和本机路径，未进行本次真机安装或升级验证。

## v0.9 · 2026-12-18

首次以 **Code Assitant** 独立整理源码。版本标记用于描述本次工程范围，Android 与鸿蒙沿用原有应用标识和构建号。

- **Linux 网关**　统一使用 Tailscale Serve 和 Unix 套接字，保留浏览器工作台、会话归属、项目管理、终端、业务 SSH 和 DSH Web 接入。
- **Android**　整合独立 Flutter 工程。内嵌 tsnet，支持加密离线副本、草稿、待发队列、主侧聊、文件传输和 Git 审阅。
- **HarmonyOS**　整合 ArkUI 工作台、增量阅读、侧聊与项目工具。草图回答和经授权的单应用串流列为实验功能。
- **工程整理**　移除旧移动端外壳、Electron 发行、独立中继服务和旧版安装包更新入口。私网浏览器工作台继续由网关提供。

本次没有发布安装包。旧 Android WebView 应用与 Flutter 应用的包名不同，两者的数据不会自动合并。现有部署迁移前请阅读[部署手册](docs/tailscale.md)。历史版本见[个人 Fork](https://github.com/Joyakuku/codex-mobile-bridge)。
