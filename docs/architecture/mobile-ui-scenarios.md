# Android 与鸿蒙交互场景对照

经确认的设计基准为 UI-Plan.md 与 UI-Demo.html，演示文件 SHA-256 为 `8CD7C081876E612086FF511DC281D406FCB3ADBB9615A27D15DBDE9779B45137`。沿用演示编号。更新基准前保留历史对应关系。2026-12-26 用户进一步要求鸿蒙按真实目录标题显示，命令详情固定展开，模型和权限正常展示，发送栏常规高度加高约一半。

## 评审及核查方法

1. 第一轮分别从 Flutter、ArkUI、恢复与安全评审。查出工作区入口会丢失、流式过程中多个结构化完成事件易误报、载入预览后改动工具栏高度会影响锚点。第一次修订把顶栏和工作区按同一入口处理，把事件接纳从控件重建中拆出，检查历史、预览与真实页面三条路径。
2. 第二轮交换平台与故障场景。按 1–106、107–195、196–282 交叉核查。定位工具面板重复挂载、失效行可触发旧引用、恢复后旧终态通知、启动缓存不能替代离线副本等风险。第二次修订补齐原会话、原编辑器、执行代次和授权核验，明确独立窗口与远端窗口的不同边界，再确定实施顺序。
3. 浏览器分别从独立初始状态打开 282 个场景，共 846 次，覆盖 116 个标为边界的场景。18 个场景会强制切到平板预览。另核对每种预览下的 10 条多步操作。浏览器演示使用合成数据，不能据此推断原生权限、可写性或真机通过。

## 阅读说明

两端列保留修改前逐项的差异与源码定位，文件名相对 Flutter 的 lib 和鸿蒙的 pages 或 services。「已有」表示有实现路径，「需改」表示发现缺口，「待核」表示依赖实际能力或版本，「不适用」表示该平台没有对应后端。P0 至 P2 是实现优先级，P3 是针对所有行的适配和回归。参见[当前原生差异](mobile-ui-results.md)和[验收记录](../../VERIFICATION.md)。只验证触点、未执行实际写入的项目不能算真实业务执行成功。

| 号 | 场景 | 优先 | Android 原路径 | 鸿蒙原路径 | 要核验的差异 |
|--:|---|---|---|---|---|
|1|选择电脑|P2|已有 main|已有 ComputerSelection|最近电脑卡片与连接按钮，禁止展示未核验目标|
|2|添加电脑|P2|已有 main gateway|已有 ComputerSelection DeviceAuthentication|手动添加与授权返回，取消不替换原身份|
|3|故障排查|P2|需改 main recovery|需改 RecoveryPanel WorkspacePage|故障排查与后台、诊断联动|
|4|授权返回|P2|已有 main transport|已有 Index DeviceBinding|系统授权返回复核|
|5|会话侧栏|P1|需改 sidebar catalog|需改 WorkspacePage WorkspaceCatalog|整合侧栏底部电脑切换与状态，核对搜索、筛选、无匹配及空结果|
|6|新建对话|P1|已有 sidebar session_action|已有 NewConversation SessionAction|搜索右端创建，检查取消与回执不明只查原键|
|7|会话筛选|P1|已有 sidebar|需改 WorkspacePage WorkspaceCatalog|补未读、运行、待答筛选和重置|
|8|会话操作|P1|已有 session_menu session_action|已有 SessionMenu SessionAction|归档、分支与删除始终复核原目标和范围|
|9|独立只读窗口|P0|已有 session_window|已有 ConversationWindow|独立阅读无写入和引用资格，不缺失阅读控件|
|10|已归档会话|P1|已有 sidebar session_menu|需改 OnlineReader WorkspacePage|归档列表独立查询，按能力显示，保留主目录过滤|
|11|DSH 对话|P0|需改 conversation main|需改 ReadingPage WorkspacePage|空白与各来源共用精简顶栏，按能力提供目标和工具|
|12|DSH 后台任务|P1|已有 tasks task_page|已有 ProjectTools ProjectPanel|DSH 后台任务与 Codex 子任务分离，未送达不可重发|
|13|Codex CLI|P0|需改 conversation main|需改 ReadingPage WorkspacePage|空白与各来源共用精简顶栏，按能力提供目标和工具|
|14|连接失败与重试|P2|已有 main recovery|已有 AssistantWelcome Index|重授权行为解释必须与本端实际身份处理一致|
|15|接入暂不可用|P1|需改 sidebar catalog|需改 WorkspacePage ApplicationList|无应用、无会话、未匹配、刷新失败分别提示|
|16|空对话|P0|需改 conversation main|需改 ReadingPage WorkspacePage|空白与各来源共用精简顶栏，按能力提供目标和工具|
|17|无匹配会话|P1|需改 sidebar catalog|需改 WorkspacePage WorkspaceCatalog|整合侧栏底部电脑切换与状态，核对搜索、筛选、无匹配及空结果|
|18|会话详情|P0|需改 main workspace_drawer|需改 ReadingPage WorkspacePage ProjectPanel|标题进入右栏，保留原会话详情，当前项目和已授权工具可达|
|19|切换与核对接入|P2|已有 application_status catalog|已有 ApplicationPanel ApplicationList|区分未启用、不可用、空目录，原实例刷新不切会话|
|20|对话正文|P0|需改 main conversation|需改 ReadingPage ReadingMessage|检查三段顶栏、预览占位、状态副行和原阅读锚点|
|21|加载更早消息|P2|已有 history_paging body_reader|已有 ReadingPage HistoryScan|更早页或补齐失败可局部重试，保留阅读窗口|
|22|搜索对话内容|P2|已有 message_search search_controls offline_page|需改 ReadingPage ArchiveReader|跨页查找、旧结果和失效锚点可回退，离线不联网|
|23|命令与思考|P0|已有 inline_process context_compaction|已有 ReadingProcess ReadingMessage|逐组折叠、压缩、分页连贯，失败只标行，列表无复制|
|24|命令详情|P0|需改 inline_process activity_sections details|需改 ReadingProcess ReadingMessage|命令详情不自动引用，完整命令及输出选区须显式选择|
|25|命令引用|P0|需改 inline_process activity_sections details|需改 ReadingProcess ReadingMessage|命令详情不自动引用，完整命令及输出选区须显式选择|
|26|上下文压缩|P0|已有 inline_process context_compaction|已有 ReadingProcess ReadingMessage|逐组折叠、压缩、分页连贯，失败只标行，列表无复制|
|27|图片预览|P1|已有 chat_timeline history_image|已有 ReadingProcess ReadingThumbnail|检查多图活动与预览|
|28|代码与表格|P0|需改 answer_controls reply_layout answers|需改 ReadingMessage ReadingPage|移除常驻引用，选区准确、代码可引用，保留复制与更多|
|29|斜杠命令|P1|已有 composer_controls model_picker model_directory|已有 CommandMenu ComposerControls ModelPicker|菜单按真实模型与权限，确认后复核原版本，目录失效不覆盖新选择|
|30|添加附件与工具|P1|需改 attachments draft_files composer_controls|需改 DraftPanel SelectedAttachment|附件准备、失败、删除和重选，未知回执锁定，图片故障留 #6|
|31|工作模式|P1|已有 composer_controls model_picker model_directory|已有 CommandMenu ComposerControls ModelPicker|菜单按真实模型与权限，确认后复核原版本，目录失效不覆盖新选择|
|32|模型与思考强度|P1|已有 composer_controls model_picker model_directory|已有 CommandMenu ComposerControls ModelPicker|菜单按真实模型与权限，确认后复核原版本，目录失效不覆盖新选择|
|33|对话权限|P1|已有 composer_controls model_picker model_directory|已有 CommandMenu ComposerControls ModelPicker|菜单按真实模型与权限，确认后复核原版本，目录失效不覆盖新选择|
|34|选择技能|P1|已有 composer_controls model_picker model_directory|已有 CommandMenu ComposerControls ModelPicker|菜单按真实模型与权限，确认后复核原版本，目录失效不覆盖新选择|
|35|上下文用量|P1|已有 composer_controls model_picker model_directory|已有 CommandMenu ComposerControls ModelPicker|菜单按真实模型与权限，确认后复核原版本，目录失效不覆盖新选择|
|36|选择附件|P1|需改 attachments draft_files composer_controls|需改 DraftPanel SelectedAttachment|附件准备、失败、删除和重选，未知回执锁定，图片故障留 #6|
|37|草图绘制|P1|不适用 question_forms|待核 SketchBoard Sketch ApprovalPanel|鸿蒙草图和原图核验，Android 保留文字问答与图片，不增加草图后端|
|38|消息队列|P1|需改 queue_page outbox_page queue_actions|需改 QueuePanel DraftPanel NativeDraft|管理入口按待发或未知分开，未确认时只核对|
|39|本机待发|P1|需改 queue_page outbox_page queue_actions|需改 QueuePanel DraftPanel NativeDraft|管理入口按待发或未知分开，未确认时只核对|
|40|回执核对|P1|需改 queue_page outbox_page queue_actions|需改 QueuePanel DraftPanel NativeDraft|管理入口按待发或未知分开，未确认时只核对|
|41|待处理审批|P1|已有 question_forms question_button side_page|已有 ApprovalPanel ReadingPage SidePanel|审批、问答、跳过与稍后回答按原请求核对，失效只读|
|42|回答问题|P1|已有 question_forms question_button side_page|已有 ApprovalPanel ReadingPage SidePanel|审批、问答、跳过与稍后回答按原请求核对，失效只读|
|43|草图回答|P1|不适用 question_forms|待核 SketchBoard Sketch ApprovalPanel|鸿蒙草图和原图核验，Android 保留文字问答与图片，不增加草图后端|
|44|计划已就绪|P1|已有 composer_controls question_forms|已有 ApprovalPanel NativeCommands|计划已就绪、修改和执行分离，关闭保留输入|
|45|停止任务确认|P1|已有 conversation workbench|已有 ReadingPage NativeCommands|任务停止前确认，停止结果未知只查原任务|
|46|审批记录|P1|需改 inline_process conversation|需改 ReadingPage ReadingMessage|只读审批历史聚合，不能生成新审批操作|
|47|待回应提示|P1|已有 question_forms question_button side_page|已有 ApprovalPanel ReadingPage SidePanel|审批、问答、跳过与稍后回答按原请求核对，失效只读|
|48|图片活动列表|P1|已有 chat_timeline history_image|已有 ReadingProcess ReadingThumbnail|检查多图活动与预览|
|49|本机待发编辑|P1|需改 queue_page outbox_page queue_actions|需改 QueuePanel DraftPanel NativeDraft|管理入口按待发或未知分开，未确认时只核对|
|50|发送结果待确认|P1|待核 delivery composer_field outbox|待核 NativeDraft DraftPanel OfflineArchive|下一条、原稿、未确认与已送达分离，草稿不误清|
|51|历史消息重试|P2|已有 history_paging body_reader|已有 ReadingPage HistoryScan|更早页或补齐失败可局部重试，保留阅读窗口|
|52|选择文字与引用|P0|需改 answer_controls reply_layout answers|需改 ReadingMessage ReadingPage|移除常驻引用，选区准确、代码可引用，保留复制与更多|
|53|管理目标|P0|需改 composer composer_controls conversation|需改 DraftPanel ComposerCommands ConversationInput|管理和展示分离，完成收起，待核对状态禁改|
|54|新建目标|P0|需改 composer composer_controls conversation|需改 DraftPanel ComposerCommands ConversationInput|管理和展示分离，完成收起，待核对状态禁改|
|55|目标 · 进行中|P0|需改 composer composer_controls conversation|需改 DraftPanel ComposerCommands ConversationInput|管理和展示分离，完成收起，待核对状态禁改|
|56|目标 · 已暂停|P0|需改 composer composer_controls conversation|需改 DraftPanel ComposerCommands ConversationInput|管理和展示分离，完成收起，待核对状态禁改|
|57|目标 · 受阻|P0|需改 composer composer_controls conversation|需改 DraftPanel ComposerCommands ConversationInput|管理和展示分离，完成收起，待核对状态禁改|
|58|目标 · 用量受限|P0|需改 composer composer_controls conversation|需改 DraftPanel ComposerCommands ConversationInput|管理和展示分离，完成收起，待核对状态禁改|
|59|目标 · 预算受限|P0|需改 composer composer_controls conversation|需改 DraftPanel ComposerCommands ConversationInput|管理和展示分离，完成收起，待核对状态禁改|
|60|目标 · 已完成|P0|需改 composer composer_controls conversation|需改 DraftPanel ComposerCommands ConversationInput|管理和展示分离，完成收起，待核对状态禁改|
|61|离线编辑|P0|待核 main session_resume|待核 ReadingPage WorkspacePage|等候核验时保留原处和草稿，不授予新增权限|
|62|恢复连接|P0|待核 main session_resume|待核 ReadingPage WorkspacePage|等候核验时保留原处和草稿，不授予新增权限|
|63|连接诊断|P2|需改 network_timing_view timing_page settings_page|需改 WorkspacePage NetworkProbe|连接阶段与诊断摘要，复制脱敏|
|64|测试网络|P2|已有 network_timing_view network_probe timing_page|已有 RecoveryPanel NetworkProbe|分段耗时与诊断可回退，失败不抹除当前内容|
|65|本次运行耗时|P2|已有 network_timing_view network_probe timing_page|已有 RecoveryPanel NetworkProbe|分段耗时与诊断可回退，失败不抹除当前内容|
|66|本机阅读与恢复|P0|待核 main session_resume|待核 ReadingPage WorkspacePage|等候核验时保留原处和草稿，不授予新增权限|
|67|工作区侧栏|P0|需改 main workspace_drawer|需改 ReadingPage WorkspacePage ProjectPanel|标题进入右栏，保留原会话详情，当前项目和已授权工具可达|
|68|项目文件|P1|已有 project_page file_controls|需改 ProjectPanel ConversationInput|普通预览接回同一原稿的文件引用，仍核对原目录和资格|
|69|文档阅读|P1|已有 project_page file_controls|需改 ProjectPanel ConversationInput|普通预览接回同一原稿的文件引用，仍核对原目录和资格|
|70|文件引用|P1|已有 project_page file_controls|需改 ProjectPanel ConversationInput|普通预览接回同一原稿的文件引用，仍核对原目录和资格|
|71|Git 变更|P1|已有 git_action git_dialog|已有 GitReview ProjectGit|变更、分支与冲突按原工作区，待核对时不重放提交|
|72|提交历史|P1|已有 git_action git_dialog|已有 GitReview ProjectGit|变更、分支与冲突按原工作区，待核对时不重放提交|
|73|项目分支|P1|已有 git_action git_dialog|已有 GitReview ProjectGit|变更、分支与冲突按原工作区，待核对时不重放提交|
|74|项目终端|P1|已有 terminal_page terminal_editor|已有 TerminalPanel TerminalLink|键盘快捷键、补全、失联和已退出可区分，切页不启动命令|
|75|侧聊|P1|需改 side_page side_chat side_actions|需改 SidePanel SideComposer SideTransfer|侧聊引用与输入独立，审批和队列按原目标，退回不结束任务|
|76|本轮任务与变更|P1|需改 turn_page turn_review|需改 TurnShelf TurnReview|工作区保留本轮信息，按原轮次查看变更、过期和过限|
|77|子智能体|P0|需改 workbench tasks task_page|需改 ReadingPage ArchiveReader ProjectTools|仅确认实时子任务终态，合并和去重，点击进入已核验详情或列表|
|78|完成提醒动画|P0|需改 workbench tasks task_page|需改 ReadingPage ArchiveReader ProjectTools|仅确认实时子任务终态，合并和去重，点击进入已核验详情或列表|
|79|保存离线记录|P2|已有 offline_page offline_batch_page offline_capture offline_cleanup|需改 HistoryTransfer OfflineArchive Index WorkspacePage|显式保存与本机清理分开，核对账号、版本和所选范围|
|80|应用串流 · 平板|P1|不适用 sidebar|需改 WorkspacePage WindowPanel|底栏顺序和设备能力双重约束，离线可见受限|
|81|观看与控制 · 平板|P2|不适用 sidebar|已有 WindowPanel WindowLink|串流电脑窗口、控制与退出只在支持设备按资格验|
|82|截帧标注 · 平板|P2|不适用 sidebar|已有 WindowPanel WindowLink|串流电脑窗口、控制与退出只在支持设备按资格验|
|83|文件上传与下载|P1|已有 project_transfer download_cache|已有 ProjectUpload AttachmentDownload|文件上传下载、续传及完整性校验，不复用聊天图片写入|
|84|项目图片|P1|已有 project_page file_controls|需改 ProjectPanel ConversationInput|普通预览接回同一原稿的文件引用，仍核对原目录和资格|
|85|本轮净变更与累计修改|P1|需改 turn_page turn_review|需改 TurnShelf TurnReview|工作区保留本轮信息，按原轮次查看变更、过期和过限|
|86|侧聊列表|P1|需改 side_page side_chat side_actions|需改 SidePanel SideComposer SideTransfer|侧聊引用与输入独立，审批和队列按原目标，退回不结束任务|
|87|新建侧聊|P1|需改 side_page side_chat side_actions|需改 SidePanel SideComposer SideTransfer|侧聊引用与输入独立，审批和队列按原目标，退回不结束任务|
|88|编写终端输入|P1|已有 terminal_page terminal_editor|已有 TerminalPanel TerminalLink|键盘快捷键、补全、失联和已退出可区分，切页不启动命令|
|89|串流设置 · 平板|P2|不适用 sidebar|已有 WindowPanel WindowLink|串流电脑窗口、控制与退出只在支持设备按资格验|
|90|串流组件缺失 · 平板|P2|不适用 sidebar|已有 WindowPanel WindowLink|串流电脑窗口、控制与退出只在支持设备按资格验|
|91|设置首页|P2|待核 settings_page preferences offline_cleanup|待核 WorkspacePage WorkspacePreferences ApplicationPanel|设置分组、权限、外观、存储与清理逐级返回|
|92|通用与后台保持|P2|已有 settings_page offline_page|需改 WorkspacePage WorkspacePreferences|后台模式、启动预览与本地存储明确分组和清理范围|
|93|外观与字号|P2|待核 settings_page preferences offline_cleanup|待核 WorkspacePage WorkspacePreferences ApplicationPanel|设置分组、权限、外观、存储与清理逐级返回|
|94|电脑与连接|P2|需改 network_timing_view timing_page settings_page|需改 WorkspacePage NetworkProbe|连接阶段与诊断摘要，复制脱敏|
|95|应用管理|P2|待核 settings_page preferences offline_cleanup|待核 WorkspacePage WorkspacePreferences ApplicationPanel|设置分组、权限、外观、存储与清理逐级返回|
|96|通知与渠道|P2|已有 task_alerts workspace_alerts|已有 DeliveryPanel TaskNotifications NotificationRoute|设备通知和前台胶囊分开，原目标过期不跳转|
|97|数据与存储|P2|已有 settings_page offline_page|需改 WorkspacePage WorkspacePreferences|后台模式、启动预览与本地存储明确分组和清理范围|
|98|离线记录|P2|已有 offline_page offline_batch_page offline_capture offline_cleanup|需改 HistoryTransfer OfflineArchive Index WorkspacePage|显式保存与本机清理分开，核对账号、版本和所选范围|
|99|离线阅读与草稿|P2|需改 offline_page offline_draft offline_batch_page offline_quotes|需改 WorkspacePage OfflineArchive ReadingMessage|离线副本隔离，草稿和引用按本机范围，保留清理与存储错误|
|100|清理本机数据|P2|已有 offline_page offline_batch_page offline_capture offline_cleanup|需改 HistoryTransfer OfflineArchive Index WorkspacePage|显式保存与本机清理分开，核对账号、版本和所选范围|
|101|服务商额度|P2|已有 quota_page provider_quota|已有 QuotaPanel ProviderQuota|额度、重置时间、未配置和不可用分开|
|102|关于|P2|待核 settings_page preferences offline_cleanup|待核 WorkspacePage WorkspacePreferences ApplicationPanel|设置分组、权限、外观、存储与清理逐级返回|
|103|版本更新|P2|已有 release_page release_controller|已有 ReleasePanel ReleaseFlow|下载、签名、授权和安装各自确认，恢复不重复提交|
|104|开源许可|P2|待核 settings_page preferences offline_cleanup|待核 WorkspacePage WorkspacePreferences ApplicationPanel|设置分组、权限、外观、存储与清理逐级返回|
|105|批量保存对话|P2|已有 offline_page offline_batch_page offline_capture offline_cleanup|需改 HistoryTransfer OfflineArchive Index WorkspacePage|显式保存与本机清理分开，核对账号、版本和所选范围|
|106|保存进度|P2|已有 offline_page offline_batch_page offline_capture offline_cleanup|需改 HistoryTransfer OfflineArchive Index WorkspacePage|显式保存与本机清理分开，核对账号、版本和所选范围|
|107|答复操作|P0|需改 answer_controls reply_layout answers|需改 ReadingMessage ReadingPage|移除常驻引用，选区准确、代码可引用，保留复制与更多|
|108|引用所选文字|P0|需改 answer_controls reply_layout answers|需改 ReadingMessage ReadingPage|移除常驻引用，选区准确、代码可引用，保留复制与更多|
|109|查看引用路径|P0|需改 message_paths answer_controls|需改 ReadingPage ReadingMessage|答复更多进入引用路径列表，保留路径授权|
|110|答复文件与源码|P0|已有 answer_controls document_reader|需改 ReadingDocument ReadingPage|文档源码与筛选行，重开时核对版本|
|111|源码筛选行|P0|已有 answer_controls document_reader|需改 ReadingDocument ReadingPage|文档源码与筛选行，重开时核对版本|
|112|预览公式|P0|需改 reading_preview reply_syntax|需改 ReadingPreview|渲染与源码可切换，复制源码与失败重试仅在局部白名单内|
|113|Mermaid 图表|P0|需改 reading_preview reply_syntax|需改 ReadingPreview|渲染与源码可切换，复制源码与失败重试仅在局部白名单内|
|114|另存图片|P2|已有 history_image offline_file_page|需改 ReadingPicture ReadingMessage HistoryTransfer|只允许保存授权的原始附件，预览不得冒充原图|
|115|完整执行过程|P0|需改 details inline_process|需改 ReadingProcess ReadingPage|原步骤全文、分页及精确选区，已截断部分不作完整引用|
|116|查看步骤全文|P0|需改 details inline_process|需改 ReadingProcess ReadingPage|原步骤全文、分页及精确选区，已截断部分不作完整引用|
|117|过程分页|P0|需改 details inline_process|需改 ReadingProcess ReadingPage|原步骤全文、分页及精确选区，已截断部分不作完整引用|
|118|在线快照与本机记录|P2|待核 offline_page retained_page|已有 ReadingPage|本机记录和在线只读核对不改变当前会话|
|119|搜索离线内容|P2|已有 message_search search_controls offline_page|需改 ReadingPage ArchiveReader|跨页查找、旧结果和失效锚点可回退，离线不联网|
|120|搜索侧聊内容|P2|已有 message_search search_controls offline_page|需改 ReadingPage ArchiveReader|跨页查找、旧结果和失效锚点可回退，离线不联网|
|121|从答复新建分支|P1|需改 session_action answer_controls|需改 SessionMenu ReadingMessage|从特定答复分支复核原轮次，不得默选另一条|
|122|保留下一条草稿|P1|已有 conversation|需改 ConversationInput DraftPanel|保留下一条选择和放入空白输入框，绝不自动发送|
|123|本机待发逐条处理|P1|已有 outbox_page outbox_actions|已有 DraftPanel NativeDraft|逐条处理本机待发|
|124|桌面队列 · 只读|P1|已有 queue_page queue_actions queue_journal|已有 QueuePanel MessageQueue|编辑、移除与桌面只读队列，原条目变更不覆盖|
|125|消息送达记录|P1|待核 message_queue queue_page|待核 MessageQueue QueuePanel|只呈现有证据的消息状态和记录|
|126|侧聊附件与模型|P1|需改 side_page side_actions|需改 SideComposer SidePanel|原目标核验，回执查询与操作菜单可达|
|127|侧聊消息队列|P1|需改 side_page side_chat side_actions|需改 SidePanel SideComposer SideTransfer|侧聊引用与输入独立，审批和队列按原目标，退回不结束任务|
|128|查看侧聊审批|P1|已有 question_forms question_button side_page|已有 ApprovalPanel ReadingPage SidePanel|审批、问答、跳过与稍后回答按原请求核对，失效只读|
|129|回答侧聊问题|P1|已有 question_forms question_button side_page|已有 ApprovalPanel ReadingPage SidePanel|审批、问答、跳过与稍后回答按原请求核对，失效只读|
|130|查询侧聊发送回执|P1|需改 side_page side_actions|需改 SideComposer SidePanel|原目标核验，回执查询与操作菜单可达|
|131|子智能体任务详情|P0|需改 workbench tasks task_page|需改 ReadingPage ArchiveReader ProjectTools|仅确认实时子任务终态，合并和去重，点击进入已核验详情或列表|
|132|附件与上传限制|P1|需改 attachments draft_files composer_controls|需改 DraftPanel SelectedAttachment|附件准备、失败、删除和重选，未知回执锁定，图片故障留 #6|
|133|选择草图底图|P1|不适用 question_forms|待核 SketchBoard Sketch ApprovalPanel|鸿蒙草图和原图核验，Android 保留文字问答与图片，不增加草图后端|
|134|模型目录与翻页|P1|已有 composer_controls model_picker model_directory|已有 CommandMenu ComposerControls ModelPicker|菜单按真实模型与权限，确认后复核原版本，目录失效不覆盖新选择|
|135|临时侧聊结束确认|P1|需改 side_page side_chat side_actions|需改 SidePanel SideComposer SideTransfer|侧聊引用与输入独立，审批和队列按原目标，退回不结束任务|
|136|上传到项目|P1|已有 project_transfer download_cache|已有 ProjectUpload AttachmentDownload|文件上传下载、续传及完整性校验，不复用聊天图片写入|
|137|选择保存位置|P1|已有 project_transfer download_cache|已有 ProjectUpload AttachmentDownload|文件上传下载、续传及完整性校验，不复用聊天图片写入|
|138|下载文件夹 ZIP|P1|已有 project_transfer download_cache|已有 ProjectUpload AttachmentDownload|文件上传下载、续传及完整性校验，不复用聊天图片写入|
|139|创建并切换分支|P1|已有 git_action git_dialog|已有 GitReview ProjectGit|变更、分支与冲突按原工作区，待核对时不重放提交|
|140|终端快捷键|P1|已有 terminal_page terminal_editor|已有 TerminalPanel TerminalLink|键盘快捷键、补全、失联和已退出可区分，切页不启动命令|
|141|接入实例|P2|已有 application_status catalog|已有 ApplicationPanel ApplicationList|区分未启用、不可用、空目录，原实例刷新不切会话|
|142|应用连接状态|P2|已有 application_status catalog|已有 ApplicationPanel ApplicationList|区分未启用、不可用、空目录，原实例刷新不切会话|
|143|首次授权流程|P2|已有 main gateway|已有 ComputerSelection DeviceAuthentication|手动添加与授权返回，取消不替换原身份|
|144|连接进度|P0|已有 route_recovery launch_reading session_resume session_runtime|已有 ReadRecovery SessionRuntime ReadingPage PrivateNetwork|按授权先读后核验，弱网、后台、换号、预览均不跨目标授予写入|
|145|连接原桌面会话|P1|已有 conversation desktop_attach|待核 ReadingPage OnlineReader|原桌面与 WSL 仅按现有目标能力执行，等待用户确认|
|146|本机副本验证|P2|已有 retained_page retained_records|已有 Index DeviceAuthentication|原账号与设备验证，失败保留锁定|
|147|离线附件|P2|已有 history_image offline_file_page|需改 ReadingPicture ReadingMessage HistoryTransfer|只允许保存授权的原始附件，预览不得冒充原图|
|148|查找旧版草稿|P2|已有 offline_page|不适用 OfflineArchive|仅本端旧记录制式，鸿蒙不解析安卓索引|
|149|设备提醒记录|P2|待核 task_alerts workspace_alerts|需改 TaskNotifications DeliveryPanel|只保留脱敏的本次提醒投递状态，独立于胶囊|
|150|网络诊断档位|P2|已有 network_timing_view network_probe timing_page|已有 RecoveryPanel NetworkProbe|分段耗时与诊断可回退，失败不抹除当前内容|
|151|操作耗时明细|P2|已有 network_timing_view network_probe timing_page|已有 RecoveryPanel NetworkProbe|分段耗时与诊断可回退，失败不抹除当前内容|
|152|服务商重置时间|P2|已有 quota_page provider_quota|已有 QuotaPanel ProviderQuota|额度、重置时间、未配置和不可用分开|
|153|安装包与下载进度|P2|已有 release_page release_controller|已有 ReleasePanel ReleaseFlow|下载、签名、授权和安装各自确认，恢复不重复提交|
|154|串流偏好与鼠标|P2|不适用 sidebar|已有 WindowPanel WindowLink|串流电脑窗口、控制与退出只在支持设备按资格验|
|155|串流性能信息|P2|不适用 sidebar|已有 WindowPanel WindowLink|串流电脑窗口、控制与退出只在支持设备按资格验|
|156|截帧加入草稿确认|P2|不适用 sidebar|已有 WindowPanel WindowLink|串流电脑窗口、控制与退出只在支持设备按资格验|
|157|边界 · 网络不可用|P0|已有 route_recovery launch_reading session_resume session_runtime|已有 ReadRecovery SessionRuntime ReadingPage PrivateNetwork|按授权先读后核验，弱网、后台、换号、预览均不跨目标授予写入|
|158|边界 · 网关超时|P0|已有 route_recovery launch_reading session_resume session_runtime|已有 ReadRecovery SessionRuntime ReadingPage PrivateNetwork|按授权先读后核验，弱网、后台、换号、预览均不跨目标授予写入|
|159|边界 · 订阅中断|P0|已有 route_recovery launch_reading session_resume session_runtime|已有 ReadRecovery SessionRuntime ReadingPage PrivateNetwork|按授权先读后核验，弱网、后台、换号、预览均不跨目标授予写入|
|160|边界 · 历史仍在准备|P2|已有 history_paging body_reader|已有 ReadingPage HistoryScan|更早页或补齐失败可局部重试，保留阅读窗口|
|161|边界 · 历史游标失效|P2|已有 history_paging body_reader|已有 ReadingPage HistoryScan|更早页或补齐失败可局部重试，保留阅读窗口|
|162|边界 · 补齐中间的消息|P2|已有 history_paging body_reader|已有 ReadingPage HistoryScan|更早页或补齐失败可局部重试，保留阅读窗口|
|163|边界 · 正文未读完|P0|已有 body_reader answers|已有 ReadingMessage OnlineReader|不完整、被修订的正文不能借历史快照整段引用|
|164|边界 · 本机预览只读|P0|已有 route_recovery launch_reading session_resume session_runtime|已有 ReadRecovery SessionRuntime ReadingPage PrivateNetwork|按授权先读后核验，弱网、后台、换号、预览均不跨目标授予写入|
|165|边界 · 未取得发送权限|P0|已有 route_recovery launch_reading session_resume session_runtime|已有 ReadRecovery SessionRuntime ReadingPage PrivateNetwork|按授权先读后核验，弱网、后台、换号、预览均不跨目标授予写入|
|166|边界 · 原会话已变化|P0|已有 route_recovery launch_reading session_resume session_runtime|已有 ReadRecovery SessionRuntime ReadingPage PrivateNetwork|按授权先读后核验，弱网、后台、换号、预览均不跨目标授予写入|
|167|边界 · 没有可用应用|P1|需改 sidebar catalog|需改 WorkspacePage ApplicationList|无应用、无会话、未匹配、刷新失败分别提示|
|168|边界 · 会话目录读取失败|P1|需改 sidebar catalog|需改 WorkspacePage ApplicationList|无应用、无会话、未匹配、刷新失败分别提示|
|169|边界 · 无会话记录|P1|需改 sidebar catalog|需改 WorkspacePage ApplicationList|无应用、无会话、未匹配、刷新失败分别提示|
|170|边界 · 创建结果不确定|P1|已有 sidebar session_action|已有 NewConversation SessionAction|搜索右端创建，检查取消与回执不明只查原键|
|171|边界 · 删除范围已变化|P1|已有 session_menu session_action|已有 SessionMenu SessionAction|归档、分支与删除始终复核原目标和范围|
|172|边界 · 登录已变化|P0|已有 route_recovery launch_reading session_resume session_runtime|已有 ReadRecovery SessionRuntime ReadingPage PrivateNetwork|按授权先读后核验，弱网、后台、换号、预览均不跨目标授予写入|
|173|边界 · 网络测试异常|P2|已有 network_timing_view network_probe timing_page|已有 RecoveryPanel NetworkProbe|分段耗时与诊断可回退，失败不抹除当前内容|
|174|边界 · 历史账号不可用|P2|已有 retained_page retained_records|已有 Index DeviceAuthentication|原账号与设备验证，失败保留锁定|
|175|边界 · 通知目标失效|P2|已有 task_alerts workspace_alerts|已有 DeliveryPanel TaskNotifications NotificationRoute|设备通知和前台胶囊分开，原目标过期不跳转|
|176|边界 · 原桌面已有草稿|P0|已有 route_recovery launch_reading session_resume session_runtime|已有 ReadRecovery SessionRuntime ReadingPage PrivateNetwork|按授权先读后核验，弱网、后台、换号、预览均不跨目标授予写入|
|177|边界 · 未启用 DSH|P2|已有 application_status catalog|已有 ApplicationPanel ApplicationList|区分未启用、不可用、空目录，原实例刷新不切会话|
|178|边界 · 仅本机历史|P0|已有 route_recovery launch_reading session_resume session_runtime|已有 ReadRecovery SessionRuntime ReadingPage PrivateNetwork|按授权先读后核验，弱网、后台、换号、预览均不跨目标授予写入|
|179|边界 · 空文件|P0|待核 answer_controls document_reader|待核 ReadingDocument OnlineReader ReadingPage|答复文件错误分层，拒绝过期授权及另存，重开复核|
|180|边界 · 超过文件预览限制|P0|待核 answer_controls document_reader|待核 ReadingDocument OnlineReader ReadingPage|答复文件错误分层，拒绝过期授权及另存，重开复核|
|181|边界 · 非文本答复文件|P0|待核 answer_controls document_reader|待核 ReadingDocument OnlineReader ReadingPage|答复文件错误分层，拒绝过期授权及另存，重开复核|
|182|边界 · 引用行已删除|P0|待核 answer_controls document_reader|待核 ReadingDocument OnlineReader ReadingPage|答复文件错误分层，拒绝过期授权及另存，重开复核|
|183|边界 · 校验失败|P0|待核 answer_controls document_reader|待核 ReadingDocument OnlineReader ReadingPage|答复文件错误分层，拒绝过期授权及另存，重开复核|
|184|边界 · 答复已更新|P0|待核 answer_controls document_reader|待核 ReadingDocument OnlineReader ReadingPage|答复文件错误分层，拒绝过期授权及另存，重开复核|
|185|边界 · 公式渲染失败|P0|需改 reading_preview reply_syntax|需改 ReadingPreview|渲染与源码可切换，复制源码与失败重试仅在局部白名单内|
|186|边界 · 图表渲染失败|P0|需改 reading_preview reply_syntax|需改 ReadingPreview|渲染与源码可切换，复制源码与失败重试仅在局部白名单内|
|187|边界 · 附件回执未确认|P1|需改 attachments draft_files composer_controls|需改 DraftPanel SelectedAttachment|附件准备、失败、删除和重选，未知回执锁定，图片故障留 #6|
|188|边界 · 目标仅支持纯文本|P0|需改 composer_controls|需改 DraftPanel|纯文本目标与附件技能引用冲突时说明原因并禁编辑|
|189|边界 · 正文与引用超长|P0|需改 draft_quotes quote_bar|需改 NativeDraft DraftPanel|原引用段数与字符上限，最后移除无残留|
|190|边界 · 引用达到上限|P0|需改 draft_quotes quote_bar|需改 NativeDraft DraftPanel|原引用段数与字符上限，最后移除无残留|
|191|边界 · 文件类型错误|P1|需改 attachments draft_files composer_controls|需改 DraftPanel SelectedAttachment|附件准备、失败、删除和重选，未知回执锁定，图片故障留 #6|
|192|边界 · 附件超过限制|P1|需改 attachments draft_files composer_controls|需改 DraftPanel SelectedAttachment|附件准备、失败、删除和重选，未知回执锁定，图片故障留 #6|
|193|边界 · 底图不可用|P1|不适用 question_forms|待核 SketchBoard Sketch ApprovalPanel|鸿蒙草图和原图核验，Android 保留文字问答与图片，不增加草图后端|
|194|边界 · 画布笔画上限|P1|不适用 question_forms|待核 SketchBoard Sketch ApprovalPanel|鸿蒙草图和原图核验，Android 保留文字问答与图片，不增加草图后端|
|195|边界 · 标注上传未确认|P1|不适用 question_forms|待核 SketchBoard Sketch ApprovalPanel|鸿蒙草图和原图核验，Android 保留文字问答与图片，不增加草图后端|
|196|边界 · 上次写入未确认|P1|需改 workbench queue_actions conversation|需改 ReadingPage DraftPanel ConversationInput|按动作分类核对，只有消息可查消息回执|
|197|边界 · 审批回执不匹配|P1|需改 workbench queue_actions conversation|需改 ReadingPage DraftPanel ConversationInput|按动作分类核对，只有消息可查消息回执|
|198|边界 · 目标结果待核对|P0|需改 composer composer_controls conversation|需改 DraftPanel ComposerCommands ConversationInput|管理和展示分离，完成收起，待核对状态禁改|
|199|边界 · 权限结果待核对|P1|需改 workbench queue_actions conversation|需改 ReadingPage DraftPanel ConversationInput|按动作分类核对，只有消息可查消息回执|
|200|边界 · 模型目录为空|P1|已有 composer_controls model_picker model_directory|已有 CommandMenu ComposerControls ModelPicker|空目录保留当前显示，不伪造可选项|
|201|边界 · 模型目录过期|P1|已有 composer_controls model_picker model_directory|已有 CommandMenu ComposerControls ModelPicker|过期项不可选，刷新后原选择绑定仍一致|
|202|边界 · 技能目录不可用|P1|已有 composer_controls model_picker model_directory|已有 CommandMenu ComposerControls ModelPicker|刷新失败时缓存展示与禁选分开|
|203|边界 · 自定义权限|P1|已有 composer_controls model_picker model_directory|已有 CommandMenu ComposerControls ModelPicker|自定义值不可静默降为预设值|
|204|边界 · 计划有修改|P1|已有 composer_controls question_forms|已有 ApprovalPanel NativeCommands|编辑后变更或切会话时不执行旧计划|
|205|边界 · 请求已变化或过期|P1|已有 question_forms question_button side_page|已有 ApprovalPanel ReadingPage SidePanel|稍后继续只查看当前待回答项，原请求已变则拒交|
|206|边界 · 草图请求已过期|P1|不适用 question_forms|待核 SketchBoard Sketch ApprovalPanel|保留 Android 普通图片查看与文字问答。鸿蒙标注原图、撤回、请求过期不误传|
|207|边界 · 队列中断|P1|已有 queue_page queue_actions queue_journal|已有 QueuePanel MessageQueue|中断后可查，不可编辑时不提供编辑。未知编辑结果不重放|
|208|边界 · 编辑待确认|P1|已有 queue_page queue_actions queue_journal|已有 QueuePanel MessageQueue|中断后可查，不可编辑时不提供编辑。未知编辑结果不重放|
|209|边界 · 待发记录异常|P1|已有 outbox_page outbox_actions|需改 QueuePanel OfflineArchive|损坏记录不能发送，禁止以新身份接管原记录|
|210|边界 · 本机草稿保存失败|P1|已有 outbox_page workbench|已有 ConversationInput NativeDraft|模拟写盘失败保留文字和选择，用户显式重试|
|211|边界 · 侧聊已失效|P1|需改 side_page side_chat side_actions|需改 SidePanel SideComposer SideTransfer|侧聊失效、只读、列表失败独立于主会话，核对来源后才可转交|
|212|边界 · 侧聊只读|P1|需改 side_page side_chat side_actions|需改 SidePanel SideComposer SideTransfer|侧聊失效、只读、列表失败独立于主会话，核对来源后才可转交|
|213|边界 · 停止结果待确认|P1|需改 workbench queue_actions conversation|需改 ReadingPage DraftPanel ConversationInput|停止待确认应核对原轮次，期间切会话不改其他任务|
|214|边界 · 后台任务未送达|P1|已有 tasks task_page|已有 ProjectTools ProjectPanel|待交付与明确失败分离|
|215|边界 · 上传中断与续传|P1|已有 project_transfer download_cache|待核 ProjectUpload AttachmentDownload ProjectPanel|安卓可重选原件续传。鸿蒙单次上传只能重新选择，不伪造继续或清暂存|
|216|边界 · 文件同名|P1|已有 project_transfer download_cache|待核 ProjectUpload AttachmentDownload ProjectPanel|同名需改名，原件变化中止，不能覆盖|
|217|边界 · 原文件已变化|P1|已有 project_transfer download_cache|待核 ProjectUpload AttachmentDownload ProjectPanel|同名需改名，原件变化中止，不能覆盖|
|218|边界 · 上传结果待核对|P1|已有 project_transfer download_cache|已有 ProjectUpload AttachmentDownload|只读核对同名目标内容，相符才能标记已核对，禁自动重传|
|219|边界 · 已核对上传内容|P1|已有 project_transfer download_cache|已有 ProjectUpload AttachmentDownload|只读核对同名目标内容，相符才能标记已核对，禁自动重传|
|220|边界 · 下载已暂停|P1|已有 project_transfer download_cache|已有 ProjectUpload AttachmentDownload|校验归属、范围与强 ETag，失效重新下载|
|221|边界 · 续传记录失效|P1|已有 project_transfer download_cache|已有 ProjectUpload AttachmentDownload|校验归属、范围与强 ETag，失效重新下载|
|222|边界 · 下载完整性失败|P1|已有 project_transfer download_cache|待核 ProjectUpload AttachmentDownload ProjectPanel|安卓有内容摘要校验。鸿蒙范围或 ETag 失败可重下，不能宣称已验完整文件摘要|
|223|边界 · 合并冲突与中止合并|P1|已有 git_action git_dialog|已有 GitReview ProjectGit|冲突须重新确认，中止合并独立授权，未知回执不重复写|
|224|边界 · Git 结果待核对|P1|已有 git_action git_dialog|已有 GitReview ProjectGit|冲突须重新确认，中止合并独立授权，未知回执不重复写|
|225|边界 · 终端输入结果待核对|P1|已有 terminal_page terminal_editor|已有 TerminalPanel TerminalLink|输入已发但无回执不重放。退出与补全断层分别提示|
|226|边界 · 受限路径或特殊文件|P1|待核 project_page document_reader reply_files|待核 ProjectPanel ReadingDocument ProjectTools|特殊文件不开放引用与读取|
|227|边界 · 原目录已变化|P1|待核 project_page document_reader reply_files|待核 ProjectPanel ReadingDocument ProjectTools|安卓核验后回上级。鸿蒙错误刷新不得跳到未授权目录|
|228|边界 · 工作区已有修改|P1|已有 git_action git_dialog|已有 GitReview ProjectGit|冲突须重新确认，中止合并独立授权，未知回执不重复写|
|229|边界 · 变更内容已更新|P1|需改 turn_page turn_review|需改 TurnShelf TurnReview|变更后须重新装载，超限只显示摘要，不能截断后当完整补丁|
|230|边界 · 补丁超过阅读上限|P1|需改 turn_page turn_review|需改 TurnShelf TurnReview|变更后须重新装载，超限只显示摘要，不能截断后当完整补丁|
|231|边界 · 终端已退出|P1|已有 terminal_page terminal_editor|已有 TerminalPanel TerminalLink|输入已发但无回执不重放。退出与补全断层分别提示|
|232|边界 · 终端无法补全|P1|已有 terminal_page terminal_editor|已有 TerminalPanel TerminalLink|输入已发但无回执不重放。退出与补全断层分别提示|
|233|边界 · 系统通知权限关闭|P2|已有 task_alerts workspace_alerts|已有 DeliveryPanel TaskNotifications NotificationRoute|拒权和过期分开，旧通知不切原账号或静默激活任务|
|234|边界 · 提醒过期|P2|已有 task_alerts workspace_alerts|已有 DeliveryPanel TaskNotifications NotificationRoute|拒权和过期分开，旧通知不切原账号或静默激活任务|
|235|边界 · 额度已用尽|P2|已有 quota_page provider_quota|已有 QuotaPanel ProviderQuota|已用尽、未配置、读不到分别展示。仅有实际管理能力时才给入口|
|236|边界 · 版本下载暂停|P2|已有 release_controller release_page|待核 ReleaseFlow ReleasePanel WorkspacePage|鸿蒙服务端下载取消或重试不能冒充暂停与断点续传|
|237|边界 · 版本下载中断|P2|已有 release_page release_controller|已有 ReleasePanel ReleaseFlow|只重试确认失败的下载，原签名结果未知需先查|
|238|边界 · 等待电脑授权|P2|已有 release_controller release_page|待核 ReleaseFlow ReleasePanel WorkspacePage|授权、签名和安装分别核对原请求。鸿蒙走电脑 HDC 并明确确认，不能照搬安卓安装器|
|239|边界 · 签名待核对|P2|已有 release_controller release_page|待核 ReleaseFlow ReleasePanel WorkspacePage|授权、签名和安装分别核对原请求。鸿蒙走电脑 HDC 并明确确认，不能照搬安卓安装器|
|240|边界 · 核对安装结果|P2|已有 release_controller release_page|待核 ReleaseFlow ReleasePanel WorkspacePage|授权、签名和安装分别核对原请求。鸿蒙走电脑 HDC 并明确确认，不能照搬安卓安装器|
|241|边界 · 网关更新暂停|P2|已有 release_controller release_page|待核 ReleaseFlow ReleasePanel WorkspacePage|鸿蒙服务端下载取消或重试不能冒充暂停与断点续传|
|242|边界 · 设备验证未完成|P2|已有 retained_page retained_records|已有 Index DeviceAuthentication|验证失败本机记录仍锁定，不能用普通恢复放行|
|243|边界 · 离线附件校验失败|P2|需改 offline_page offline_draft offline_batch_page offline_quotes|需改 WorkspacePage OfflineArchive ReadingMessage|附件损坏、正文截断、记录丢失各自反馈，离线不可发送或越权访问|
|244|边界 · 离线正文已截断|P2|需改 offline_page offline_draft offline_batch_page offline_quotes|需改 WorkspacePage OfflineArchive ReadingMessage|附件损坏、正文截断、记录丢失各自反馈，离线不可发送或越权访问|
|245|边界 · 后台同步受限|P0|已有 route_recovery launch_reading session_resume session_runtime|已有 ReadRecovery SessionRuntime ReadingPage PrivateNetwork|无资格关闭业务及代理，恢复保留原位置和草稿，重新探测及核对后才写|
|246|边界 · 后台待机|P0|已有 route_recovery launch_reading session_resume session_runtime|已有 ReadRecovery SessionRuntime ReadingPage PrivateNetwork|无资格关闭业务及代理，恢复保留原位置和草稿，重新探测及核对后才写|
|247|边界 · 通知保存待核对|P2|已有 delivery settings_page|已有 DeliveryPanel|确认通知设置原值，核对失败不提交第二次|
|248|边界 · 暂时无法读取额度|P2|已有 quota_page provider_quota|已有 QuotaPanel ProviderQuota|已用尽、未配置、读不到分别展示。仅有实际管理能力时才给入口|
|249|边界 · 更新不兼容|P2|已有 release_page release_controller|已有 ReleasePanel ReleaseFlow|不兼容时阻止安装|
|250|边界 · 等待首帧|P2|不适用|已有 WindowPanel WindowLink|首帧超时边界 7500 ms，过期响应不重开|
|251|边界 · 串流连接中断|P2|不适用|已有 WindowPanel WindowLink|串流中断释放输入，主聊天不报断线|
|252|边界 · 鼠标授权已结束|P2|不适用|已有 WindowPanel WindowLink|鼠标授权结束仍可观看|
|253|边界 · 观看授权已到期|P2|不适用|已有 WindowPanel WindowLink|观看过期后禁继续输入|
|254|边界 · 鼠标输入积压|P2|不适用|已有 WindowPanel WindowLink|积压释放鼠标，无延迟操作|
|255|边界 · 设备过热|P2|不适用|已有 WindowPanel WindowLink|过热降级不切换目标|
|256|边界 · 硬件解码器不可用|P2|不适用|已有 WindowPanel WindowLink|解码器不可用时结束失败链|
|257|边界 · 画质偏好未确认|P2|不适用|已有 WindowPanel WindowLink|偏好未确认不当作已生效|
|258|边界 · 窗口尺寸变更未确认|P2|不适用|已有 WindowPanel WindowLink|尺寸未知不重复调整|
|259|恢复 WSL 会话|P1|已有 desktop_attach conversation|不适用 OnlineReader|安卓按资格恢复 WSL，鸿蒙保留只读|
|260|原生功能故障排查|P2|已有 main recovery|需改 RecoveryPanel|原生开关恢复默认只改本机偏好，不清记录与凭据|
|261|待发与本机记录|P2|待核 retained_page retained_records|待核 WorkspacePage OfflineArchive|入口指消息管理与下一条草稿，非锁定记录页|
|262|查看计划与编辑执行|P1|已有 composer_controls question_forms|已有 ApprovalPanel NativeCommands|编辑后变更或切会话时不执行旧计划|
|263|稍后继续回答|P1|已有 question_forms question_button side_page|已有 ApprovalPanel ReadingPage SidePanel|稍后继续只查看当前待回答项，原请求已变则拒交|
|264|预览与标注|P1|不适用 question_forms|待核 SketchBoard Sketch ApprovalPanel|保留 Android 普通图片查看与文字问答。鸿蒙标注原图、撤回、请求过期不误传|
|265|答复中的链接|P0|已有 chat_links|已有 ReadingMessage|链接与相对路径分开，保留文件作用域和外跳核验|
|266|分段执行记录|P0|已有 inline_process context_compaction|已有 ReadingProcess ReadingMessage|分段详情加载前后主阅读位置不漂移|
|267|暂存内容逐页核对|P1|需改 git_action git_dialog|已有 ProjectGit GitReview|已核验的暂存内容按页核对|
|268|窗口适配与恢复|P2|不适用|已有 WindowPanel WindowLink|串流电脑窗口、控制与退出只在支持设备按资格验|
|269|边界 · 未送达后重新存入|P1|已有 outbox_page outbox_actions|已有 QueuePanel OfflineArchive|仅明确未送达后用户主动另存才建新 ID。未知结果禁另存为自动重发|
|270|边界 · 回答未提交与原图核对|P1|不适用 question_forms|待核 SketchBoard Sketch ApprovalPanel|保留 Android 普通图片查看与文字问答。鸿蒙标注原图、撤回、请求过期不误传|
|271|边界 · 跨页未找到原位置|P2|已有 message_search search_controls offline_page|需改 ReadingPage ArchiveReader|安卓已有显式十页和原书签，鸿蒙仅已载索引。用稳定键和版本核对，找不到不跳错误位置|
|272|边界 · 搜索结果已变化|P2|已有 message_search search_controls offline_page|需改 ReadingPage ArchiveReader|安卓已有显式十页和原书签，鸿蒙仅已载索引。用稳定键和版本核对，找不到不跳错误位置|
|273|边界 · 侧聊列表中断|P1|需改 side_page side_chat side_actions|需改 SidePanel SideComposer SideTransfer|侧聊失效、只读、列表失败独立于主会话，核对来源后才可转交|
|274|边界 · 排队消息不可编辑|P1|已有 queue_page queue_actions queue_journal|已有 QueuePanel MessageQueue|中断后可查，不可编辑时不提供编辑。未知编辑结果不重放|
|275|边界 · 已切换原账号|P0|已有 route_recovery launch_reading session_resume session_runtime|已有 ReadRecovery SessionRuntime ReadingPage PrivateNetwork|旧账号待核对、目标和草稿不可移交新账号|
|276|边界 · 本机记录不可用|P2|需改 offline_page offline_draft offline_batch_page offline_quotes|需改 WorkspacePage OfflineArchive ReadingMessage|附件损坏、正文截断、记录丢失各自反馈，离线不可发送或越权访问|
|277|边界 · 项目为空|P1|待核 project_page document_reader reply_files|待核 ProjectPanel ReadingDocument ProjectTools|空项目入口保留，不显示加载失败|
|278|边界 · 空任务列表|P0|需改 workbench tasks task_page|需改 ReadingPage ArchiveReader ProjectTools|新增通知入口跳转找不到任务时复用空态，禁擅自开启任务|
|279|边界 · 额度未配置|P2|已有 quota_page provider_quota|已有 QuotaPanel ProviderQuota|已用尽、未配置、读不到分别展示。仅有实际管理能力时才给入口|
|280|边界 · 提醒未确认|P2|待核 task_alerts|需改 TaskNotifications|投递未确认应可见，不能当作已送达|
|281|边界 · 更新需要安装授权|P2|已有 release_controller release_page|待核 ReleaseFlow ReleasePanel WorkspacePage|安卓安装权限返回后再确认。鸿蒙仍按 240|
|282|边界 · 不支持应用串流|P2|不适用|已有 WindowPanel WindowLink|主机不支持时明确原因，不显示可执行串流操作|
