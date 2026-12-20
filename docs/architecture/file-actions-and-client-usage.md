# 文件操作与客户端上下文用量

本文记录共享网关的文件边界、Web 的下载流程与 Android / iOS 原生下载器。鸿蒙使用[原生工作区与阅读器](harmony-arkts-visual-handoff.md)。

## 使用方式

- 聊天文件链接、文件预览中的下载入口：先选择“定位并打开所在文件夹”或“下载到本地”。定位使用原会话的文件标签页，选中目标文件，保留草稿、标签和分屏。
- 默认点击下载阈值为 **20 MiB**，统一原先工作区 20 MiB 和聊天文件 50 MiB 两种规则。网关“应用与维护”、Web/手机设置中的“文件传输”均可保存新阈值，无需重启网关。范围为 1–1048576 MiB。
- 超阈值普通点击只提供定位。文件列表长按、鼠标右键或 Shift+F10 可明确下载文件/文件夹，不受该阈值限制。文件夹生成 ZIP64，准备完成后显示总字节数；沿用下载浮窗的进度、速度、暂停和继续。
- Android 和鸿蒙在聊天正文中自动加载不超过 **5 MiB** 的缩略图。更大的图片保留点按入口。在正文点图、在项目文件栏点选图片或从项目 Markdown 打开图片，单张上限为 **20 MiB**，含边界值。项目文件还受电脑端一键下载限额约束。支持 PNG、JPEG 和 WebP，仍检查格式和像素尺寸。
- 聊天有新进度时，仍可打开原消息里未变化的图片。如果原消息已被编辑、图片引用被替换或文件权限失效，需要回到当前消息核对。
- 目录下载拒绝链接、Windows reparse point 和特殊文件，避免夹带工作区外内容。空间不足仍会失败；“不限此阈值”不表示设备存储无限。
- 超出项目根目录的已授权 Codex 产物仍可按阈值下载，但不会扩展工作区文件浏览范围。

## 修改导航

| 功能 | 位置 |
| --- | --- |
| 实时阈值与保存 | `bridge/features/workspace/preferences.py`；数据文件 `file-transfer.json` |
| HTTP/本机 IPC | `bridge/api/httpd.py` 的 `/api/file-transfer`；`bridge/app/desktop.py` 的 `transfer_settings` |
| 下载、ZIP、受控路径及快照 | `bridge/features/workspace/workspace.py` |
| 受控聊天文件链接 | `bridge/features/workspace/files.py`；`bridge/clients/manager.py` |
| 选择弹窗、长按、设置表单 | `web/features/workspace/file-actions.js` |
| 目录定位、文件标签 | `web/features/workspace/workbench.js` |
| 浏览器下载暂存 | `web/features/workspace/downloads.js` |
| 原生磁盘下载 | Android `ArtifactDownload.java`；iOS `DownloadManager.swift` |
| 权限按钮、上下文圆环 | `web/features/clients/desktop-sessions.js`、`desktop-session-controls.css` |
| Claude 用量接口 | `bridge/clients/claude/connector.js`、`adapter.py` |
| DSH 权限及用量 | `bridge/clients/deepseek/host.mjs` |

文件相关 API 仍验证登录、Origin/CSRF（修改设置）、会话归属和工作区路径。`explicit=1` 是用户界面的下载方式选择，并非新增身份权限；它只跳过普通点击的大小阈值。

浏览器通过 IndexedDB 保存分块，避免把整个大文件保留为 JS 字节数组；浏览器存储不可用时，原 50 MiB 内存兜底仍在，并提示改用原生 App。取消和正常离开页面清理暂存；浏览器进程崩溃仍可能留下 IndexedDB 数据，受浏览器站点存储清理约束。

本机大文件和目录最多保留两个私有磁盘快照，空闲 30 分钟后释放，进程正常退出也释放。大文件每次请求重新验证路径、类型和源文件版本；文件夹快照表示下载开始时的内容，后续源文件变化不会拼入下载。快照过期/被替换后，原校验值不一致会要求重新下载。SSH 源码以独立进程运行，不能复用本机的进程内快照缓存；大目录打包仍可能较慢，仍受现有 SSH 子进程 60 秒超时约束。

## 上下文用量

不同客户端只展示原运行时能确认的数值。Claude 的 `getContextUsageSummary` 返回当前用量与容量，缺少活跃进程或查询失败时保留未知。上下文占用、累计计费与[账号额度](../quota-display.md)分别表示不同指标。客户端只暴露明确允许的查询，保留原会话与账号范围。

## 验证要点

在临时工作区检查小文件、大文件、目录下载、版本变化、阈值变更、续传、越界路径和重定向。分别验证 Android、iOS 的磁盘保存和浏览器暂存，按[测试说明](../../tests/README.md)记录实际平台与未覆盖情况。
