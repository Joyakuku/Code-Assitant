# Agent Note: 鸿蒙小平板的排版由上游统一维护

Status: implemented

## Problem

同一段对话会在启动预览、在线主聊、侧聊与离线阅读之间切换。以前能分别指定窄宽布局、代码字号、行距、过程和列表显示，旧归档也能覆盖其中一部分。这样的设置增加了排版组合，让升级后的同一内容呈现不一致。用户将目标收窄到现有 8.8 英寸 MatePad Mini，只保留简单字号和主题。

## Decision

鸿蒙外观只提供对话字号与主题，八类设置保留业务入口。主侧聊和本机记录采用同一字号与自动展开规则，按容器计算执行区高度和栏宽。删除分栏调宽及会话宽度偏好，保持正在阅读的锚点、工具实例和临时展开选择。应用窗口使用键盘缩放避让，避免默认整体上移时把提交操作留在键盘后方。

[偏好服务](../../../../mobile/harmony/entry/src/main/ets/services/WorkspacePreferences.ets)仅允许写入字号、主题与独立的启动行为。读取时保留有效旧字号，忽略旧布局键。修改只替换选定字段，不清理未知扩展，也不把旧网页数据当作写入凭证。界面规则随应用版本交付，不增加服务端下发或远程脚本。

启动预览、主侧聊与归档直接使用原始阅读窗口。移除按偏好二次筛选思考、执行和工具图片的路径，避免过滤早先步骤后误判整轮答复边界或错配附件索引。早期的多行预览已由[单行活动与整轮折叠](../architecture/2026-12-14-harmony-desktop-turns.md)替代。用户手动折叠不改变来源和搜索索引。

列表到达末尾时按当前阅读路径记录贴底状态。尺寸改变后再调用 isAtEnd 已无法判断原位置，尤其是旋转后高度变小、侧聊栏宽未变时。新一轮拖动、查找、切页和审批优先于延迟恢复。普通阅读仍使用原消息锚点。第 36、38 批实测字体变化后直接定位和一次校正都不足以保留末尾操作。仅在字号重排后最多复核三次，已贴底立即停止，用户有新操作时放弃。统一滚到底会打断看历史消息的人，统一恢复首段则会让最新回复离开短窗口。

应用版本通过 [VisualFrame](../../../../mobile/harmony/entry/src/main/ets/pages/VisualFrame.ets) 统一品牌区、页头和状态行，通过颜色资源区分导航、当前选项、输入和用户消息。页面继续负责自身滚动与返回，避免统一外壳重新挂载阅读器、终端或编辑器。主页只显示已选应用名称，空白启动不读取最近会话来填充页面。

目录标题与阅读页标题可能来自不同的来源。同一条长对话在目录里已有短名称，正文接口却沿用了完整的多行首问。旧做法要在当前窗口中找到完全一致的首问，翻页就会改变顶栏高度。现在仅对同一会话键采用目录名称，缺少名称时使用短首句或通用标题。原始标题仍用于详情、保存和确认，既不裁去原文，也不向前翻页查找首问。

较早的执行过程如有失败项，摘要保留风险提示。完成且结果完整时收起过程，保留失败步骤供展开查看。整轮失败或待回答时保留可读内容。手动展开优先，审批、真实运行状态、整轮完成判定独立。直接清除错误标记会丢失必要证据，不能用视觉折叠代替状态判断。

## 决策关联

[原生入口](../architecture/2026-12-14-harmony-arkts-primary-and-gesture-sidebar.md)、[小平板布局](../feature/2026-12-13-harmony-tablet-layout.md)、[双侧栏](../feature/2026-12-14-assistant-dual-rail.md)和[设置导航](../feature/2026-12-14-assistant-workspace.md)继续约束导航、生命周期和状态。本文替代其中的设备范围与排版选择。保留[聊天布局](https://github.com/Joyakuku/codex-mobile-bridge/blob/4419d1ad3a3d73db5b8526401a8e4d57dabb3ca6/.agents/notes/implemented/feature/2026-12-08-chat-layout-customization.md)、[列表密度](https://github.com/Joyakuku/codex-mobile-bridge/blob/4419d1ad3a3d73db5b8526401a8e4d57dabb3ca6/.agents/notes/implemented/feature/2026-11-29-chat-list-reading-density.md)及[列表独立字号](https://github.com/Joyakuku/codex-mobile-bridge/blob/4419d1ad3a3d73db5b8526401a8e4d57dabb3ca6/.agents/notes/implemented/feature/2026-11-29-independent-list-reading-and-project-folders.md)对共享网页的约定。其他平台和历史原型的同名规则与当前鸿蒙渲染无关，未发现需要撤回的独立提案。

## Alternatives considered

只隐藏控件改动较小，但旧值仍会影响正文和启动预览。直接删除旧记录能减小存储，却会连带破坏其他字段。保留专门的极小屏断点可以覆盖更多设备，但和当前用户明确选择的平板范围冲突。

## Consequences

仅为这台设备设计，以竖屏为首验。横屏、软键盘和字号变化靠容器伸缩、换行和滚动处理。取消其他设备、邻近尺寸及分屏矩阵。侧聊仍有狭窄容器。应用内放大和固定栏宽样例仅用于检查局部布局。主侧聊输入轨迹见[真机记录](../../../../docs/architecture/harmony-visual-progress.md)。旧绑定未核清的业务写入保持保护。
