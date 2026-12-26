# Agent Note: DSH 0.4 进程识别、宿主接口收口、手动绑定身份与插件页元数据

Status: implemented

## Problem

DSH 0.4 升级后存在六类阻碍稳定接入、移动端发送与插件页展示的问题：

1. DSH 0.4 新增的本地子进程执行器 `@deepseek-ai/dsh-subprocess-local/lib/runner.js` 复用桌面程序可执行文件启动（且 CUA 等子命令带有 `--runtime-key` 参数），导致[生命周期进程分类](../../../../bridge/clients/lifecycle.py)中的 `' --run' in command` 子串匹配将其归入未知进程，同时非 `--type` 命令行使 runner 子进程落入主进程列表，触发持续 `unknown: true`，进而阻断空闲检查与受控重启。
2. [DSH 宿主适配器](../../../../bridge/clients/deepseek/host.mjs)的 `lifecycle()` 仍硬编码旧版 `bridgeRevision: 8`（`status` 已为 `11`），当自检出现偶发失败并回退读取 `lifecycle` 时会误判为旧宿主需要重启；此外 `desktop` 档案下未挂载 `pluginInventory`，`catalog()` 读取插件清单报错。
3. [通用插件入口](../../../../bridge/clients/deepseek/plugin/index.mjs)在 Windows 上未对残留 `endpoint.json` 做端口拒绝探测，热重载或 PID 复用时会被误判为重复写入。
4. [手动绑定适配器](../../../../bridge/clients/deepseek/manual.py)仅在 `web` 档案启用 `schemaOnly` 预检，在 `desktop` 档案每次请求都会触发完整的 `account()` 凭据与模型扫描。
5. 通用插件包 [package.json](../../../../bridge/clients/deepseek/plugin/package.json) 缺少 `exports`、`locale/{en,zh}.json` 与 `icon.svg`，无法在 DSH 0.4 插件管理页按标准插件卡片展示。
6. [会话管理器](../../../../bridge/clients/manager.py)的 `DesktopSessions._draft_account_identity` 仅覆盖 `dsh_web.bound(adapter)` 与托管桌面的官方/API 账号；移动端打开手动绑定的非 `web` DSH 档案（如 `desktop`，含自定义模型渠道）时该方法落空返回空字符串，导致会话缺少 `draftAccountIdentity` 而被判定为只读、阻断发送。

## Decision

- **识别 DSH 本地子进程执行器**：在 [lifecycle.py](../../../../bridge/clients/lifecycle.py) 新增 `is_dsh_subprocess_runner(command)`，仅匹配标准 `node_modules/@deepseek-ai/dsh-subprocess-local/lib/runner.js --` 调用并拒绝脚本前的 `--eval` / `--print` / `--run` / `--expose-internals` / `-e` / `-p` 参数；将 `' --run' in command` 收紧为独立词元正则 `(?:^|\s)--run(?:[=\s]|$)`。在 `_process_state`、[recovery.py](../../../../bridge/clients/deepseek/recovery.py) 与 [profile_process.py](../../../../bridge/clients/profile_process.py) 中同步将其归为宿主拥有的子进程，不改变未知脚本与多宿主拒绝边界（延续[带插件子进程的复用边界](2026-12-24-dsh-plugin-attachment.md)）。
- **对齐宿主修订与插件清单回退**：[host.mjs](../../../../bridge/clients/deepseek/host.mjs) 的 `lifecycle()` 统一返回 `bridgeRevision: 11`（与[运行中旧宿主识别](2026-12-25-dsh-running-old-host-upgrade.md)一致）；`catalog()` 在 `pluginInventory` 缺失时回退调用 `pluginManager.listPlugins()`（与[宿主接口兼容](2026-12-25-dsh-host-api.md)保持一致的能力探测策略）。
- **补齐插件页元数据与 Windows 重载恢复**：`dsh-codex-mobile-bridge` 升至 `0.2.2`，补充 `exports`（含 `./locale/*.json`、`./package.json`、`./icon`）、中英文本地化标题与描述及 `icon.svg`，并同步纳入 [manual.py](../../../../bridge/clients/deepseek/manual.py) 的 `package_files()` 与 [gateway-resources.json](../../../../scripts/gateway-resources.json)。`plugin/index.mjs` 在 Windows 上复用与 Linux 相同的无凭据回环 `ECONNREFUSED` 探测，仅在明确连接被拒时允许覆盖残留端点。`ManualDeepSeek.call()` 对所有档案的非 `status` 请求统一使用 `schemaOnly: true` 预检。
- **补齐手动绑定非 Web 档案的草稿账号身份**：在 [manager.py](../../../../bridge/clients/manager.py) 的 `DesktopSessions._draft_account_identity` 中，在 `dsh_web.bound(adapter)` 分支旁增设 `getattr(adapter, 'manual', False) is True` 分支：核验当前绑定与连接（`adapter._connection()`），结合 `profile`、`instanceId`、插件凭据指纹、模型渠道前缀以及 DSH 根目录与档案目录下的 `.credentials.yaml`、`settings.yaml`、`cordis.patch.yml` 文件哈希生成 64 位十六进制 `draftAccountIdentity`；当存在 `deepseek_restore_error`、模型缺少有效 `provider/` 前缀、或配置/凭据发生变化时 fail-closed 返回空字符串或切换身份，不访问托管账号库。

## Alternatives considered

- 直接放宽通用进程列表、忽略所有非主窗口子进程：会削弱退出、重启和切换账号时对未知外部进程或独立 `--eval` 实例的安全拦截，故仅精确匹配 `dsh-subprocess-local/lib/runner.js --` 并核验前置参数。
- 通过旧版 `cordis.patch.yml` 文件 URL 注入隐藏入口同时满足插件页展示：DSH 0.4 插件管理页（`readBundles` / `readPluginMeta`）只列出并解析 `package.json` 依赖中的具名插件包，文件 URL 注入无法进入插件页，因此保持标准 `dsh-codex-mobile-bridge` 包作为插件页入口。
- 跳过 `ManualDeepSeek` 每次请求前的状态握手：会失去热重载后即时核对运行版本与协议修订的能力，故保留握手但统一使用 `schemaOnly: true` 避免重复扫描账号。
- 手动绑定非 `web` 档案复用托管桌面账号库或仅按 `instanceId` 生成静态身份：复用托管账号库无法覆盖自定义模型渠道且会越权耦合宿主切号逻辑；仅用静态 `instanceId` 无法在凭据或渠道配置变更时使旧草稿失效，故纳入凭据指纹、模型渠道前缀与配置文件哈希，并在异常时 fail-closed。

## Consequences

- **收益**：DSH 0.4 运行 shell/CUA 等 runner 子进程时 `inspect_client` 稳定返回 `unknown: false`；`lifecycle()` 不再误报旧修订；`catalog()` 在无 `pluginInventory` 的桌面档案正常返回插件列表；`dsh-codex-mobile-bridge` v0.2.2 可在 DSH 插件页正常安装、启用、热重载并显示本地化名称、描述与图标；手动绑定非 `web` DSH 档案（含自定义模型渠道）可稳定生成 64 位 `draftAccountIdentity` 并解除移动端只读阻断。
- **代价与已知上限**：插件打包文件数由 8 个增至 11 个（含 `icon.svg`、`locale/en.json`、`locale/zh.json`）；Windows 上 `plugin/index.mjs` 的端口探测依赖本机回环及时返回 `ECONNREFUSED`，且无 Linux 抽象套接字并发锁；旧手动绑定身份计算在网关侧读取 DSH 配置文件哈希。[本机契约 v2](../architecture/2026-12-26-dsh-contract-v2.md)将此职责交给插件。旧协议下，若未来 DSH 变更凭据或配置落盘格式需要同步调整，后续长期解耦方案见[将 DSH 插件收口为独立适配层](../../proposed/architecture/2026-12-25-dsh-plugin-adapter-layer.md)。
- **验证范围**：[草稿身份测试](../../../../tests/test_draft_identity.py)、[手动绑定测试](../../../../tests/test_deepseek_manual.py)、[DSH 宿主接口测试](../../../../tests/deepseek-current-host.test.mjs)、[通用插件测试](../../../../tests/deepseek-plugin.test.mjs)与[DSH 子进程识别测试](../../../../tests/test_dsh_utility_host.py)等 Python/Node 关联回归及 Windows 原生候选包契约与隐私校验均已通过，并在真实 DSH 0.4 桌面档案与本机未提交试用网关完成只读连接与身份复核；移动端真机发送验收仍待确认，且工作区改动尚未提交。
