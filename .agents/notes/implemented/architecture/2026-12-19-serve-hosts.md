# Agent Note: Windows 和 macOS 上的 Serve 对端核验

Status: implemented

## Problem

在原开发电脑运行网关才能沿用本机桌面会话、账号和项目目录。[个人私网接入](2026-12-13-private-only.md)依赖 Linux 凭据。放开启动限制后，其他本机进程也能构造转发头，必须在建立业务会话之前排除这些连接。

## Decision

启动时先确认节点在线，Windows 和 macOS 预检相应系统控制端点，便于发现不兼容的安装。预检不授予访问资格。每条业务连接在有界工作线程中先核验进程，再解析 HTTP。普通 TCP 监听仅供本机健康检查。Linux 保留原凭据和套接字接管。macOS 使用开源系统守护进程，比较业务连接和固定控制套接字的 LOCAL_PEERPID 与 getpeereid，要求同一 root 进程。

Windows 单独独占绑定 IPv4 回环端口。在受保护的 Tailscale 控制管道上以身份识别级别连接，要求服务端位于系统会话零。持有管道期间反向匹配 TCP 表的完整四元组，要求唯一已建立连接、客户端 PID 等于管道服务端 PID，结束前确认管道仍连通。权限、进程或连接状态不明时关闭连接。三端共用私网来源、Funnel、Origin、设备和 CSRF 检查。

## Alternatives considered

- 直接转发到健康端口的配置最少，但本机任意进程能伪造 HTTP 身份头。
- Windows 服务管理器能按服务名查询进程，但监督进程与实际代理工作进程不同。受保护的控制管道可定位处理请求的工作进程。
- macOS 图形版便于登录，沙盒版不支持所需的 Unix 目标。没有可核验的控制套接字时保留拒绝，避免给用户误报连接成功。

## Consequences

Windows 逐连接查询系统 TCP 表，连接密集时会增加开销。网关停机时独占绑定随之释放，因此 Windows 推荐前台 Serve，先停转发再停网关。macOS 安装方式和 Unix 路径长度受限。具体步骤见[操作说明](../../../../docs/getting-started.md)。本次仅扩展网关宿主，Linux 应用串流保持原有范围。

## Verification

三平台原生作业在临时目录运行 tests/test_gateway_platforms.py 和 tests/test_platform.py 的网关进程用例，覆盖操作系统凭据、真实本机连接、拒绝错误对端、来源和写入检查以及启停。成功代理使用合成身份，未覆盖真实账号、证书与设备连通。[个人私网接入](2026-12-13-private-only.md)的宿主选择由本文扩展，[独立源码](2026-12-18-independent-source.md)同步现行范围。Android 的 Linux 记录描述原开发环境，移动端协议不变。
