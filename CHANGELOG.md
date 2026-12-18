# 更新记录

## v0.9 · 2026-12-18

首次以 **Code Assitant** 独立整理源码。版本标记用于描述本次工程范围，Android 与鸿蒙沿用原有应用标识和构建号。

- **Linux 网关**　统一使用 Tailscale Serve 和 Unix 套接字，保留浏览器工作台、会话归属、项目管理、终端、业务 SSH 和 DSH Web 接入。
- **Android**　整合独立 Flutter 工程。内嵌 tsnet，支持加密离线副本、草稿、待发队列、主侧聊、文件传输和 Git 审阅。
- **HarmonyOS**　整合 ArkUI 工作台、增量阅读、侧聊与项目工具。草图回答和经授权的单应用串流列为实验功能。
- **工程整理**　移除旧移动端外壳、Electron 发行、独立中继服务和旧版安装包更新入口。私网浏览器工作台继续由网关提供。

本次没有发布安装包。旧 Android WebView 应用与 Flutter 应用的包名不同，两者的数据不会自动合并。现有部署迁移前请阅读[部署手册](docs/tailscale.md)。历史版本见[个人 Fork](https://github.com/Joyakuku/codex-mobile-bridge)。
