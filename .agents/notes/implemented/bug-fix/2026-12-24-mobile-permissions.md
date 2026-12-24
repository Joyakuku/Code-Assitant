# Agent Note: 双端权限入口和确认范围

Status: implemented

## Problem

[现有确认流程](2026-12-14-harmony-plan-confirmation.md)要求以当前连接为准。移动端仅识别 Linux 权限标记，遗漏了其他系统上由本机 CLI 提供的策略。DSH 的选项可能在确认期间被禁用或变更说明。

## Decision

[安卓](../../../../mobile/flutter/lib/composer.dart)和[鸿蒙](../../../../mobile/harmony/entry/src/main/ets/services/OnlineReader.ets)只在已核实的本机 CLI 主会话中接受新增的 CLI 权限标记，继续检查发送能力和更改权限的授权。保留旧版 Linux 协议。禁用或可用性异常的 DSH 选项不能提交。鸿蒙在[提交时](../../../../mobile/harmony/entry/src/main/ets/services/NativeCommands.ets)复核用户确认过的选项名称与说明。

## Alternatives considered

仅靠客户端识别运行时会让没有权限目录的旧网关也出现入口。只核对选项标识会把旧说明下的确认沿用到新范围。

## Consequences

撤回能力后，旧选择不能用于写入。桌面权限入口仍须具备独立的策略支持，不继承 CLI 授权。沿用原生面板和完整确认提示。回归覆盖[安卓在线复核](../../../../mobile/flutter/test/composer_test.dart)、[鸿蒙撤权](../../../../tests/harmony-offline-archive.test.cjs)和[鸿蒙选项变更](../../../../tests/harmony-native-commands.test.cjs)。未进行真机验收。
