# 开发架构与修改导航

从[运行架构](../../ARCHITECTURE.md)了解执行边界，从[使用文档](../README.md)了解部署。网关宿主支持 Windows、macOS 和 Linux。[平台入口](../../.agents/notes/implemented/architecture/2026-12-19-serve-hosts.md)负责本机 Serve 守护进程核验，原客户端与业务 SSH 的权限各自独立。

## 先定位功能

| 需求 | 代码入口 | 配套资料 |
| --- | --- | --- |
| 启动、停止、Serve、设备身份 | `run.py`、`bridge/api/tailnet.py`、`bridge/api/httpd.py` | [部署](../tailscale.md) |
| 后端组装、会话归属、审批和回执 | `bridge/app/`、`bridge/features/sessions/` | [历史与实时控制](history-control-separation.md) |
| Codex、Claude、DeepSeek 等客户端协议 | `bridge/clients/` | [CLI](../codex-cli.md) · [DSH](../deepseek-harness.md) |
| 文件、Git、终端、通知 | `bridge/features/` 下的 workspace、terminals、notifications | [文件与用量](file-actions-and-client-usage.md) |
| 原生系统操作与窗口捕获 | `bridge/platforms/` | [平台边界](../../bridge/platforms/README.md) |
| 浏览器与预览资源 | `web/`、`bridge/api/assets.py` | [Web 模块](../../web/README.md) |
| Android 入口、状态、设备存储与传输 | `mobile/flutter/lib/`、`mobile/flutter/android/` | [构建与验证](../../mobile/flutter/README.md) |
| 鸿蒙工作台、阅读、归档与流媒体 | `mobile/harmony/entry/src/main/` | [ArkUI 开发入口](harmony-arkts-visual-handoff.md) · [草图与串流](harmony-sketch-stream.md) |
| 两端内嵌私网 | `mobile/harmony/tsnet/`、`mobile/flutter/tool/build_tsnet.sh` | [私网链路](private-link.md) |

## 修改边界

共享业务在 features，客户端协议在 clients，平台实现只负责系统操作。平台不能反向导入业务、客户端或应用组装模块。新增依赖要通过[模块检查](../../scripts/check-boundaries.py)，不得扩大[历史例外](dependency-exceptions.json)掩盖问题。

浏览器的宿主适配和窗口宽度独立。资源变更保持公开 URL、脚本顺序、固定白名单及 [Web 资源清单](../../web/assets.json) 一致。SSH 端注入的源码应能脱离本机包独立执行，核对[网关资源清单](../../scripts/gateway-resources.json)。

鸿蒙界面先读[前端规范](../frontend-maintenance.md)。[功能矩阵](harmony-native-coverage.md)、[真机对照](harmony-visual-progress.md)和[串流记录](harmony-workbench-polish.md)按测试批次阅读。

[旧路径对照](path-map.json)仅列出仍保留的代码。使用现行路径导入模块。
