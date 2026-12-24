# Agent Note: 后台新问题与原会话恢复

Status: implemented

## Problem

原桌面在连接确认期间上线，安卓可能重复核对失败，鸿蒙可能把运行状态变化当作切换所有者。后台收到最终答复时，安卓缺少空请求列表的证据，鸿蒙最近页可能只有一轮的后半段。延后旧问答还会影响后续新问题的提示。

## Decision

[安卓连接](../../../../mobile/flutter/lib/desktop_attach.dart)先等并发读取结束，再独立核对权限。若原桌面已上线，重新读取成员和编辑状态，省去重复连接。[鸿蒙阅读器](../../../../mobile/harmony/entry/src/main/ets/services/OnlineReader.ets)仅在原会话、账号、目录和所有者等信息相符时接受运行状态从空变为桌面。比较摘要不能授权写入，未确认的操作不重发。

[安卓后台同步](../../../../mobile/flutter/lib/background_sync.dart)用已核实的结束状态、空请求标记和完整正文计算折叠。只给过滤后的本机显示记录附上摘要，保留手动展开和阅读锚点。[鸿蒙阅读页](../../../../mobile/harmony/entry/src/main/ets/pages/ReadingPage.ets)在前台恢复、贴底且空闲时为已完成的长轮次补取至多两页，仍用原版本和游标核对来源。

本决定调整[恢复连续性](../architecture/2026-12-18-mobile-resume-continuity.md)中的询问展示规则。在线复核后，回到同一会话底部且空闲时可以自动展示后台新增的 Codex 问题。已延后的同版问题和审批继续手动处理。安卓只在内存中保留上次的问题版本，鸿蒙复用相同归属下的问答状态。

## Alternatives considered

仅依赖手动补页可以少读历史，但会让同一条答复在上滑后才改变布局。全部问题只保留手动入口可以避免打断编辑，也容易错过新提问。保留每个问题的延后状态能分别处理这两种情况。

## Consequences

未取得后台读取资格时等待前台复核。缺少连续记录、正文不完整或版本变化时不能折叠。旧网关未声明空请求时，安卓在前台核验。回归覆盖[原桌面连接](../../../../mobile/flutter/test/desktop_attach_test.dart)、[后台收起](../../../../mobile/flutter/test/background_sync_test.dart)、[冷启动摘要](../../../../mobile/flutter/test/reading_journal_test.dart)、[问答弹窗](../../../../mobile/flutter/test/question_forms_test.dart)和[鸿蒙阅读](../../../../tests/harmony-offline-archive.test.cjs)。真机调度、输入法和私网联调仍待验证。
