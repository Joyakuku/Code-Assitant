# Agent Note: 鸿蒙工作台按需接入 Tailscale 私网

Status: implemented

## Problem

手机只在打开指定电脑时需要私网通道。希望保留网关认证，不公开入口，不依赖另一款常驻 VPN。现有鸿蒙云连接使用 VNT，无法直接充当 Tailscale 节点。

## Decision

鸿蒙退后台时是否销毁 Server 的决定已由[前后台节点复用](2026-12-15-harmony-node-resume.md)更新。这里保留原有取舍与实验。

鸿蒙通过 N-API 按需加载 Go 共享库，使用 [tsnet](https://tailscale.com/docs/reference/tsnet-server-api) 私网拨号。首次加入私网需批准设备，持久节点身份加密保存，密钥留在设备。原实验在退后台时关闭整个 Server，现改为关闭业务流和回环监听，系统可保留就绪节点。浏览器授权等待最长五分钟。清除本机身份与管理端撤销节点相互独立。

沿用[鸿蒙原生云边界](https://github.com/Joyakuku/codex-mobile-bridge/blob/4419d1ad3a3d73db5b8526401a8e4d57dabb3ca6/.agents/notes/implemented/architecture/2026-12-06-harmony-cloud-native-boundary.md)的网页隔离原则，独立管理私网身份。只允许所选私网节点的 443 端口，验证目的节点和 HTTPS 证书，禁止公网回退、任意代理与跨源重定向。原生网络请求和下载都必须走该通道。打包脚本通过 prepare-harmony.py 编译 tsnet 并校验 HAP 内存在两个原生库。

## 2026-12-24 区分系统密钥与本机身份文件故障

真机在解锁后仍提示解锁。旧版将系统密钥查询失败、创建失败、目录异常和 Go 加载加密文件失败都映射成同一句话，误导用户重复解锁。现在先检查文件状态。已有加密身份却查不到密钥时停止启动，避免生成无法配对的新密钥。只有文件和密钥都不存在时才创建新密钥。系统错误只显示阶段和数字，禁止透传路径、身份内容或原生异常。

保留现有 Go 接口。诊断版真机复现 F2，说明原生层已取得符合长度的密钥，Go 在目录准备或打开身份存储时失败，尚未访问网关。F2 无法独立证明密钥发生了更换，也无法区分读取、认证或格式错误。禁止据此自动删除旧身份、授权新节点或重试业务请求。回归见 [私网状态测试](../../../../tests/harmony-private-network.test.cjs)。

### F2 恢复

仅当本机取到密钥、节点启动返回存储失败且本次连接已停止，才在错误页提供保留旧身份的选项。确认时复查窗口、前台、电脑和连接代次。原生层再次检查 Go 阶段和修订号、文件类型、设备号、文件号、大小和修改时间。备份路径由应用固定，原子改名禁止覆盖。取消、状态变化或备份失败都不能启动新授权。备份成功后仅重连原电脑，用户在浏览器完成授权，不重放业务写入。

调试工具可以核对文件元数据，但本次真机拒绝从调试环境在私有目录内改名。让应用在原沙箱处理，避免导出身份文件和清空应用数据。保留的文件仍受原密钥约束，不能承诺恢复原节点。备份不撤销私网管理端的旧节点。

## 编译实验

本机 Go 1.27.5 的目标列表没有 ohos。用 GOOS=linux、GOARCH=arm64、CGO_ENABLED=1 和鸿蒙 Native SDK 26.0.1.130 的 Clang 15，指定 --target=aarch64-linux-ohos 和 SDK sysroot。固定 tailscale.com v1.106.5，用 go build -trimpath -buildmode=c-shared -ldflags='-s -w' 编译引用 Start、Dial、Close 的导出函数。独立 C 适配层通过 -Wl,-z,defs 链接 Go 库和 libace_napi.z.so，注册时只调用离线探针。

Go 库 23,705,720 字节，57 个未定义动态符号均能在 SDK 的 libc.so 中找到同名符号。仅验证静态链接关系，未执行拨号或真机加载。临时复验入口为本机 .tmp/tsnet-ohos/check.sh，不随仓库分发。

## 真机实验（2026-12-13）

独立调试包 TS Probe 在 HarmonyOS 7.0.0.130 ARM64 真机上验证。以下调整仅用于实验，未改系统 Go、全局模块缓存或正式 Bridge。测试代码在本机 .tmp/tsnet-ohos/，签名和测试地址不得提交。

1. 初次 N-API 依赖引用了构建机绝对路径。指定 libprobe.so 的 SONAME，适配层使用 IMPORTED_NO_SONAME，检查 HAP 内依赖。
2. 动态加载器实测拒绝 initial-exec TLS。通过 Go 的 -overlay 为 ARM64 runtime/cgo 提供 TLSDESC 获取线程槽位。修正后进程仍因 SIGSEGV 退出。用带符号副本定位到 getGodebugEarly 读取无效 argv。为共享库构造函数提供独立、以空指针结尾的参数和空环境后，ArkTS 经 N-API 调用 Go 返回 offline=1。该实验依赖具体 Go 版本，正式采用前需评估信号处理、线程寄存器、并发、栈与升级兼容性。
3. tsnet.Start 在应用沙箱中枚举网卡返回 netlinkrib: permission denied。由 ArkTS 的 NetworkKit 读取当前默认网络和地址，交给 netmon.RegisterInterfaceGetter 后到达 NeedsLogin。原型只有启动时的地址快照，网卡索引和 MTU 暂用测试值。
4. Go 直接 HTTPS 获取控制端公钥返回 200，默认 tsnet 拨号却出现 IPv6 不可达。以 netcgo 构建，dnscache 使用系统默认解析器，SystemDial 使用标准 net.Dialer 后得到登录入口。两项一起改动，尚未单独归因。保留证书验证，关闭 logtail 上传，登录 URL 只在设备上交给浏览器。
5. 临时节点使用 mem.Store 和 Ephemeral，单轮上限八分钟。授权跳转期间保留节点。测试仅向当前 Linux 的 Tailscale 地址发送随机挑战，监听器只绑定该私网地址。首次授权后手机依次记录 online、PASS，Linux 同时收到预期挑战并返回应答，验证了双向 TCP。尚未强制区分直连和 DERP，也没有关闭 Wi-Fi 进行蜂窝网测试。
6. 首轮成功后非致命网络警告覆盖 PASS。测试副本移除诊断状态覆盖后重新安装，等待登录时返回系统桌面，17:56:30.782 收到后台取消，17:56:32.498 观察到 Server.Close 返回。只复测了登录前关闭，未在修改后的版本重复授权收发或验证已连接时的后台行为。关闭不等于卸载 Go 运行时。

## Alternatives considered

纯 ArkTS 可减少 Go 运行时适配，但须重新实现和维护控制协议、WireGuard、穿透与 DERP。优先让 ArkTS 处理网络信息和生命周期，继续复用 tsnet。独立 VPN 能让网页和下载共用系统路由，但需要额外应用。Funnel 无需手机端适配，但会公开网关入口。两者均不满足本次要求。

## Existing notes

[鸿蒙实验壳](https://github.com/Joyakuku/codex-mobile-bridge/blob/4419d1ad3a3d73db5b8526401a8e4d57dabb3ca6/.agents/notes/implemented/feature/2026-11-21-harmony-experimental-shell.md)与[原生云边界](https://github.com/Joyakuku/codex-mobile-bridge/blob/4419d1ad3a3d73db5b8526401a8e4d57dabb3ca6/.agents/notes/implemented/architecture/2026-12-06-harmony-cloud-native-boundary.md)部分重叠。沿用应用身份和网页隔离，私网节点不使用云账号或 VNT。桌面 Serve 与 Funnel 的配置保持独立。

## Verification

以下是 12 月 13 日早期探针和网关切换时的测试条件。正式部署与复核见[当前链路记录](../../../../docs/architecture/private-link.md)。

正式 Bridge 实验包首次授权后，Linux 显示节点在线但 TCP 超时。临时诊断确认目标匹配，出现 DERP 超时。关闭 Go 模块内的 Linux netns 套接字标记后，真机通过直连加载 Serve 合成页面，服务端收到 / 和 /api/test。未单独证明中继成功或超时根因。前台恢复后手动刷新再次收到两条请求，覆盖安装后复用授权。回列表后 Linux 观察到节点离线。Go 测试覆盖密文、节点匹配、CONNECT 限制与取消，Node 测试覆盖路由、挂起和过期回调。

随后将 Serve 切到真实回环网关，确认未登录时认证接口返回未认证。用户在真机完成登录，工作台加载，Linux 观察到直连。用户另行确认关闭 Wi-Fi 后移动数据访问正常，未确认该次路径是直连还是 DERP。

Linux 使用[用户服务与持久 Serve](../../../../docs/tailscale.md#linux-开机自启)。已核验 Linger、服务启用状态、持久化 HTTPS 目标及认证响应。原临时服务仍有 Codex 子进程，部署时保留它以免打断任务。后续已完成服务重启与 Serve 套接字核对。

## 后续验收

1. ARM64 真机冷启动加载后离线探针返回 1，反复进入、退出无异常。验证 Go 线程、信号、系统证书与 DNS。
2. 测试账号首次授权后能恢复同一节点。分别验证移动数据直连与 DERP 中继，未授权设备和错误证书均失败。
3. 验证工作台、事件流、上传下载与切网。退后台后检查业务流与回环监听停止，反复恢复无节点或线程持续增长，未知写入不重放。

## Consequences

原始产物的 R_AARCH64_TLS_TPREL64 无法动态加载，当前 overlay 绑定 Go 1.27.5。回环端口限制请求目的地，但无法鉴别本机调用应用，网关认证必须保留。NODELETE 标志意味着不能假定 Close 会卸载运行时。Linux 目标还要验证沙箱内网络接口枚举与系统调用。应用挂起可能打断清理，不能保证后台即时断开或收到实时通知。

后续接入决定见[个人私网](2026-12-13-private-only.md)。

## 三端共享拨号

恢复时通过 IPN 事件唤醒本地状态读取，每 3 秒兜底。普通恢复等待 30 秒，浏览器或管理员批准沿用 5 分钟总预算。节点刚就绪时网络映射可能还未到达，首次 TCP 预拨在 18 秒内最多尝试三次。仅在业务数据发送前重试。

丢弃成功探针会多走一次 TCP 往返。保留连接最多 3 秒，首个 CONNECT 必须再查最新节点映射，私网地址和公钥均匹配才可领取一次。仅共享重叠的状态读取，避免长时间缓存已撤销的节点。并行拨号限制为 8，取消时清理在途拨号。半关闭后最多再等 5 秒收尾。Go 竞态测试验证交接、取消和映射变化。实际直连和 DERP 下的超时预算还需分别验证。

## 2026-12-16 冷节点就绪发现

查阅[官方 tsnet 说明](https://tailscale.com/docs/reference/tsnet)、[锁定版本 Dial 和 Up](https://github.com/tailscale/tailscale/blob/v1.106.5/tsnet/tsnet.go)和[节点状态](https://github.com/tailscale/tailscale/blob/v1.106.5/ipn/ipnlocal/local.go)。本机 Go 模块源码复核，Dial 等待 Running，Starting 后有活跃对端或中继才转入 Running。不能从状态推断业务请求走中继，不能绕过网络图、节点密钥、选中电脑和 443 校验提前发送请求。

lab24 在同一台设备交错运行两组各十次。350 毫秒间隔时，代理发布到发现的中位差 262.5 毫秒，50 毫秒时 20.5 毫秒。每次本机状态查询中位从 25.5 增至 128.5 次。固定同一批 20 组 Go 时刻回放，旧策略、全程 50 毫秒、仅拨号期间 50 毫秒、启动 150 毫秒且拨号 50 毫秒的发现延迟中位分别为 191.5、19.5、19.5、19.5 毫秒，查询数中位分别为 22.5、155、46.5、72 次。选择仅拨号阶段缩短间隔，授权页和启动阶段沿用原间隔，保留节点复探维持原逻辑。状态未变化不重复提交拨号文案。原生异步回调可进一步减少查询，但需要额外维护跨运行时的取消与释放，暂未引入。

[私网回归](../../../../tests/harmony-private-network.test.cjs)发现仅可见性丢失且未同步调用 suspend 时会一直读到超时。现在在下一次读取前结束并关闭，浏览器授权仍限时保留。未改变等待提示含义、触控区域、认证与重试规则。测量方法与回退见[测试入口](../../../../scripts/perf/README.md)。较快发现不能解释或消除启动状态及首次 TCP 探测的秒级等待。

lab25 将启动阶段固定为 350 毫秒，只有首次拨号阶段交替 350 与 50 毫秒。两组各十次新建节点均成功，代理发布到首次查询发现中位 185.5 与 36 毫秒。状态查询中位 19.5 与 88.5 次。两组等 Running 分别为 4,975.5 与 5,020 毫秒，解析及首次 TCP 探测分别为 1,522.5 与 3,851 毫秒，后一组有一次额外拨号。到代理就绪分别为 6,910.5 与 9,104.5 毫秒，此批不支持整段加速的结论。用 lab24 与 lab25 共 40 条固定时间线交叉回放，发现中位 191 与 20.5 毫秒。保留针对已就绪代理的优化，不改变实际连接次数、Go 端预算和回退条件。回滚该策略可撤销 88c0ee1e，无存储迁移。
