# Code Assitant 运行架构

[仓库导航](docs/architecture/README.md) · [部署](docs/tailscale.md) · [测试](tests/README.md)

## 从设备到电脑网关

Android 使用 Flutter、Kotlin 和 JNI，HarmonyOS 使用 ArkUI、N-API 和 C++。两端从同一份 [Go 模块](mobile/harmony/tsnet/)构建独立的 tsnet 库。每台设备自行授权和保存私网身份。浏览器通过所在设备的私网连接访问网关。

[run.py](run.py) 根据本机 Tailscale 的 MagicDNS 名称确定唯一 HTTPS 来源。默认端口 8787 只提供本机健康检查。Linux 和 [macOS](bridge/platforms/macos/serve.py) 通过 Unix 套接字接收 Serve 转发，与系统控制套接字核对进程和 root 身份。[Windows](bridge/platforms/windows/serve.py) 独占绑定 IPv4 回环端口，按客户端方向的 TCP 四元组与系统控制管道核对进程。详见[跨平台 Serve 核验](.agents/notes/implemented/architecture/2026-12-19-serve-hosts.md)。

[来源核验](bridge/api/tailnet.py)在解析 HTTP 前逐连接核验代理，再逐请求检查 HTTPS、主机、Funnel 和私网地址。HTTP 层验证私网会话、Origin 和写请求的 CSRF。详见[私网接入决定](.agents/notes/implemented/architecture/2026-12-13-private-only.md)。

## 会话、数据与执行

1. 网关按接入实例发现会话，目录、历史和通知仅读取状态。历史来源和当前可执行的连接分别判定。
2. 发送、审批和停止绑定原始主机、会话和执行者。CLI 会话沿用选中的主机、账号与工作目录，显式接续时才允许恢复执行器。业务 SSH 只用于所选开发主机。
3. 只读请求可合并。写操作有各自的回执，网络中断后先查询原结果。身份、能力或归属变化时撤销旧视图的写权限。
4. 移动端在设备上维护自己的归档。断线时可显示已有内容，回到前台后重新核验连接与会话。具体行为见[历史与实时控制](docs/architecture/history-control-separation.md)。

## 工作台与资源

浏览器由固定资源白名单和有序资源清单提供页面。Flutter 与 ArkUI 直接实现聊天与导航，只在本地预览等场景复用渲染资源。鸿蒙串流还需应用清单、平板验证、窗口和操作级授权，详见[串流设计](docs/architecture/harmony-sketch-stream.md)。

旧安装包更新路径已停用。原客户端自身的更新能力与消息订阅机制分别维护。独立仓库的迁移取舍见[迁移记录](.agents/notes/implemented/architecture/2026-12-18-independent-source.md)。
