# Agent Note: 将 DSH 插件收口为独立适配层（防腐层）

Status: proposed

## Problem

DeepSeek Harness（DSH）目前仍处于实验阶段，宿主服务、事件结构、进程形态与配置文件变动频繁（近期[宿主接口兼容](../../implemented/bug-fix/2026-12-25-dsh-host-api.md)、[运行中旧宿主识别](../../implemented/bug-fix/2026-12-25-dsh-running-old-host-upgrade.md)与[DSH 0.4 接入与插件包补齐](../../implemented/bug-fix/2026-12-25-dsh-04-connection-and-plugin-bundle.md)均由 DSH 变动触发）。现行实现中，由于各层职责边界未及时冻结，DSH 内部细节沿“插件 → 网关 → 移动端”层层穿透，集中暴露在六个位置，导致 DSH 每次变动都会连带要求修改网关、重打安装包甚至引发双端行为分叉：

1. **硬编码版本/修订号白名单与源码字节绑定**：[manual.py](../../../../bridge/clients/deepseek/manual.py) 写死 `SUPPORTED_REVISIONS = (9, 11)`，[adapter.py](../../../../bridge/clients/deepseek/adapter.py) 写死 `BRIDGE_REVISION = 11`，[provenance.py](../../../../bridge/clients/deepseek/provenance.py) 写死 `(9, 10, 11)` 并对托管模式的 `mobile-host.mjs` 做 SHA-256 绑定。插件适配新版 DSH 后无法独立升级。
2. **原始 DSH 事件流泄漏进网关**：[host.mjs](../../../../bridge/clients/deepseek/host.mjs) 的 `detail` 返回 DSH 原生事件 `records`（`turn/start`、`turn/end`、`user/message`、`tool/call`、`todo/write` 等），由网关 [adapter.py](../../../../bridge/clients/deepseek/adapter.py) 中的 `turns()` / `messages()` 解析。DSH 事件格式一变，网关必须同步发版。
3. **网关越过插件直接读取 DSH 私有文件与进程特征**：[manager.py](../../../../bridge/clients/manager.py) 与 [web.py](../../../../bridge/clients/deepseek/web.py) 直接读取 `.credentials.yaml`、`settings.yaml`、`cordis.patch.yml` 计算草稿账号身份；[accounts.py](../../../../bridge/clients/deepseek/accounts.py) 直接解析与改写 `.credentials.yaml`；[setup.py](../../../../bridge/clients/deepseek/setup.py) 与 [profile.py](../../../../bridge/clients/deepseek/profile.py) 直接操作 `cordis.patch.yml` 与 DSH 内部 `./profile` 导出；[lifecycle.py](../../../../bridge/clients/lifecycle.py)、[recovery.py](../../../../bridge/clients/deepseek/recovery.py) 与 [profile_process.py](../../../../bridge/clients/profile_process.py) 硬编码 `@deepseek-ai/dsh-subprocess-local`、`@deepseek-ai/dsh-desktop-host` 等内部包路径。
4. **按 `profile` 名称写死的多套分叉路径**：[manager.py](../../../../bridge/clients/manager.py) 与 [httpd.py](../../../../bridge/api/httpd.py) 到处判断 `dsh_web.bound(adapter)`（`profile == "web"`），拆分出 `webVersion`、`webAccount`、`web-watch`、`web-models`、`web-skills` 等专属逻辑（见[鸿蒙复用 DSH Web 档案](../../implemented/architecture/2026-12-16-harmony-dsh-web.md)），导致 `desktop` 手动绑定档案等新形态反复漏分支。
5. **插件与网关仓库发布周期绑定**：运行逻辑 `host.mjs` 位于主仓库并与网关一起打包，无法随 DSH 版本独立快速迭代。
6. **各层职责边界不清导致协议细节穿透至移动端、双端行为分叉**：由于早期没有冻结“插件 → 网关 → 移动端”的职责边界，为 DSH Web 档案临时引入的 `webVersion` / `webReady` 一路穿透到了客户端门禁层。实机复现表明：当网关为手动绑定的非 `web` DSH 桌面档案补齐 64 位 `draftAccountIdentity` 后，安卓端（Flutter `Snapshot.writable` 仅按 `draftAccountIdentity`、`!readOnly`、`capabilities.send` 与连接状态判断）立即恢复可写；而鸿蒙端（`mobile` 分支 `OnlineReader.ets` 的 `bindWeb` 以及 `DraftTransfer.ets`、`NativeCommands.ets`、`NativeDraft.ets`）仍将 DeepSeek 可写与命令门禁强绑定在 `meta['web']['version']` 上，导致同一网关下安卓已正常、鸿蒙仍被锁在只读。

不做架构收口的结果是：实验期 DSH 的每次内部调整都会穿透插件层与网关层，持续触发网关代码改动、多平台安装包重建，以及 Android / 鸿蒙双端各自解释协议带来的隐性分叉与联调成本。

## Proposal

独立安装路径的实现、双端接入和验收边界见[本机契约 v2](../../implemented/architecture/2026-12-26-dsh-contract-v2.md)。下文保留初始设计，实施范围以两轮评审定稿为准。独立仓库发版与旧托管路径迁移仍待后续决定。

将 DSH 侧插件（`dsh-codex-mobile-bridge`）升级为完整的**防腐层（Anti-Corruption Layer, ACL）**，在网关与插件之间冻结一份与 DSH 内部实现解耦的**稳定本机回环契约（Contract v2）**。未来 DSH 协议、内部服务、事件流或配置格式变化时，只需更新插件本身，网关核心与 Android/鸿蒙客户端保持不变。

### 1. 架构拓扑与职责边界

```text
[Android / 鸿蒙客户端]
  └─ 消费网关统一会话/消息/能力模型，零 DSH 内部语义
          │ (稳定私网 HTTP/SSE API)
          ▼
[Code-Assitant 网关 — 薄适配客户端]
  └─ 负责：Tailscale Serve 鉴权、设备配对、requests.sqlite 回执账本、
     附件上传校验、通知推送、对插件响应做 fail-closed 契约校验
          │ (冻结契约：Bridge Adapter Contract v2 over 127.0.0.1)
          ▼
[dsh-codex-mobile-bridge — 独立插件适配层]
  ├─ contract/  实现 Contract v2 路由、Bearer 鉴权、统一错误码、规范化 DTO 自检
  └─ drivers/   唯一感知 DSH 内部 API/事件/配置/版本差异的目录（特性探测）
          │ (易变的实验性 DSH 内部接口)
          ▼
[DeepSeek Harness (Desktop / Web / Tauri / CLI / 未来版本)]
```

- **归属插件（高频变动区）**：DSH 服务调用与版本特性探测；事件流向规范化 `messages[]` / `turns[]` / `steps[]` / `requests[]` 的投影；基于当前凭据与渠道状态生成不透明摘要 `ownerRevision`；将 DSH 内部异常映射为标准错误码（`not_found`、`conflict`、`busy`、`unsupported`、`internal`）。
- **归属网关（稳定核心区）**：私网边界与逐连接核验；幂等写入回执与防重放；附件上传托管；对插件输入输出执行 fail-closed Schema 与大小上限校验；将插件 `ownerRevision` 与网关本地绑定凭据组合生成 `draftAccountIdentity = SHA256("bridge-v2", bindingInstanceId, tokenFingerprint, ownerRevision)`，网关不再直接读取任何 DSH 私有配置文件。
- **归属下游客户端（Android / 鸿蒙统一消费区）**：仅消费网关冻结的统一会话状态、能力表（`capabilities.*`）、身份摘要（`draftAccountIdentity`）与可选乐观锁版本（`stateVersion`），**零感知 DSH 内部语义与 `profile` 形态**（不再按 `web` / `desktop` 或 `webVersion` / `webReady` 决定可写性）；双端对“是否可写、可执行哪些操作”的门禁规则保持完全一致，确保同一网关下不再出现“一端可用、另一端只读”的分叉。

### 2. 契约版本与能力协商

- **分离契约主版本与插件发布版本**：`contractVersion`（整数，起始为 `2`）仅在网关↔插件线协议发生破坏性变更时递增；`pluginVersion`（SemVer）供插件随 DSH 更新自由递增，网关仅作诊断展示，不作为放行白名单。
- **声明式能力表（Capabilities）**：`status` / 握手响应返回标准能力开关（如 `send`、`queue`、`steer`、`models`、`effort`、`permissions`、`attachments`、`skills`、`fork`、`rename`、`archive`、`organization`、`plan`、`goal`、`compact`、`tasks`、`watch`、`optimisticLock`、`sketch`、`nativeQuit`）。当某版实验性 DSH 移除或变更某项内部能力时，插件将其降级为 `false`，网关与移动端自动隐藏对应操作而无需发版。

### 3. 消除 `profile == "web"` 特判，统一所有 DSH 形态与双端门禁

- 将当前 [web.py](../../../../bridge/clients/deepseek/web.py) 独占的机制提升为 Contract v2 标准可选能力，网关与移动端均不再按 `profile` 名称分叉：
  - `webVersion` → `stateVersion`（若插件声明 `capabilities.optimisticLock` 并提供该字段，网关与移动端才在写入前做版本冲突校验，而非将其作为所有 DeepSeek 会话可写的硬前提）
  - `webAccount` → `ownerRevision`（所有档案统一走同一 `draftAccountIdentity` 机制）
  - `web-watch` → `watch`（受 `capabilities.watch` 控制）
  - `web-models` / `web-skills` → 合并进标准 `catalog`
  - `web.py:project()` 中的表单与预览投影 → 下沉到插件规范化输出
- 同步收口鸿蒙端（`mobile` 分支 `OnlineReader.ets`、`DraftTransfer.ets`、`NativeCommands.ets`、`NativeDraft.ets`）对 `webVersion` / `webReady` 的强绑定，使鸿蒙与安卓统一以 `draftAccountIdentity` + `capabilities.*` + `connectionState` 作为可写与命令门禁。

### 4. 插件独立升级的信任模型

- 运行期信任锚定在本地绑定实例与私密凭据（`127.0.0.1`、`connection.json` 64 位随机 token 与 `instanceId`、私有权限校验、拒绝符号链接），不再把运行期校验绑定到网关内置 `host.mjs` 的字节哈希。
- 用户在 DSH 插件管理器独立升级插件后，只要 `instanceId` 与 `token` 不变且插件声明受支持的 `contractVersion`，网关无需发版或重新绑定即可继续连接；一旦 `instanceId` 或 `token` 变化仍立即 fail-closed 阻断写入。

### 5. 插件内部分层与契约测试

- `index.mjs`：Cordis 入口、`profileContext` 发现、单实例锁、`connection.json` / `binding.json` 维护。
- `contract/server.mjs` 与 `contract/schema.mjs`：环回 HTTP、恒定时间鉴权、超时/体积限制、规范化 DTO 构造与自检。
- `drivers/detect.mjs` 与 `drivers/*.mjs`：运行时特性探测（如 `events` vs `page`、`modelController` vs `sessionController.modelCatalog`）与 DSH 服务封装。
- 建立 Contract v2 Golden Fixtures：插件 CI 针对不同模拟 DSH 版本验证输出符合契约；网关 CI 仅针对 Contract v2 假桩跑回归，不再依赖 DSH 内部事件格式。

### 6. 分阶段演进路径

1. **阶段一（解除版本锁与文件直读）**：插件在 `status` / `detail` 输出 `ownerRevision` 与声明式能力表；网关 [manual.py](../../../../bridge/clients/deepseek/manual.py) 支持按 `contractVersion: 2` 放行（同时兼容 `protocol: 1`），移除网关直接读取 `.credentials.yaml`、`settings.yaml`、`cordis.patch.yml` 的路径。
2. **阶段二（事件投影下沉、路径统一与双端门禁对齐）**：将 [adapter.py](../../../../bridge/clients/deepseek/adapter.py) 的 `messages()` / `turns()` 与 [web.py](../../../../bridge/clients/deepseek/web.py) 的 `project()` 下沉至插件，网关支持直接消费规范化响应并收敛 `dsh_web` 特判；同步在 `mobile` 分支解除鸿蒙端对 `webVersion` 的硬门禁，使安卓与鸿蒙统一只认能力表与 `draftAccountIdentity`。
3. **阶段三（插件独立发版与网关瘦身）**：在独立插件仓库完成 `contract/` 与 `drivers/` 拆分及契约测试，将网关侧 `bridge/clients/deepseek/` 收缩为薄客户端。

### 本次实现边界与迁移决定

本次契约只服务 DSH。独立安装的插件接管宿主事件变化、通道识别、私有配置摘要与功能探测。托管注入仍以单文件、来源凭证及已审核修订号运行，保留原有用户的切号与恢复路径。手动绑定的进程和账号由 DSH 管理。保留旧接入，待已有绑定都能迁移、回滚演练通过后再评估移除。

1. 本地绑定文件格式仍为 1。独立包 0.3.0 的 dshBridge 显式声明 contractVersion=2，绑定记录声明是否需要 optimisticLock。网关核对安装清单、binding.plugin 和运行中 status.plugin 三者一致，版本合法，忽略旧修订号白名单。仅在缺少新声明时接受已审核的旧协议。按原凭据、instanceId 和目录识别热升级，替换令牌或实例要求重新绑定。保持旧无元数据包的受信来源核验。
2. POST /mobile 限本机回环、Bearer、禁代理与重定向。status 返回 generation、能力上限与契约号。每次请求固定凭据和端点快照，命令带握手的 generation。服务端在分派前检查版本和代次。响应上限 32 MiB。拒绝版本、sid、结构、关键类型或能力冲突。能力只允许握手上限与该会话可用项的交集，未知项默认关闭。错误区分未分派与结果未知，后者走原回执账本。
3. 插件的 drivers 负责上游事件、模型服务差异和配置摘要。contract 产生规范化的 detail，包含 session、capabilities、messages、turns、steps、history 和 ownerRevision。消息保留分段时间、推理、最后回答、分支点、原生图片定位、活动输入输出偏移。Web 流预览、提问及审批投影由插件生成，网关保留授权、草图许可、共享文件引用、回执与私网入口。v2 禁止返回 records 或回落旧解析器。
4. ownerRevision 由插件按配置文件内容、模型提供方和可用渠道标记计算，无法确定时只读。网关将其与绑定实例及凭据指纹合成 draftAccountIdentity，插件发版或进程重启本身不改变身份。网关在写锁内对比原账号和会话，插件分派前复核 ownerRevision。需要乐观锁的会话还须校验版本、cwd、模型和会话状态。新建按项目和目标校验。插件内部摘要只在本机传递。
5. v2 通过协商选择带锁操作，旧档案名只参与 v1 兼容。现有移动 API 的 web、webAccount、webVersion 作为带锁会话的兼容外形。普通手动档案在双端依靠已核验网关、账号摘要、目录、授权、连接和能力开启普通文字发送。带锁状态缺失或损坏必须关闭相关写入。队列、审批、草图、模型与技能按已有语义和独立资格启用。
6. 用同一规范化样本从插件和网关两侧验证。覆盖热升级、版本漂移、凭据/代次变化、配置变化、只读、缺能力、畸形响应、旧绑定、跨端门禁与未知写入。独立离线包与网关导出共享同一白名单，验证包内容、来源与安装后读取。运行实例升级须在安全空闲时经原客户端插件管理器完成。

### 第一轮评审修订

- 手动绑定在网关侧持久化凭据指纹与已握手的最大契约主版本。旧记录首次完整握手后补齐，热更新仅接受相同实例、令牌与兼容声明。降回 v1 需明确重新绑定。旧无声明来源用升级前已知包摘要校验。v1 到 v2 的账号公式变化保留旧草稿隔离，用户确认后再转移内容。
- 标准包的 dshBridge 为 {contractVersion: 2}。profile 不属于网关的能力选择条件。插件按宿主情况将 optimisticLock 布尔值写入 binding 根字段，status.capabilities 复核，同一代内固定。握手返回平铺的 contractVersion、plugin、instanceId、generation、capabilities、connected。非 status 请求在 action、sid、body 之外传 contractVersion、instanceId、generation，写入另附预检取得的 ownerRevision、expectedCwd、expectedModel。成功响应在旧操作结果顶层附上 contractVersion、instanceId、generation、sid（无会话时 null）。detail.ownerRevision 是 64 位小写十六进制或空串，插件对配置和渠道采样，网关消费后只暴露 draftAccountIdentity。
- 版本与代次错误在分派前拒绝，结果无法核验维持 unknown。握手能力给静态上限，detail 与 session 使用同一组显式布尔能力，逐项取交集。attachments 不能暗示 send。普通发送沿用带账号的 delivery，复核后锁定账号至分派。绑定声明决定是否需要版本，带锁操作与上传缺字段即拒绝。切换工作模式再发送须复核同账号、目录与模型。
- v2 以 session.web 保留带锁状态、预览投影及 forms、versions 兼容形状，草图授权由网关核对原请求后签发。跨端按能力与原会话身份启用文字发送，完整保留旧 Web 锁和撤权边界。对照样本增加非 BMP 字符、图片序号、版本缺失和伪造能力。离线包验证两种压缩格式，独立发布以导出快照为准，旧 Git 来源另存追溯。

### 第二轮评审定稿

- status 和 detail 同时提供 catalogRevision（64 位小写十六进制，无法确认时为空串）。网关用其构建独立于会话的模型目录标识。所有写入传 expectedCatalogRevision，已有会话写入还传 ownerRevision、expectedCwd、expectedModel。新建仅对照目录摘要和原生项目身份。插件拒绝缺失的身份和越权能力。
- 稳定绑定字段为目录、home、profile、profileDirectory、packageDirectory、instanceId 和绑定文件格式。代际信息和插件声明单独核验。旧绑定升级在握手后核对当前快照并写入本机私有固定记录；控制台输出仅含路径和实例。能力 optimisticLock 是不可静默降级的请求条件，缺少宿主状态服务时保留只读。watch 单独检测。
- 顶层信封在适配器出口移除，web-watch 保留业务 generation。每种写入验证结果，创建必须返回会话标识。投影生成的 forms 和 versions 逐项绑定原请求，草图授权在网关生成。所有已分派的异常或无效结果维持未知，后续只核对原请求回执。
- 交付以本地独立插件包及经校验的网关内置导出为准。远程仓库同步和公开发布按另外授权执行。

## Alternatives considered

- **继续沿用现状（在网关内持续追加 DSH 兼容分支与修订号）** — 最强论据是短期单次改动最快、无需设计新契约且能继续在网关内直接控制托管注入、进程恢复与切号。但实测表明 DSH 0.4 迭代期间几乎每次上游改动都要同时改 `host.mjs`、`manual.py`、`adapter.py`、`manager.py` 与进程分类逻辑并重打全平台网关包，维护成本随上游实验频率线性放大，且手动/Web/托管三套路径持续产生遗漏缺陷，因此否决。
- **由网关按需从远端拉取并热加载 JS 适配脚本** — 最强论据是理论上可以不升级网关就更新适配逻辑，连托管模式也能自动获得新适配。但远端代码拉取与执行会破坏本项目的私网零云依赖边界及现有安装来源安全模型，且在签名与权限审计上引入过高攻击面，因此否决。
- **仅把 `host.mjs` 拆出独立仓库、保持现有 `protocol: 1` 线协议不变** — 最强论据是改动面最小、不涉及消息投影迁移。但只要 `detail` 仍返回原始 DSH `records`、草稿身份仍由网关直读 DSH 配置文件、且 `manual.py` 仍锁死 `SUPPORTED_REVISIONS` 与 `profile == "web"` 特判，DSH 事件或配置一变仍会击穿网关，无法达成“网关一概不动”的目标，因此仅作为阶段性过渡不足以成为终态。

## Acceptance criteria

- 冻结并文档化 Contract v2 请求/响应 Schema、标准错误码与能力表，并配齐不依赖 DSH 内部对象的 Golden Fixture 契约测试。
- 插件升级版本号（`pluginVersion` 变更且 `contractVersion` 保持为 `2`）后，现有已绑定网关无需升级代码、无需重新绑定即可通过全部读写与草稿身份校验。
- 网关在 Contract v2 路径下零直接读取 DSH 私有配置文件（`.credentials.yaml`、`settings.yaml`、`cordis.patch.yml`），且不再调用 Python 侧 DSH 原始事件解析器（`turns()` / `messages()`）与 `profile == "web"` 硬编码特判。
- 模拟 DSH 变更内部事件字段、更改模型目录服务名或移除某项可选服务时，仅修改插件驱动层并重新运行插件与网关回归测试即可全部通过，网关与移动端代码零改动。
- Android 与鸿蒙客户端对 DSH 会话的可写与操作门禁统一基于 `draftAccountIdentity`、`capabilities.*` 与 `connectionState`（可选 `stateVersion` 仅在启用乐观锁时生效），同一网关下手动绑定桌面档案与 Web 档案在双端行为一致，不再出现单端只读。
- 保留所有既有安全与一致性不变量：环回仅限 `127.0.0.1`、恒定时间 Bearer 鉴权、`instanceId`/`token` 变化 fail-closed、被动读取不激活冷会话、未知写入不自动重放。

## Risks

- **无法完全由插件吸收的物理边界**：当 DSH 尚未启动或已卡死时，插件不在运行，冷启动与进程强杀仍需由用户或宿主侧负责；同样，若未来 DSH 推出无法映射到现有规范化原语（消息、活动卡、审批、提问表单、能力开关）的全新交互控件，下游移动端 UI 仍需扩展展示组件。
- **安全边界转移风险**：将 `ownerRevision` 计算与事件投影下沉到插件后，若网关放松响应校验，存在损坏或异常插件输出绕过前端保护的风险；必须通过网关侧严格的 Contract v2 Schema 校验、体积上限和二次凭据哈希绑定来兜底。
- **过渡期双协议维护成本**：在阶段一/二同时兼容 `protocol: 1` 与 `contractVersion: 2` 期间，网关需短期维持两套解析分支；需在提案落地评审时明确 v1 退场条件，避免过渡分支永久滞留。
- **回滚条件**：阶段一与阶段二均通过协议版本协商增量接入，若 Contract v2 在真实环境出现兼容回归，同主版本可回退到兼容版本。降回 v1 必须明确解除后重新绑定。
