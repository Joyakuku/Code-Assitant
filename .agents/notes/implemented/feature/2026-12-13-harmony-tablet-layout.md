# Agent Note: 鸿蒙小平板竖屏与可伸展操作区

Status: implemented

> 本篇记录旧宿主的取舍与数据边界。当前鸿蒙版使用[原生工作台](../architecture/2026-12-14-harmony-arkts-primary-and-gesture-sidebar.md)和[个人私网](../architecture/2026-12-13-private-only.md)。页面与操作以[现行规范](../../../../docs/frontend-maintenance.md)为准。

## Problem

电脑名和管理操作共用一行，更新提示按比例分配按钮宽度。窄分屏和大字号会压缩标签，横屏时固定高度的设置页还可能把关闭按钮推到屏外。

## Decision

[前端维护规范](../../../../docs/frontend-maintenance.md)以 MatePad Mini 竖屏为首验场景。原生文字按钮由内容撑高，长名称独占一行，操作组按空间折行。工具栏与下载区限制各自所占高度并允许滚动，早期[网页壳](https://github.com/Joyakuku/codex-mobile-bridge/blob/4419d1ad3a3d73db5b8526401a8e4d57dabb3ca6/.agents/notes/implemented/feature/2026-11-21-harmony-experimental-shell.md)在旋转时复用同一 Web 控制器。

欢迎、连接、切换电脑、授权、离线账号、阅读和许可页面复用原生字号、行距、留白与明暗语义色。危险操作与普通辅助按钮区分。窄窗详情动作换行，正文以外的上下操作区限制高度并可滚动。WebKit 下右栏观察器在下一帧合并布局变化，避免改变正在观察的容器尺寸。

## Alternatives considered

固定物理分辨率可以直接对照设计稿，但分屏和显示缩放会改变逻辑宽度。单行缩字号能保持控件对齐，却抵消用户的字号选择，仍无法容纳任意长度的主机名。

## Consequences

同一组件覆盖在线和离线操作，长文本会增加行数和滚动距离。源码测试只能检查布局约束，实际换行、键盘避让和旋转后的阅读位置需要真机验收。

鸿蒙私人版后续采用 [Code Assistant](2026-12-13-code-assistant.md) 的独立品牌、对话启动和设置导航，停用旧更新入口。

鸿蒙原生版的设备范围、分栏和外观选项以[小平板统一排版](../simplification/2026-12-14-harmony-tablet-appearance.md)为准。
