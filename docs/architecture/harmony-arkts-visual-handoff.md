# Code Assitant 鸿蒙原生开发入口

鸿蒙主项目位于 [mobile/harmony](../../mobile/harmony/README.md)。本页定位实现与验证入口，设计规则统一维护在[前端维护规范](../frontend-maintenance.md)。设备只覆盖现有 8.8 英寸 MatePad Mini。改动范围与真机授权以当前任务为准。

## 按功能定位源码

以下路径相对于 [entry/src/main/ets](../../mobile/harmony/entry/src/main/ets)。

| 功能 | 页面与服务 | 调整时核对 |
| --- | --- | --- |
| 启动、通知、连接 | `entryability/EntryAbility.ets`、`pages/Index.ets`、`services/PrivateNetwork.ets`、`services/NotificationRoute.ets` | 身份、通知优先级、系统前后台 |
| 本机预览与目录 | `services/StartupReading.ets`、`services/OfflineArchive.ets`、`services/WorkspaceCatalog.ets`、`pages/WorkspacePage.ets` | 同一会话的预览和在线页共用阅读列表，目录刷新不抢选中项 |
| 侧滑与布局 | `services/RailGesture.ets`、`services/ProjectTools.ets`、`pages/WorkspacePage.ets` | 系统边缘、横滚、反向取消、返回顺序 |
| 会话操作 | `pages/SessionMenu.ets`、`services/SessionAction.ets`、`services/OnlineReader.ets`、`services/SessionWindow.ets`、`pages/ConversationWindow.ets` | 长按目标与当前编辑器隔离，独立窗口不持有写入权 |
| 阅读与增量更新 | `services/RowUpdates.ets`、`pages/ReadingThumbnail.ets`、`pages/ReadingPage.ets`、`pages/ReadingMessage.ets`、`pages/ReadingProcess.ets`、`services/ArchiveReader.ets`、`services/OnlineReader.ets`、`services/SessionSubscription.ets` | 消息键、局部增删、段落合并、图片复核、分页边界、活动顺序、锚点及整轮操作 |
| 输入、命令和审批 | `pages/ConversationInput.ets`、`pages/DraftPanel.ets`、`pages/CommandMenu.ets`、`pages/ApprovalPanel.ets`、`services/NativeCommands.ets`、`services/Approval.ets`、`services/ComposerCommands.ets` | 活动与表单独立刷新，计划确认与 `/goal` 等命令按真实能力执行 |
| 草图与图片回答 | `pages/SketchBoard.ets`、`services/Sketch.ets`、`pages/ApprovalPanel.ets`、`services/NativeCommands.ets` | 原图、主侧聊、问题版本与附件归属分离，手动确认发送 |
| 安全区、动效与观看专注 | `pages/WindowBackdrop.ets`、`pages/Motion.ets`、`pages/WorkspacePage.ets`、`pages/ReadingPage.ets` | 全屏底色和可交互区分层，保留原阅读控制器。[实现和验收](harmony-workbench-polish.md) |
| 单应用观看 | `pages/WindowPanel.ets`、`services/WindowLink.ets`、`../cpp/window_frame.h`、`../cpp/window_player.h` | 清单仅展示已登记应用，偏好归 `services/StreamPreferences.ets`。仅平板点击后签名，设置与应用卡片独立，系统返回断开，切后台清屏，截帧只取视频表面。[验收条件](harmony-sketch-stream.md) |
| 任务进度与变更审阅 | `pages/TurnShelf.ets`、`services/TurnReview.ets` | 计划来源与轮次、变更统计、差异版本、切换文件时取消过期读取 |
| 右栏 | `pages/ProjectPanel.ets`、`pages/SidePanel.ets`、`pages/TerminalPanel.ets`、`services/SideTransfer.ets`、`services/TerminalOwnership.ets` | 工具可见性与进程、会话生命周期分开 |
| 视觉与设置 | `pages/TypeScale.ets`、`pages/ActionButton.ets`、`pages/WorkspacePage.ets`、`services/WorkspacePreferences.ets` | 主题资源、对话字号、长名称与操作可达性 |

## 数据与写入

原生读取短时保留已核实的展示内容。启动候选每台电脑限一条本机 Codex 或 DeepSeek 主聊，最多十条、合计 131072 个 UTF-16 代码单元。序列化后限 163840 个单元，超限从最早的整条记录开始移除。较长的多段答复按 Markdown 块分组渲染，原文和引用归属不变。身份、账号、归档代次与清理版本须匹配。附件描述、审批凭据和在线写入资格不进预览。参见[阅读连续性](../../.agents/notes/implemented/architecture/2026-12-15-harmony-reading-continuity.md)和[私网生命周期](private-link.md)。

被动查看不启动或切换桌面会话。写入前重新核验目标、账号、会话归属、目录和对应能力。只有显式点击才可请求在电脑端打开。新建只按回执中的会话 ID 打开，列表落后仅重读，不能重复创建。未知结果保留核对依据。旧网页独有的附件、草稿、终端和未确认发送不能推定已交接。参见[单一输入框](../../.agents/notes/implemented/simplification/2026-12-14-harmony-single-composer.md)与[桌面轮次对齐](../../.agents/notes/implemented/architecture/2026-12-14-harmony-desktop-turns.md)。

## 构建和证据

- 入口的可见性、目标与代次通过 [SessionRuntime](../../mobile/harmony/entry/src/main/ets/services/SessionRuntime.ets) 和普通方法访问。此次签名调试包在平板上未取得 ArkUI 组件的访问器值，导致已有电脑和本机账号时仍停在连接页。Node 的 TypeScript 回放不能验证 ArkUI 编译产物。
- 对有已保存地址和预览授权的设备，检查冷启动自动连接、主机不可达时的阅读页、核验中切后台再返回，以及重连成功后列表与输入框的边界。进程号相同也可能已经丢失阅读页。只记录控件类型、边界和阶段，不采集对话内容。逐帧、输入法和真实耗电单独验收。
- 本机预览的编辑归属只保存带版本的比较摘要。旧记录仍可阅读，须在线核验并重存后才可在预览中编辑。原稿非空、有附件或需要核对时，冲突文字暂留当前窗口的“下一条”，不能据此提交、替换原稿或清除待核对发送。

- 原整页宿主已移出本仓库。普通对话由 ArkUI 渲染。局部 Web 入口为 `pages/ReadingPreview.ets` 和 `pages/TerminalPanel.ets`。不得接入整页在线工作台、完整离线网页或通用原生桥。
- [资源准备](../../scripts/prepare-harmony.py)和[构建检查](../../scripts/build-mobile-harmony.py)共同约束资源与许可。核验干净工程、HAP 清单和编译后的入口，排除旧页面及遗留产物。Android 与鸿蒙共享[离线预览源文件](../../mobile/shared/README.md)。
- [使用与覆盖安装](../../mobile/harmony/README.md) · [验收矩阵](harmony-native-coverage.md) · [逐项实测](harmony-visual-progress.md) · [测试入口](../../tests/README.md)。区分本机内容可见、通道可用、在线身份核验、正文更新和允许发送的时间点。
