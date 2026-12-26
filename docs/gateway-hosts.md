# 维护电脑网关

[当前正式包与校验](downloads.md) · [源码安装](getting-started.md) · [升级和回退](gateway-upgrade.md)

Linux x86_64 v0.13.1 可从解压目录运行网关，图形界面按[托盘步骤](#打开托盘)配置。Windows x64 v0.13.4 桌面版自带启动器和托盘。macOS 仅有开发分支。只升级 Android 时，无需切换本机网关或修改核心锁。

[多平台协作与新电脑初始化](architecture/coordination.md) · 本机只维护 main、当前系统网关和 mobile。

Android 和鸿蒙使用同一个私网 API。电脑运行网关和可选托盘。托盘可以查看本机状态、诊断连接、登记 Codex 的启动入口和检查可用版本。退出托盘不会停止网关。运行源码版无需图形依赖。

## Windows 自动转发便携版

双击入口和退出顺序见[便携版说明](windows-app.md)。选择“退出托盘”保留后台网关和临时 Serve，选择“停止网关并退出”会先复核任务和实例。源码版、手动启动的托盘和受管升级仍沿用各自的操作流程。

从项目根目录使用 Python 3.13 x64 构建本地开发包。下例将原生网关与 Qt 托盘分别打包，保留原生进程和启动助手的独立目录。使用空的输出路径。首次打包需要联网获取并校验依赖及 Qt 许可文本。

```powershell
py -3.13 -m venv .venv
.\.venv\Scripts\python.exe -m pip install pyinstaller==6.17.0 -r requirements-optional.txt -r requirements-test.txt
.\.venv\Scripts\python.exe -B scripts/build-native-gateway.py --output-dir .tmp/windows-native
py -3.13 -m venv .tmp/qt-env
.\.tmp\qt-env\Scripts\python.exe -m pip install pyinstaller==6.17.0 -r requirements-tray.txt
.\.tmp\qt-env\Scripts\python.exe -B scripts/build-windows-app.py .tmp/windows-native dist/Code-Assitant-Windows-x64
```

便携版输出包含应用目录、ZIP 和校验文件。Windows 首次下载使用独立的[便携正式版](https://github.com/Joyakuku/Code-Assitant/releases/tag/windows-v0.13.4)。便携更新要求主线同批提供对应包，见[更新限制](windows-app.md#更新电脑网关)和[签名说明](mobile-release.md)。正式跨平台源码包和原生候选仍沿用下文流程。

## 打开托盘

在网关源码或解压目录中，用独立虚拟环境安装 [Qt 依赖](../requirements-tray.txt)。参数指向实际使用的原配置目录，目录须事先存在。不要让图形会话以管理员或 root 身份运行。

```sh
python -m pip install -r requirements-tray.txt
python -B manage.py --config /path/to/config.json tray
```

Windows 请使用本机配置文件的完整路径。重复执行会唤起已打开的窗口。桌面环境没有托盘时改为显示普通窗口，关闭即退出。悬停版本信息可查看已启用的接入数，不能据此判断哪个会话当前可写。控制记录、健康端口、Tailscale 身份或唯一根映射无法确认时，复制地址按钮不可用。打开菜单可重新核验，托盘不读取聊天记录、活动任务正文或账号列表。

若网关仍运行旧版本，可能只能查到部分状态。现有设备先保存旧网页上的本地草稿。新网关没有网页入口，也不会把浏览器本地数据上传到电脑。

在“**Tailscale 私网**”里点“**重新核验**”，通过后点“复制地址”。窗口打开时，超过两分钟的核验结果会自动重查。过期提示只说明上一次检查的时效。若系统 Tailscale 提示需要登录，请先在系统 Tailscale 完成登录，再回到这里重新核验。核验不会切换账号或重新登记 Codex。

### Linux 查看 DSH Web

已绑定 Web 档案时，电脑网关概览会在 Codex 下方显示 **DSH Web**。其他档案显示 **DeepSeek Harness**。点该区的“检查连接”可单独刷新接入状态。打开概览后，默认每隔约 30 秒检查一次，收起窗口后暂停定时检查。“已连接”表示当前插件已接入，具体会话的写入权限仍需在操作前核对。

显示“未连接”时，先检查原来的 `dsh web` 实例和接入插件，再点“检查连接”。显示“状态未知”时，先确认本机网关就绪。检查不会安装插件、切换账号或启动 DSH。首次接入参见 [DSH Web 插件与绑定](deepseek-harness.md#鸿蒙原生工作台连接-dsh-web)。

## Codex 启动后的连接

登记需要已启用的本机 Codex 接入和可核验的安装。Windows 需要包含已编译网关和启动助手的原生包，macOS 需要对应的启动助手和用户图形会话。旧版网关或缺少组件时，保留现有启动方式。

1. 运行新版网关，在本机托盘打开“网关概览”，选择 **登记启动入口**。没有图形环境的电脑可在原配置目录执行 `python -B manage.py --config /path/to/config.json register-desktop`。两者任选其一，无需输入账号或指定程序路径。
2. 看到“已登记”后继续手头的工作。下次正常退出并从已登记的系统入口打开 Codex。Linux 使用桌面应用菜单，直接调用安装目录的可执行文件可能绕过该入口。Windows 使用当前用户的启动环境，macOS 使用当前用户的图形会话。
3. 打开概览，查看“Codex 桌面端”是否显示 **已连接**。若仍未连接，点一次“检查连接”。这个操作会在已登记的通道上尝试握手，受退避限制。没有可用的应用或入口时，先核对安装与启动方式。反复按按钮不会启动新实例。

Windows 便携包换目录且运行时内容不同，可能出现“登记已失效”。保存工作并完全退出 Codex，点“检查连接”，再点“重新登记”。旧运行时尚未退出时，托盘不会替换登记。原路径升级或完整副本一致时可继续沿用已核验的登记。

Windows 登记时请等“等待启动”倒计时出现后再打开 Codex。登记回执最多等 5 分钟。登记成功后，网关另计 5 分钟，每 3 秒查看桌面运行时是否就绪，沿用同一代连接的退避与次数限制。已登记但未连接时可点“检查连接”开始一轮检测。窗口结束后保留登记，继续常规维护检查。

网关运行、私网已核验、Codex 已连接分别回答三个问题。第一项确认本机网关正在提供服务，第二项确认当前 Serve 映射，第三项确认桌面通道。私网断开时仍能在电脑上登记入口。登记本身不证明当前桌面已经连接，连接成功也不保证每条历史会话可写。

首次接入需要电脑端明确授权。在已登记的系统入口正常启动 Codex 后，网关可以跟随已确认的原生通道。网关晚启动时也能跟随已运行的适配器。启用接入后，只要当前应用和实时端点核验通过，旧初始化回执缺失或未完成均不影响连接。检查由启动、状态刷新及原有维护周期触发，空闲维护间隔最长约 30 秒。启动不会主动逐条打开聊天或发送草稿。连接某条未加载的历史会话仍由用户点击。

若所有会话都只能读，先检查电脑端 Codex 的接入状态。仅有桌面窗口或历史目录不能证明原生通道已就绪。上次初始化中断、启动入口被替换或绕过登记时，先保存工作并等任务结束，再从电脑端核对接入记录。重启网关无法向已经直启的桌面进程补装适配器。托盘的自动检查设置只影响本次运行的状态核验，不改登录或接管配置。

## 维护与解除

以下均在电脑的交互式命令行执行。先运行 `status` 核实实例。操作时按提示输入确认值。用户单元需在操作名前提供 `--service 实际单元名.service`。不要把其他服务作为目标。

| 操作 | 适用范围 |
| --- | --- |
| `status` | 查看运行实例、当前版本及是否需要恢复。无状态变化 |
| `register-desktop` | 明确登记本机下一次 Codex 启动。不切换账号、不重启应用。已登记时只复核，不重复写入 |
| `release-desktop` | 运行中的新网关通过本机控制通道解除本机 Codex 接管。已启动的进程可能继续使用旧入口，任务结束后正常退出重开 |
| `stop` | 在影响检查、确认和再次核验后停止当前实例。按需唤醒仍有效时拒绝将其报告为完整停用 |
| `start`、`restart` | 仅使用已登记的托管配置、启动器和已核验的版本目录。源码版用原来的启动命令 |
| `check`、`download`、`install`、`rollback`、`recover` | 见[版本迁移](gateway-upgrade.md)。Windows 切换前须先暂停对应的前台 Serve，切换后检查映射 |
| `--native check`、`--native download`、`--native install` | 托管版按电脑系统和架构选择独立渠道。首次迁移仍走兼容包。尚无可信候选时保持原版本 |

Linux 的 socket 激活独立于网关进程。完整停止需由维护者先核对对应用户单元的 `TriggeredBy`、`Listen` 路径和当前实例，按原部署方式停止专用 socket，再检查实际监听及服务状态。命令不会修改开机或登录配置。任务状态不全、遗留上传、未确认写入、终端占用或实例切换时，先核对具体影响，再由用户决定是否重新发起。确认不代表允许自动重试。

## 平台分支的工作方式

每个宿主独立选择自己的版本。平台版本读取对应分支的 `gateway-version.json`，共享核心版本与提交读取 `gateway-core.lock`。例如 Windows 版本为 `windows-v0.13.2` 时，Linux 可以发布 `linux-v0.13.1`，macOS 仍保留开发分支，暂不发版。有正式平台制品时才创建对应的平台标签。一个平台发版不要求改其他两个平台的版本号。

| 宿主 | 长期分支 | 平台标签格式 |
| --- | --- | --- |
| Linux | `gateway/linux` | `linux-vX.Y.Z` |
| Windows | `gateway/windows` | `windows-vX.Y.Z` |
| macOS | `gateway/macos` | `macos-vX.Y.Z` |

`main` 上的 `vX.Y.Z` 用于签名发布批次及兼容源码包。平台原生候选按宿主和架构单独核对版本、构建号与摘要。平台分支同步或测试成功本身不会改变用户的更新渠道。

维护 `gateway/linux`、`gateway/windows`、`gateway/macos` 时使用包含完整历史的检出。每条分支保留本机实现、维护说明、构建脚本和 `gateway-core.lock`。用 [组装器](../scripts/gateway_assembly.py) 从 Git 对象读取平台提交和锁定的核心提交，避免把当前工作目录、未跟踪的助手或业务配置混入构建。平台源码改动先在本地提交再组装。切勿在真实部署目录切换分支。

在目标平台运行以下命令，将 linux 换为本平台名称。输出目录每次使用新路径。开发环境需有 Python 3.13、平台编译器和脚本列出的依赖。

```sh
python -B scripts/gateway_assembly.py linux .tmp/source --contract
python -m pip install pyinstaller==6.17.0 -r .tmp/source/requirements-optional.txt
python -B .tmp/source/scripts/build-native-gateway.py --output-dir .tmp/package
python -B scripts/test-host-package.py .tmp/package --zip .tmp/candidate.zip
```

契约测试和共享核心取自相同提交。发布前从实际归档再次检查分发入口、私网绑定、助手和授权，按[矩阵](architecture/gateway-reliability-and-branch-migration-plan.md#各平台证据矩阵)执行原生验收。更改核心时通过 `python -B scripts/gateway_assembly.py linux --lock-core <完整提交号>` 生成新锁供审查，确认版本和行为后提交。系统专属补丁可以只提高该分支的 `gateway-version.json` 版本。

## 稳定发布

[平台工作流](../.github/workflows/gateway-host.yml)只生成候选，不持有稳定签名权限。通过原生验收后，维护者将每个平台的 host、arch、source、core、version、build、size、sha256、minProtocol、maxProtocol、minInstaller、dataSchema、notes 和 channel（native）写入[审核清单](../scripts/gateway-candidates.json)。version 带 v 前缀，必须等于安装包内版本。其他系统沿用原包，随新的稳定标签重新附上原始字节。空列表表示没有已获放行的原生包。

[主分支工作流](../.github/workflows/release.yml)核对草稿附件和固定来源，分别签署四个兼容渠道的 v1 清单、引用其摘要和各独立平台包的 v2 清单。移动端继续使用原有 v1 验签和设备签名流程。电脑端检查原生渠道时先验证 v1，再从同一固定标签取 v2，并在同一事务里复核两者匹配。尚未迁移的旧版继续使用原有兼容 ZIP。未通过原生验收的候选不得用于替换既有发行物。
