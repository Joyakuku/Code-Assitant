# Agent Note: Code Assistant 鸿蒙私人版启动与工作台

Status: implemented

> 本篇记录旧宿主的取舍与数据边界。当前鸿蒙版使用[原生工作台](../architecture/2026-12-14-harmony-arkts-primary-and-gesture-sidebar.md)和[个人私网](../architecture/2026-12-13-private-only.md)。页面与操作以[现行规范](../../../../docs/frontend-maintenance.md)为准。

## Problem

原生电脑列表与网页导航重复，启动后需要再次选择电脑和会话。共享客户端的主动接续动作会改变被动阅读的语义。个人品牌还可能被公共图标任务覆盖。

## Decision

原生负责私网身份、连接选择和独立验证。仅验证成功才保存最近电脑，网页通过文档内临时标识请求操作。鸿蒙在线工作台复用原 DOM、设置和会话业务，在收到新鲜列表及应用状态后最多自动选取一次最近活动历史。布局沿用[平板适配](2026-12-13-harmony-tablet-layout.md)约束。

鸿蒙图标改为独立 SVG 导出，取代[公共图标](https://github.com/Joyakuku/codex-mobile-bridge/blob/4419d1ad3a3d73db5b8526401a8e4d57dabb3ca6/.agents/notes/implemented/feature/2026-11-17-themed-application-icons.md)对鸿蒙的写入。停用[原更新设计](https://github.com/Joyakuku/codex-mobile-bridge/blob/4419d1ad3a3d73db5b8526401a8e4d57dabb3ca6/.agents/notes/implemented/feature/2026-12-06-harmony-channels-download-update.md)中的版本提示和跳转，保留附件与任务通知。

## Alternatives considered

复制整套聊天网页会使审批和草稿逻辑分叉。让网页直接传入目标网址会扩大原生通道权限。按置顶顺序打开首行可能恢复过时会话。每次回前台重选还会打断正在阅读的内容。

## Consequences

[鸿蒙原生主项目与侧滑导航](../architecture/2026-12-14-harmony-arkts-primary-and-gesture-sidebar.md)记录现行原生入口及资源边界。本文中的整页宿主及可见侧栏开合入口仅作旧版对照。

网关需要加载新版网页清单。浏览器夹具可独立验证布局和请求，设备授权、系统返回与前后台通道仍需真机确认。无连接时由原生提供恢复入口。工作台后续交互见[第二阶段决策](2026-12-14-assistant-workspace.md)。检查步骤见[前端维护规范](../../../../docs/frontend-maintenance.md)。
