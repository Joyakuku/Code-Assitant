# 开发架构与修改导航

[当前正式包](../downloads.md) · [发行验收](../../VERIFICATION.md#v0133-发行核验) · [Android 主聊存储及回退](mobile-session-continuity-plan.md#android-052-正式构建) · [运行与交接](mobile-background-plan.md)

[多平台协作与新电脑初始化](coordination.md) · 本机只维护 main、当前系统网关和 mobile。

从[运行架构](../../ARCHITECTURE.md)了解执行边界，从[使用文档](../README.md)了解部署。网关宿主支持 Windows、macOS 和 Linux。[平台入口](../../.agents/notes/implemented/architecture/2026-12-19-serve-hosts.md)负责本机 Serve 守护进程核验，原客户端与业务 SSH 的权限各自独立。

## 先定位功能

**实施中**　[网关可靠性与三平台分支迁移计划](gateway-reliability-and-branch-migration-plan.md)覆盖八条 Issue、Linux 桌面接管故障，以及只保留 Android 和鸿蒙客户端的迁移步骤。[托盘操作与平台组装](../gateway-hosts.md)列出了本机命令和候选验收路径。

**移动端能力**　[计划问答、逐段呈现、Wegoo 钱包与单窗口串流](mobile-capabilities-design.md)列出已实现的协议、分平台验收和回退路径。鸿蒙执行时正文变化按[阅读诊断](../../scripts/perf/README.md#鸿蒙阅读诊断)排查。

| 需求 | 代码入口 | 配套资料 |
| --- | --- | --- |
| 版本更新 | [签名清单](../../bridge/features/releases/manifest.py) · [私网接口](../../bridge/api/releases.py) · [电脑管理](../../manage.py) · [发布工作流](../../.github/workflows/release.yml) | [设备授权](../private-releases.md) · [迁移和回退](../gateway-upgrade.md) · [发布](../mobile-release.md) |
| 移动端首要体验要求 | Android 与鸿蒙的前后台切换、历史阅读和输入 | [后台恢复无感](../frontend-maintenance.md#后台恢复无感) · [验收场景](../../tests/README.md#后台恢复无感验收) |
| 移动端正文连续性 | [Android 阅读窗口](../../mobile/flutter/lib/timeline_window.dart) · [鸿蒙有序页](../../mobile/harmony/entry/src/main/ets/services/ArchiveReader.ets) · [区间核对](../../bridge/features/sessions/sync.py) | [改造记录和验收矩阵](mobile-timeline-plan.md) · [复现入口](../../tests/README.md#正文窗口与段落滚动) |
| 移动端后台保持 | [整机任务](../../bridge/features/sessions/task_status.py) · [只读正文](../../bridge/api/background.py) · [Android 交接](../../mobile/flutter/lib/background_sync.dart) · [鸿蒙短时收尾](../../mobile/harmony/entry/src/main/ets/services/BackgroundSession.ets) | [模式、限制与验收](mobile-background-plan.md) |
| 移动端会话所有权 | [Android 状态库](../../mobile/flutter/lib/session_store.dart)和[生命周期](../../mobile/flutter/lib/session_runtime.dart) · [鸿蒙窗口与编辑归属](../../mobile/harmony/entry/src/main/ets/services/SessionRuntime.ets) | [恢复流程](../../ARCHITECTURE.md#移动端会话如何恢复) · [实施计划与验收进度](mobile-session-continuity-plan.md) |
| 恢复读取与订阅 | [目标核验](../../bridge/api/session_resume.py) · [订阅接续](../../bridge/api/updates.py) · [共享观察源](../../bridge/features/network/updates.py) | [行为回放和成本对照](../../tests/README.md#会话接续隔离回放) |
| 启动、停止、Serve、设备身份 | `run.py`、`bridge/api/tailnet.py`、`bridge/api/httpd.py` | [部署](../tailscale.md) |
| 后端组装、会话归属、审批和回执 | `bridge/app/`、`bridge/features/sessions/` | [历史与实时控制](history-control-separation.md) |
| Codex、Claude、DeepSeek 等客户端协议 | `bridge/clients/` | [CLI](../codex-cli.md) · [DSH](../deepseek-harness.md) |
| 文件、Git、终端、通知 | `bridge/features/` 下的 workspace、terminals、notifications | [文件与用量](file-actions-and-client-usage.md) |
| 原生系统操作与窗口捕获 | `bridge/platforms/` | [平台边界](../../bridge/platforms/README.md) |
| 移动端离线预览 | [本地资源](../../mobile/shared/README.md) | [完整性检查](../../tests/mobile-assets.test.cjs) |
| Android 入口、状态、设备存储与传输 | `mobile/flutter/lib/`、`mobile/flutter/android/` | [构建与验证](../../mobile/flutter/README.md) |
| 鸿蒙工作台、阅读、归档与流媒体 | `mobile/harmony/entry/src/main/` | [ArkUI 开发入口](harmony-arkts-visual-handoff.md) · [草图与串流](harmony-sketch-stream.md) |
| 两端内嵌私网 | `mobile/harmony/tsnet/`、`mobile/flutter/tool/build_tsnet.sh` | [私网链路](private-link.md) |

## 修改边界

共享业务在 features，客户端协议在 clients，平台实现只负责系统操作。平台不能反向导入业务、客户端或应用组装模块。新增依赖要通过[模块检查](../../scripts/check-boundaries.py)，[历史例外](dependency-exceptions.json)现已清空。测试同时核对空清单、实际导入方向和独立进程加载，禁止新增例外绕过检查。

[私有文件](../../bridge/features/private_files.py)、[桌面偏好](../../bridge/features/clients/preferences.py)、[字段错误](../../bridge/features/validation.py)、[业务 SSH](../../bridge/features/network/ssh.py)和[终端调度](../../bridge/features/terminals/operations.py)均由共享层提供。远端脚本只接收独立源码。终端路由由各自入口确认原目标，授权后再进入共享调度。历史读取分别见 [Codex](../../bridge/features/sessions/history_source.py) 与[桌面应用](../../bridge/clients/desktop_history.py)。

网关不提供网页。移动端渲染资源限本地白名单。SSH 端注入的源码应能脱离本机包独立执行，核对[网关资源清单](../../scripts/gateway-resources.json)。

鸿蒙界面先读[前端规范](../frontend-maintenance.md)。[功能矩阵](harmony-native-coverage.md)、[真机对照](harmony-visual-progress.md)和[串流记录](harmony-workbench-polish.md)按测试批次阅读。

[旧路径对照](path-map.json)仅列出仍保留的代码。使用现行路径导入模块。
