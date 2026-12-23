# Code Assitant 运行架构

[正式版本和下载渠道](docs/downloads.md) · [发布与验签](docs/mobile-release.md) · [分支协作](docs/architecture/coordination.md)

主线批次汇总签名清单，原生网关各自锁定共享核心。Android 和鸿蒙在 mobile 共同开发，联合提供安装文件，版本与构建号独立。私网 API v2、移动更新清单 v1 和原生网关清单 v2 分别演进。

[仓库导航](docs/architecture/README.md) · [部署](docs/tailscale.md) · [测试](tests/README.md)

## 从设备到电脑网关

Android 使用 Flutter、Kotlin 和 JNI，HarmonyOS 使用 ArkUI、N-API 和 C++。两端从同一份 [Go 模块](mobile/harmony/tsnet/)构建独立的 tsnet 库。每台设备自行授权和保存私网身份。网关根路径和旧站点均返回 404。

[run.py](run.py) 根据本机 Tailscale 的 MagicDNS 名称确定唯一 HTTPS 来源。默认端口 8787 只提供本机健康检查。Linux 和 [macOS](bridge/platforms/macos/serve.py) 通过 Unix 套接字接收 Serve 转发，与系统控制套接字核对进程和 root 身份。[Windows](bridge/platforms/windows/serve.py) 独占绑定 IPv4 回环端口，按客户端方向的 TCP 四元组与系统控制管道核对进程。详见[跨平台 Serve 核验](.agents/notes/implemented/architecture/2026-12-19-serve-hosts.md)。

[来源核验](bridge/api/tailnet.py)在解析 HTTP 前逐连接核验代理，再逐请求检查 HTTPS、主机、Funnel 和私网地址。HTTP 层验证私网会话、Origin 和写请求的 CSRF。详见[私网接入决定](.agents/notes/implemented/architecture/2026-12-13-private-only.md)。

三个系统的网关和两个移动端只在私网传输层使用 `/api/v2/`。移动端在发请求时编码一次，[网关](bridge/api/httpd.py)在转入业务分发前解析一次。下文、资源引用与权限规则中的 `/api/…` 是内部资源名。旧请求包括旧更新入口一律拒绝。本机独立监听的 `/api/health`、桌面客户端上游协议、会话缓存和签名清单各有自己的边界，版本独立。详见[链路与恢复](docs/architecture/private-link.md#私网协议-v2)及[首次切换](docs/private-releases.md#首次切换到私网协议-v2)。

## 会话、数据与执行

[版本更新](docs/private-releases.md)由电脑读取 GitHub 签名清单，移动端使用既有私网连接。独立的 `/api/releases/` 提供版本查询、可信包下载和本机签名请求。会话变化仍走 `/api/updates`。网关迁移、重启与设备授权只从[本机管理入口](manage.py)执行。

1. 网关按接入实例发现会话，目录、历史和通知仅读取状态。历史来源和当前可执行的连接分别判定。
2. 发送、审批和停止绑定原始主机、会话和执行者。CLI 会话沿用选中的主机、账号与工作目录，显式接续时才允许恢复执行器。业务 SSH 只用于所选开发主机。
3. 只读请求可合并。写操作有各自的回执，网络中断后先查询原结果。身份、能力或归属变化时撤销旧视图的写权限。
4. 移动端在设备上维护自己的归档。查看历史、恢复本机编辑和操作在线任务分别核验。详见[历史与实时控制](docs/architecture/history-control-separation.md)。

## 移动端会话如何恢复

| 生命周期 | 保留什么 | 何时失效 |
| --- | --- | --- |
| 会话 | 按账号、主机和目标区分主聊及侧聊，保存允许展示的行、阅读位置、展开选择、输入和选区 | 失去访问权就撤下对应内容。进程回收后只按启动偏好和通过核验的本机记录恢复 |
| 窗口 | 当前编辑器、焦点、手势和原生句柄 | 窗口解绑时释放。旧窗口的回调不能改写后来打开的会话 |
| 连接 | 共享 Go 节点、当前代理与订阅 | 隐藏时撤销在线操作能力。仅系统授予执行时间且用户模式允许时保留只读通道。当前鸿蒙签名隐藏时关闭代理与业务连接。同主机同路由的节点须重新探测后才能复用 |
| 在线操作 | 当前身份、成员资格、原执行者与操作权限 | 重连后逐项复核。网关拒绝当前身份时撤下主侧聊，单个侧聊的成员拒绝只影响该目标 |

例如，用户发送一句话后又输入了下一句。即使上一句的成功回执晚于重连到达，也只能清理对应版本的原稿。结果不明时先查回执，禁止自动重放。两端的实现入口见[架构导航](docs/architecture/README.md)，行为与回退条件见[会话接续计划](docs/architecture/mobile-session-continuity-plan.md)。

### Android 主聊恢复副本

[Flutter 阅读日志](mobile/flutter/lib/reading_journal.dart)整理最近正文与阅读锚点，[原生存储](mobile/flutter/android/app/src/main/java/io/github/try2love/code_assistant/ReadingJournal.java)在设备端保护加密文件。打开预览后，每台电脑保留一个符合条件的主聊。热恢复优先内存，进程回收后恢复已提交内容。保留缺口，联网核对后补齐。副本不能代替草稿、发送回执或在线授权。[格式与回退](docs/architecture/mobile-session-continuity-plan.md#android-052-正式构建)列出容量与兼容规则。

### 后台只读范围

[后台保持](docs/architecture/mobile-background-plan.md)在可见时协商能力。任务观察范围是所选电脑的已授权接入，正文只取主聊和已打开的一个侧聊。任务状态与提醒游标、已读位置、发送回执彼此独立。用户划掉应用结束本轮接管，系统服务不能创建第二个节点、重新登录或自动恢复写入。

### 从读取到订阅

客户端和网关都支持 `sessionContinuity` 时，仅本机默认 Codex 主聊可以省去重复的首次变化通知。[恢复读取](bridge/api/session_resume.py)在读取前后核对同一来源的版本。确认稳定才返回一次性凭据。[订阅端](bridge/api/updates.py)先注册监听，再核对登录、目标及当前版本。这样，读取结束到监听生效之间的变化也能被发现。

[网关进程](bridge/features/network/updates.py)最多保留 256 条接续记录，每条有效 30 秒。凭据不授予读写权限。记录过期、来源变化、进程重启或双方能力不匹配时，按原协议复核并同步。身份或权限被拒绝时终止对应访问。正文接续、目录变化、提醒游标和写入回执各自处理。

## 工作台与资源

[移动端共享资源](mobile/shared/README.md)只随应用打包，在本机渲染。Flutter 与 ArkUI 直接实现聊天与导航，只在本地预览等场景复用渲染资源。鸿蒙串流还需应用清单、平板验证、窗口和操作级授权，详见[串流设计](docs/architecture/harmony-sketch-stream.md)。

旧安装包更新路径已停用。原客户端自身的更新能力与消息订阅机制分别维护。独立仓库的迁移取舍见[迁移记录](.agents/notes/implemented/architecture/2026-12-18-independent-source.md)。
