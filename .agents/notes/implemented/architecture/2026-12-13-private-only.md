# Agent Note: 个人私网只接受 Tailscale Serve

Status: implemented

## Problem

个人设备入网后重复配对增加操作。已有 Linux 节点和后台网关，无需桌面应用或另一个电脑节点。

## Decision

手机复用同一份 tsnet。Linux 由系统 Serve 代理到私有 Unix 套接字。每条连接比较 SO_PEERCRED 与本机 tailscaled 控制套接字，逐请求检查 HTTPS、主机、Funnel 和私网地址。通过后自动建立绑定来源的业务会话。保留 CSRF、Origin、文件与业务授权边界。

## Alternatives considered

回环 TCP 上的身份头可以由本机程序填写。另起电脑 tsnet 节点需要独立授权和新域名。两者均已放弃。当时缺少等价核验，启动范围限于 Linux。现由[跨平台 Serve 核验](2026-12-19-serve-hosts.md)扩展到 Windows 和 macOS。

## Existing notes

更新[鸿蒙 tsnet](2026-12-13-harmony-tsnet.md)中的接入决定，沿用其设备密钥，鸿蒙生命周期见[前后台节点复用](2026-12-15-harmony-node-resume.md)。取代[多入口维护范围](https://github.com/Joyakuku/codex-mobile-bridge/blob/4419d1ad3a3d73db5b8526401a8e4d57dabb3ca6/.agents/notes/implemented/process/2026-11-30-unified-maintenance-scope.md)中的网络接入要求。开发会话的 SSH 与手机入口独立。

## Verification

运行 tests/test_private_gateway.py 和 tests/harmony-private-network.test.cjs。Linux 实测无 Cookie 时通过 Serve 自动认证，受保护设置和首页正常，本机 TCP 拒绝业务请求。MatePad 同签名覆盖与恢复见[本轮验收](../../../../docs/architecture/harmony-native-coverage.md)。Android 与 iOS 尚需各自真机验证。

## 影响

能访问 Serve 的私网成员拥有工作台控制权限。共享网络必须在 Tailscale 中限制访问。手机节点首次授权保留，网关不再要求第二次登录。Android 需支持代理覆盖的 WebView，iOS 需 17 或更高版本。

## 重启与并发

逐连接核验 tailscaled 时，单次慢响应会堵住后续接入。将核验放到受 48 个普通请求名额限制的工作线程，在解析 HTTP 前完成。拒绝缓存上次的进程身份。终端通过授权、取得独立名额并成功升级后释放普通请求名额，断开和初始化失败都归还终端名额。保留 8 条终端上限。

可选用[用户级 socket 单元](../../../../docs/tailscale.md#可选的重启排队)跨进程持有监听。仅接收本进程的单个、同路径、正在监听的 Unix 流套接字。网关不删除 systemd 的文件。重启期间新请求可排队，长连接仍会中断，队列满或等待过久也会失败。单停服务可能被访问重新拉起。隔离测试覆盖描述符传递、重启间排队、拒绝错误监听、慢核验并发和终端名额转移。没有迁移运行中的服务。

## 入口收敛

桌面网络页只读取已确认的 Serve 地址。删除局域网选择、独立云服务、VNT、外网隧道及对应启动脚本、资源和构建任务。Android 和 iOS 构建复用 Go tsnet。Android 的独立 APK 通过 Gradle 解析与推送应用相同的 WebKit 运行库。保留业务 SSH、离线记录归属、旧协议校验及历史发行包的来源核验。旧配置文件保留在用户设备上，不能开启监听。跨端测试分别校验设置迁移、回环只提供健康检查、Serve 身份与业务授权。

## 跨端回归

Windows 夹具在内存中核对中文输出，避免依赖终端代码页。JVM 下载夹具在隔离进程内使用回环服务器，校验私网地址、撤权与续传，旧授权不能启动下载。iOS 事件夹具只允许测试进程创建的两个回环地址，真实订阅逻辑按当前选中的节点切换。生产代理和接入校验保持原样。

GitHub 托管的 Intel 队列多次未分配到运行器，作业在开始前取消。常规 macOS 测试和 iOS 无签名编译改用同版本的 ARM 运行器。保留 Intel 手动补验、原有作业名和所有检查步骤。自动重复触发相同的 Intel 队列无法解决容量问题。桌面分架构发布任务不变。

浏览器的四种引擎和宽度组合原本共享一个进程，托管环境中首轮运行持续超过半小时。按现有 Playwright 项目拆成四个独立作业，各自运行单工作线程和隔离服务，单个失败不取消其他组合。保留最终汇总对整组作业的成功要求。Android 的地址、续期及下载回归在 Linux 编译前执行，避免 Mac 队列阻塞这些结果。
