# Codex、Claude Desktop 与 DeepSeek Harness 接入

本页说明各客户端的原生能力与桌面、Web 管理入口。手机通过[个人私网](tailscale.md)访问 Windows、macOS 或 Linux 上的网关。各客户端的兼容性和网关连通性分别验收。既有账号、工作目录和任务归原客户端，具体操作以当前接入提供的能力为准。

## 鸿蒙原生工作台连接 DSH Web

在电脑端确认当前运行的 `dsh web` 使用的 `DSH_HOME` 和档案名。安装时沿用原工作区和其他插件，先让正在执行的任务结束。

1. 在仓库根目录执行 `mkdir -p .tmp/dsh-plugin && python3 -B scripts/package-dsh-plugin.py --output-directory .tmp/dsh-plugin` 导出本地插件包，按[通用插件说明](../bridge/clients/deepseek/plugin/README.md)对原 `web` 档案安装。仅在电脑端重载原实例。插件版本号可能相同，更新后需要核对运行中的能力。
2. 在网关选择该数据目录内的 `profiles/web/codex-mobile-bridge/binding.json`，核对档案和实例后启用 DeepSeek。手动绑定占用现有 DeepSeek 接入，切换前确认没有需要保留的其他 DeepSeek 接入。保留 Codex 的设置。
3. 手机连接原 Serve 主机，选择 DSH Web。查看历史不会启动会话。需要写入冷会话时，先使用继续会话入口。失去连接后在电脑端检查原实例。账号、渠道凭据和插件安装均留在电脑端。

手机按可用能力显示模型、思考强度、权限、技能、目标、计划、压缩和任务。排队期间可更改纯文本消息、移除或立即发送。停止只取消本轮，待处理消息仍可能执行。回执丢失时先在原会话核对。普通消息附件使用图片，其他文件可从工作区上传。

[草图回答](../mobile/harmony/README.md#画图与回答)要求更新后的 Web 插件、当前会话可用的 `sessionController.prompt`、支持图片的模型和[结构化单题](../.agents/skills/harmony-visual-reply/SKILL.md)。桌面和移动端共用待答请求。确认发送时先争取唯一处理权，图片以原会话的排队消息提交，再结束本次字符串问答。仅凭 DeepSeek 名称不能推断具备视觉能力。已入队、模型实际读图和原任务继续需分别核实。

[平板应用登记](../.agents/skills/harmony-stream-apps/SKILL.md)和草图回答独立。本仓库作为项目根时，DSH 从 `.agents/skills` 发现项目 Skill。宿主通过 `sessionSkillCatalog.list` 读取当前会话目录，提交前重查可选名称。示例为「使用 harmony-stream-apps 核验并登记已安装的 Firefox」。登记工具只处理可信标识，启动与观看由平板用户发起。

运行 `python3 -B scripts/check-dsh-web.py` 可在临时 HOME 和独立数据目录中安装本地包、启动仅限回环的测试实例、创建空会话，检查附件和草图排队接口并验证权限回执。该检查不验证模型读图。脚本使用虚构配置，不提交提示词，退出后清理临时进程和数据。日常连接无需运行此脚本。

## 自动发现与启用

打开网关 App 后自动扫描已安装客户端。在 **客户端与接入** 查看安装、配置和连接状态；无需先启动网关即可扫描、管理账号或填写支持的 API。后续安装了新客户端，可重新扫描。

- **Codex**：识别本机桌面程序及当前账号/API，沿用本机和已配置 SSH 会话。
- **DeepSeek Harness**：复用桌面数据目录、账号、模型、项目和历史，安装并核验本地接入插件。插件需要更新且客户端仍在运行时，先结束任务，再按提示「重启并接入」。未完成登录/API 设置时，在 Harness 中完成后重新扫描。
- **Claude Desktop**：接入 Code 和 Cowork，普通 Chat 不在范围内。macOS/Windows 提供原生初始化助手；macOS 首次使用可能需要给网关连接组件辅助功能权限，Claude 的开发者模式和目录信任仍由用户确认。Linux 可以发现安装，但自动连接暂不支持。

只有配置就绪的客户端可以启用。单纯打开网关控制面板或扫描不会自动启动所有应用；启动网关后才按启用状态接入。Web、Android 和 iOS 只显示已启用的客户端，只有一个应用时隐藏底部切换栏。创建会话归属当前应用，Claude Code/Cowork 分组可以折叠。

## DSH 通用插件与自定义接入

网关列表只展示已安装、已配置或仍启用的接入。没有扫描结果时，仍可从 **添加接入 → DSH / 自定义 Harness** 安装并绑定，不要求第三方应用使用特定名称。官方 DSH Desktop 保留原有的一键安装方式。

在“第三方客户端：手动安装与绑定”导出插件 ZIP，解压后通过客户端插件管理安装完整目录并重新加载。然后选择该核心生成的 `binding.json`，或选择 **扫描 Harness 数据目录**，从该目录的 `profiles` 中选择已安装插件的档案。扫描读取插件身份文件；绑定时进行版本和回环认证握手，不枚举应用名称，不扫描任意网络端口，也不自动启动会话。安装方式、文件位置和移除说明见[插件使用说明](../bridge/clients/deepseek/plugin/README.md)。

每个网关同时绑定一个 DSH 档案。切换或解除绑定前，先仅停用 DSH 手机接入。绑定失效时不会回退到另一客户端；第三方的启动、退出、账号和 API 由原客户端管理，网关只读其账号状态与模型。插件沿用现有聊天、审批、通知与归档协议，保留原会话 ID、工作目录和权限。

历史实机验证环境为 **macOS arm64、DSH Tauri v0.25.0、Harness 核心 0.2.1-rc.2**：真实插件管理器本地安装、绑定、重启恢复、聊天、原生权限审批、手机通知收件箱和本地 Webhook、活跃会话停止归档及原 ID 恢复。模型响应来自隔离的回环测试服务，未调用付费上游；本轮没有重新验证手机操作系统通知展示。其他第三方客户端只要提供所需核心服务即可尝试该通用包，但尚未实测的版本不列为已确认兼容。Issue #59 的 DSH Desktop 0.12.1 / Windows 环境不计入本轮实机结果。

## 连接恢复与退出

Web、Android、iOS 和桌面控制器的应用管理提供状态、重新连接与启停。运行中、等待授权、排队和结果未确认的操作会限制退出/切换；操作前重新核验任务与进程，不使用展示缓存作为安全判断。

退出选择区分 **仅停用手机接入**、**正常退出 App**、**强制退出 App**。强制退出需要额外确认，可能中断客户端内的任务，不能把它当作正常退出失败后的自动回退。程序身份不明时仍会拒绝，避免结束其他程序。退出 Claude 的确认会说明重新初始化可能需要解锁电脑。

Claude 优先复用已有连接。屏保/锁屏时，已建立的本地连接可以继续通信；首次初始化或需要重新操作 Console 时，可能等待退出屏保、解锁和系统授权。没有无界面冷启动保证，不模拟解锁，不修改密码或锁屏策略。重新连接不会自动重发消息。电脑睡眠时三个客户端均不能保持远程通信。

Harness 升级保留原配置与备份，只有安装记录、插件来源、端点和数据目录互相验证后才恢复旧接入；不要求用户盲目移除另一个网关。Harness 对接入块中双引号路径的普通折行和反斜杠续行不影响识别，无需手动改成单行。残留实例会按身份与任务状态处理。无法核验的配置保留原样，提示检查而非覆盖。

同一台电脑升级时，先停止旧网关再启动新版，保留原网关数据目录。不要让两份网关并发操作同一套客户端和操作回执。

## 账号、额度与模型

在桌面 **客户端与接入 → 管理** 保存、重命名、编辑和删除各应用支持的接入；Web、Android 和 iOS 只查看与切换已保存配置。删除档案只删除网关保存的副本，不等于退出原客户端账号。

| 应用 | 可管理内容 | 边界 |
| --- | --- | --- |
| Codex | 官方登录、导入本机配置、自定义 API、上游模型、额度和重置卡 | 详见[账号与接入](account-switching.md)；切换重启原应用 |
| Claude | 保存当前登录或第三方网关配置；编辑 API 地址、Bearer/x-api-key、密钥及模型 ID | 官方登录仍在 Claude 完成；模型 ID 需上游支持；保存登录/切换可能需受保护重启 |
| DSH | 保存当前官方账号/API，新增或编辑 DeepSeek 官方 API Key，查询可用余额 | 该表单不接收任意第三方地址；其他提供商需先在 Harness 配置 |

账号面板显示当前接入和可查询额度，不把查询失败显示为零。Claude 打开、切换及定时刷新账号面板时只读取已保存的额度快照；点击“查看剩余额度”才查询，并显示上次成功查询的本地日期与时间。查询失败保留上次成功结果和原查询时间，同时显示失败提示；没有成功快照时显示尚未查询。这只减少额度查询引发的凭据读取，不承诺消除连接启动或其他来源的钥匙串授权提示。DeepSeek Harness 仍在打开时查询，并在面板可见时每五分钟更新。模型与推理能力来自对应客户端；无可用会话或上游无法返回时明确提示未知，不能据 Codex 列表推断其他客户端模型。

Claude 当前第三方 API 接入的“查看可用模型”可在 Desktop 连接断开时使用当前配置的 API 凭据查询上游；查询失败时将本机配置的模型明确标为“配置模型”。官方登录没有可离线读取的原生模型目录；此前通过已连接 Desktop 取得的模型可继续从缓存查看，否则页面会说明暂无离线目录。模型查询不会启动 Desktop 或修改接入，手动刷新会重新读取，已取得的目录按账号和配置分别缓存 12 小时。

## 会话工具与上下文

Claude/DSH 复用聊天列表、消息、复制、附件、文件/Git/终端标签、通知、下载和分屏组件；具体可用操作以各适配器的能力为准。Codex 临时侧边聊天、Goal、Fast 和 Skills 不自动等同于其他应用支持。

上下文圆环位于权限旁：Codex 使用最近请求的占用，Claude Desktop Code 使用原生当前上下文汇总，DSH 使用 context pressure 投影并标记估算含义。Claude 的最近一次模型输入单独展示，不作为当前上下文百分比；当前汇总不可用时圆环显示未知。Claude Code CLI 的最近请求计数也保留这一标注。缺少容量/用量时显示未知，不使用累计计费 Token 推算占比。Cowork 未提供相同汇总接口时不显示虚假的百分比。

Claude Desktop Code 与 DSH 在原生接口可用且回复有可核验的原生消息位置时，提供“从这里分支”。Claude 使用原始消息 UUID，DSH 使用已完成回复所在轮次的结束位置。创建后打开新聊天，原聊天草稿保留；分支操作不发送消息。Cowork、Claude CLI 和不支持该接口的旧连接不会显示此操作。结果待核对时，相同请求不会重新创建分支。

## 兼容性与验证

内部协议可能随上游版本变化。安装发现、模拟协议、源码回归、打包冒烟与真实账号/模型运行是不同验证范围；Linux 网关仍为实验性，不能将原生包成功启动理解为所有客户端都已支持。

Claude 连接器和部分 Harness 插件参考 MIT 项目 [2389859005/coding-mobile](https://github.com/2389859005/coding-mobile/tree/7a8f003dcb88bb28c6a043b7c8531e337c6b8c9b)，归属及许可保留在 `bridge/clients/LICENSE.coding-mobile`。实现位置见[架构导航](architecture/README.md)。

## 可选：Harness 官方 Web 转发

网关可以启动本机 DeepSeek Harness，并通过同一个登录入口转发它的官方 Web 界面。Codex 聊天入口继续保留；Harness 使用自己的工作区、模型设置、会话记录和权限确认界面。

### 使用

1. 按 [Harness 官方说明](https://github.com/deepseek-ai/deepseek-harness)单独安装 Harness。网关不自动安装，也不随安装包捆绑 Harness。
2. 在桌面网关 App 的 **Harness 官方 Web** 页点击 **扫描本机 Harness**，或选择程序。支持独立可执行程序和 npm 包中的 `@deepseek-ai/dsh/lib/bin.js`。JavaScript 入口需要 Node.js；Windows 的 `.cmd` / `.bat` 不直接执行。
3. 选择工作目录和 Harness 数据目录并保存。默认数据目录是网关数据目录下的 `harness-home`，与既有 Harness 配置分开。请勿让两个运行中的 Harness 共用这个目录。
4. 启动网关，再点击 **启动 Harness**。首次启动可能需要更长时间。模型提供商及凭据在官方 Web 界面中设置。
5. 在获准的私网设备上用浏览器访问原网关的 `/harness/`。仅当控制器、网关和 Harness 均提供对应能力时使用。
6. 返回 Codex 网关可使用浏览器返回，或重新打开网关首页。停止 Harness 不停止 Codex 网关；停止网关会一并停止它启动的 Harness，运行中的 Harness 任务会中断。重新启动网关后需手动启动 Harness。

Harness 程序、目录配置和进程启停只在桌面控制器中提供。Web 入口不提供网关层的安装、配置或启动接口；官方 Harness 界面自身的设置功能仍然保留。

### 网络和访问

- 只通过原网关的 Serve HTTPS 入口访问，不公开 Harness 端口。
- 另行核对 `/harness/` 下的 WebSocket 实时连接、上传限额和超时。
- 所有 Harness 页面、资源、HTTP API 和 WebSocket 都要求有效的网关登录。写请求和 WebSocket 必须来自当前入口的精确同源地址。
- Harness 的启动令牌和登录 Cookie 只保存在网关进程内。浏览器不接收它们，网关 Cookie 也不会转发给 Harness。
- 注销、撤销登录、封禁设备 IP 或停止 Harness 后，已有 WebSocket 会断开。
- 启动状态日志不记录 Harness 的原始输出，避免令牌、模型凭据和文件内容进入网关日志。
- 支持有 Content-Length 的流式上传，单次上限 300 MiB；文件下载按流转发。不接受分块编码的请求体。

所有登录网关的设备使用同一个 Harness 实例和数据目录，与官方单用户 Web 模式一致；此功能不提供不同用户之间的工作区隔离。

### 兼容性与范围

已在 macOS 上验证官方 npm 版本 **`@deepseek-ai/dsh@0.2.0-rc.2`**：启动、认证、官方页面及资源、模型目录和工作区接口、WebSocket 连接，以及真实 Electron 控制面板的保存和启停。测试未提交模型推理请求，未验证付费模型执行和实际工具批准流程。

Windows / Linux 采用相同转发协议和各平台子进程启动方式，尚待对应系统实测。移动浏览器已检查 390 × 844 视口，布局由官方 Harness 控制。本轮未在 Android / iOS 真机验证；原生手机 App 的附件下载适配尚未覆盖 Harness，请优先使用手机浏览器。

此独立 Web 入口不合并 Codex 与 Harness 的聊天列表、账号、模型列表或通知；不提供 Harness 的 SSH 运行管理。Harness 自身显示的内部服务地址仍为回环地址，手机应使用网关 `/harness/` 入口。

### 开发验证

```sh
python3 -B -m unittest discover -s tests -p test_harness.py -v
npm run test:desktop
```

协议测试使用本地模拟运行时，不调用模型，覆盖认证隔离、二进制上传下载、实时连接和进程关闭。真实桌面冒烟脚本为 `scripts/smoke-harness.cjs`，需用 Electron 运行，并设置全新的隔离 `CMB_DATA_DIR` 与已安装程序的 `CMB_HARNESS_EXECUTABLE`；禁止指向正在使用的数据目录。

上游协议参考：[Web 包](https://github.com/deepseek-ai/deepseek-harness/tree/5badb15009ae1756c3afe0ae0cef1faafc290ccc/packages/bundle/web-app)、[公开部署说明](https://github.com/deepseek-ai/deepseek-harness/blob/5badb15009ae1756c3afe0ae0cef1faafc290ccc/docs/user/guide/public-deployments.md)。仓库版本的 `--public-url` 尚未出现在上述 npm 版本中，因此本实现使用共同支持的 `--profile web --no-open --port` 与官方前端的相对路径。


通用插件安装、配对、核心范围与更新规则参见 [插件说明](../bridge/clients/deepseek/plugin/README.md)。官方一键接入入口保留；导出的 ZIP 和 npm 格式 `.tgz` 均可用于本地安装，不代表已发布插件市场。
