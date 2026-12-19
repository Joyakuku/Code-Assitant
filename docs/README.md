# Code Assitant 文档

## 安装与日常使用

| 目标 | 入口 |
| --- | --- |
| 第一次使用，从注册 Tailscale、部署网关到手机连接 | [操作说明](getting-started.md) · [获取电脑网址](getting-started.md#4-获取电脑设备网址) · [下载应用](getting-started.md#5-下载和安装应用) |
| 切回应用、断网后继续写，或核对上一次发送 | [恢复阅读与编辑](getting-started.md#7-切回应用或断线后继续工作) · [连接排查](tailscale.md#连接恢复与排查) |
| 配置访问范围、开机自启或排查连接 | [Windows、macOS、Linux 与 Tailscale Serve](tailscale.md) |
| 选择后台保持模式，了解系统限制和提醒 | [关闭、智能保持、持久在线](getting-started.md#后台保持) |
| 在手机继续工作，使用草稿和待发 | [Android](../mobile/flutter/README.md) |
| 平板阅读、侧聊、草图和串流 | [HarmonyOS](../mobile/harmony/README.md) · [安装与升级](../mobile/harmony/INSTALL.md) |
| 从电脑浏览器打开工作台 | [浏览器工作台](../web/README.md) |
| 了解桌面与命令行会话的区别 | [Codex CLI](codex-cli.md) · [会话读写边界](architecture/history-control-separation.md) |
| 使用 DeepSeek Harness | [DSH Web 接入](deepseek-harness.md#鸿蒙原生工作台连接-dsh-web) |
| 新建和管理聊天 | [项目与聊天](project-chats.md) · [编辑与分支](message-management.md) · [答复操作](output-interactions.md) |
| 查看项目内容 | [文件与上下文](architecture/file-actions-and-client-usage.md) · [文件预览](../web/README.md#文件阅读模块) |

## 维护与验收

[检查更新和授权设备](private-releases.md) · [网关迁移与回退](gateway-upgrade.md)

[架构导航](architecture/README.md) · [私网链路](architecture/private-link.md) · [测试入口](../tests/README.md) · [发布 APK 和 HAP](mobile-release.md) · [各版本验证范围](../VERIFICATION.md)

[移动端首要要求与鸿蒙界面规范](frontend-maintenance.md) · [ArkUI 实现](architecture/harmony-arkts-visual-handoff.md) · [功能矩阵](architecture/harmony-native-coverage.md) · [草图与串流](architecture/harmony-sketch-stream.md) · [工作台验收](architecture/harmony-workbench-polish.md)

旧版本的设备记录只说明当次测试环境。未在新源码上重测的结论仍需复核。
