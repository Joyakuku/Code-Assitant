# Agent Note: 非当前桌面对话的首次发送

Status: implemented

## Problem

桌面切到另一条对话后，手机有时只能读取原会话。用户要先手动连接才能输入。安卓在网关明确拒绝连接后仍可能提示核对操作。正文没有变化时，快速刷新还可能跳过这条提示的核对。

## Decision

[安卓输入](../../../../mobile/flutter/lib/desktop_attach.dart)和[鸿蒙输入](../../../../mobile/harmony/entry/src/main/ets/services/DraftTransfer.ets)允许在有版本和连接权限的本机 Codex 历史会话编辑普通文字。一次点击最多发起一次连接。连接请求不携带正文。取得原会话的实时状态并确认版本、身份、发送能力和本次输入仍一致后，沿用正常的提交与回执流程。

安卓将连接标记与消息回执分开。明确拒绝时清除本次连接标记。恢复旧标记时，即使正文相同也用新读取得到的身份和权限核对，保留未知消息回执。

[安卓目录](../../../../mobile/flutter/lib/catalog.dart)和[鸿蒙目录](../../../../mobile/harmony/entry/src/main/ets/services/WorkspaceCatalog.ets)只隐藏未归类标题下的路径，保留按工作目录分组与搜索。

## Alternatives considered

浏览历史即激活会话会打断电脑端操作。连接超时后重发可能重复执行。合并未归类分组会丢失原目录边界。

## Consequences

首次发送可能需要等待桌面响应。会话切换、草稿改变或发送权限失效时停止提交。附件、技能和排队等操作仍须取得实时能力。[安卓回归](../../../../mobile/flutter/test/desktop_attach_test.dart)与[鸿蒙回归](../../../../tests/harmony-offline-archive.test.cjs)覆盖接通、拒绝及中途变化。真机已更新，真实消息由用户验证。
