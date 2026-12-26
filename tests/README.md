# Code Assitant 验证入口

## Windows 网关与桌面接入

在 Windows 用本机 Python 3.13 和隔离目录执行。前四组使用自建进程和合成登记，不连接已安装的 Codex 或 DSH。Qt 用例需要已安装 PySide6 的测试环境，在离屏窗口运行。每次核对跳过原因，不能把跳过当通过。

```powershell
python -B -m unittest discover -s tests -p test_windows_desktop_recovery.py
python -B -m unittest discover -s tests -p test_windows_startup_commit.py
python -B -m unittest discover -s tests -p test_windows_runtime_drain.py
python -B -m unittest discover -s tests -p test_codex_adapter_refresh.py
python -B -m unittest discover -s tests -p test_codex_store_rebind.py
python -B -m unittest discover -s tests -p test_codex_pending_relocation.py
python -B -m unittest discover -s tests -p test_desktop_health.py
python -B -m unittest discover -s tests -p test_desktop_inventory.py
python -B -m unittest discover -s tests -p test_desktop_actions.py
python -B -m unittest discover -s tests -p test_windows_gateway_panel.py
```

- 运行时需要覆盖发布前后强退、握手时撤销、宿主消失且未关输入、管道写满、旧代单独存活和下一次握手。进程不可核验、仍有工作子进程或回执未知时，检查是否保留记录且无重复信号。
- Windows 宿主树先运行 `python -B scripts/repo.py prepare`。把宿主树的 tests 目录作为 unittest 的发现路径，在生成的组合目录执行 `test_runtime_child.py`、`test_terminal_bootstrap.py`。终端还须用源码和通过 `CMB_TEST_RUNTIME` 指定本次打包的原生程序分别运行 `test_windows_terminal.py`。
- 界面核对浅色、深色、窄窗、长地址和应用切换。主动检查进行时、不同实例返回旧结果、取消操作和未确认回执均不能多发命令。诊断摘要排除地址、用户、路径和正文。
- 独立目录迁移在隔离环境核对源目录已删除、旧代次活动、登记文件被替换、目标摘要变化、撤销、过期及回滚不重放。
- 实际换装另行取得授权。切换前再次检查原安装、实例、任务、桌面登记与备份。切换后核对系统私网、原活动代次及独立副本状态。原桌面仍在运行时只记为等待切换。真实退出重开和恢复后的首次握手须另行记录。

## 双端界面验收

从 main 工作树使用项目技能「mobile-ui-review」。在 main 执行以下命令会自动定位登记的 mobile 工作树，批次存放于这里的 `.tmp/mobile-ui-review/`。按需选择 smoke、recovery 或 full。自动化默认不访问设备。采样、模拟器和安装需单独按当次授权执行。

    python -B .agents/skills/mobile-ui-review/scripts/review.py plan
    python -B .agents/skills/mobile-ui-review/scripts/review.py run --suite smoke
    python -B .agents/skills/mobile-ui-review/scripts/review.py run --suite recovery --only android --only harmony

- Android 在 mobile/flutter 下使用[无网工程](../mobile/flutter/tool/ui_review/stage.py)、[交互数据](../mobile/flutter/tool/ui_review/review.dart)和[专用 AVD 集成测试](../mobile/flutter/tool/ui_review/emulator.py)。按空闲、单任务、并发、生命周期和长文选择已有样例。
- 鸿蒙使用[独立工程操作说明](../mobile/harmony/tool/ui_review/README.md)，空闲和动态都要比对输入与包内容。缺少独立签名时仅验未签名包。
- 真实连接和隔离样例分开记录。回看时至少核对刚滑离底部和已停稳的旧段，记录中间帧与稳定帧。采样中没有同一正文时应换位置复验。参考[场景基线](../docs/architecture/mobile-ui-scenarios.md)和[验收记录](../VERIFICATION.md)。

## 单端发行后的更新检查

1. 对照[主线和移动端版本](../docs/downloads.md)，在两个标签上比较 `mobile/` 文件树。使用发布提交的脚本，在只含完整主线附件的独立目录分别运行[两份清单核验](../docs/mobile-release.md#发布与复核)。检查 APK 证书、包名、构建号和 ABI。
2. 从上批标签取更新器，用临时目录载入上批已验签的 v1、v2 清单。先隔离回放，再从公开 Latest 触发非手动检查，核对按同一主线标签获取签名和 v2 的行为。避免使用生产缓存或安装设备。
3. 对 v0.13.2 → v0.13.3，预期序号 13002 → 13003，Android 的 public 与 local 均从 8 到 9。鸿蒙和两个原生网关的版本、大小与摘要保持不变，macOS 无可选原生包。另测旧 Windows 便携更新器在缺少同批摘要时停止，禁止从新版说明套用旧摘要。
4. 对 v0.13.3 → v0.13.4，序号 13003 → 13004。Android 两渠道 9 → 10，鸿蒙 150 → 151，Windows 原生 13002 → 13004，Linux 原件不变。核对 Android 跨包名拦截。新旧便携更新器应能对同批公开包完成暂存和验签。
5. 分别记录远端摘要比较、实际下载验签、设备安装和真实业务回归。前两项不能代替后两项。见[本批结果](../VERIFICATION.md#v0134-发行核验)。

## 移动端能力与阅读诊断

遇到新的正文跳变，按[项目技能](../.agents/skills/harmony-reading-diagnosis/SKILL.md)取证并补充应对方法。`test_reading_probe` 验证 `--diagnose` 分组、整页与增量区分、行高往返、手动开合、首行位置、报告权限和默认输出兼容。

执行中的阅读回放要覆盖中途回答、操作组换键、首条公开说明被连续命令挤出窗口、运行状态暂缺和真正撤权。逐次检查通知时可见的行数与首行位置，不能只比较最终数组。诊断 28 只标记主动开合，30 记录阅读核验。真机采样中的挂卸载、帧归属和整页重载分开统计。

诊断事件 19 需要区分索引变化、同槽换行和实际屏幕位移。用 `test_pair_visible_geometry_across_index_shifts_without_mistaking_a_new_slot_for_the_old_cell` 复核同一行上移一个索引、零高测量后的替换、缺失帧归属和手势等打断条件。报告时间间隔，不把采样点当连续视频。

运行 `node --test --test-name-pattern="partial active turn cannot" tests/harmony-offline-archive.test.cjs`，用实际 Python 投影依次送入 40 行活动轮、两次带旧轮填充的短页、追加一段后的完整页。确认 40 个显示序号不变、前两次无列表通知，最后只变更末尾操作组并增加两行。按真实请求中的已知索引回填正文，三次增量分别复用 10、40、10 行，阅读器多保留的前文不能冒充上一份响应。版本变化、换会话、错轮、重排、重复键、已有缺页、正文编辑和缺少协商标志不能触发该接续。用事件 31 区分页面行数、本轮行数和跳过的填充行，配对 18、19 查看原首行是否仍在。

[额度页](../docs/quota-display.md)分别检查侧栏直达与设置分类、离开时的迟到结果、不同单位、深浅色和到期撤下。设置首页、挂起与恢复不应触发额度读取。

从仓库根执行下列隔离用例，覆盖公共问答、活动轮次滑窗、计划版本、诊断隐私、钱包和窗口宿主。真实钱包、桌面窗口和移动业务操作不属于这些夹具。

```sh
PYTHONPATH=tests python3 -B -m unittest test_plan_questions test_session_sync test_reading_probe test_wegoo_wallet test_gateway_contract test_account test_session_resume test_window_hosts test_sketch_stream
node --test tests/harmony-reading-probe.test.cjs tests/harmony-turn-review.test.cjs tests/harmony-live-reading.test.cjs tests/harmony-native-turn-disclosure.test.cjs tests/harmony-offline-archive.test.cjs
(cd mobile/flutter && flutter test --no-pub test/plan_question_test.dart test/paragraph_playback_test.dart test/provider_quota_test.dart)
```

隔离串流用测试密钥、临时监听和合成媒体管道。分别检查静止、连续帧以及客户端停读填满发送缓冲时的会话读取和停止。首帧前注销和关闭服务时故意保持写端打开，验证接收器释放、旧票据不能续租、工作进程只终止一次。结果不代表真实网络、硬解或系统合成帧率。

另按[阅读诊断](../scripts/perf/README.md#鸿蒙阅读诊断)采样同一调试进程。观察长轮运行跨过 100 项时，稳定正文的键、行高、首行与滚动量是否连续。纯命令不应让任务清单读取工具，手动展开仍应读取详情。比较开页、执行、回看、核验和撤权，区分正常追加、历史补齐和无关替换。日志缓冲不是屏幕录像。首次打开没有计时起点时不报点击耗时。

## 三平台网关与移动端回归

本机自动接入使用 `python3 -B scripts/test-backend.py --source-only -p test_codex_runtime_observation.py` 和 `python3 -B scripts/test-backend.py --source-only -p test_gateway_console.py`。控制通道、临时实例和替身套接字均隔离。覆盖两种启动顺序、登记与连接分离、同一入口重复点击、网关切换、手动检查和零业务激活。另用 `test_codex_linux_desktop.py` 检查旧入口修复、外改保留与登记失败撤回。不要在个人环境调用登记命令代替测试。

使用 [平台构建流程](../docs/gateway-hosts.md)测试锁定组合。Linux 上运行 `python3 -B scripts/test-gateway-restarts.py --count 100` 启动独立的临时目录和测试监听。安装可选 Qt 依赖后运行 `python3 -B scripts/test-tray.py --seconds 90` 测离屏窗口。禁止把离屏和模拟链路的数据记作真实面板或功耗验收。

`node --test tests/harmony-native-turn-disclosure.test.cjs tests/harmony-offline-archive.test.cjs` 覆盖摘要首帧、连续追加、详情返回、同一授权刷新和原生通道失效。用 `python3 -B scripts/test-backend.py --source-only` 复验服务端。真机不得用真实发送试探连接。具体结果见[验证记录](../VERIFICATION.md)。


### 12 月 21 日八条 Issue 复查

从仓库根运行 `PYTHONPATH=tests python3 -B -m unittest test_gateway_console test_codex_runtime_observation test_gateway_contract test_client_lifecycle test_desktop_runtime_accounts test_tool_images test_uploads_activity`。在 `mobile/flutter` 运行 `flutter test --no-pub test/application_status_test.dart test/desktop_attach_test.dart test/reading_continuity_test.dart test/resume_evidence_test.dart test/network_transport_test.dart test/files_test.dart`。

Linux 本机通道对照使用独立临时目录，启动仅提供合成实例号的 GatewayControl。初始扫描后静置 250 ms，随后三秒计数对 gateway.stop 的读取，再顺序调用 30 次 status 记录往返耗时。并发查询、错误停止记录、监听创建失败、目录移动与关闭唤醒由 test_gateway_console 分别验证。禁止用用户网关做启停压测。

## 正文窗口与段落滚动

从仓库根目录运行以下隔离检查。共享输入见[窗口事件表](fixtures/mobile-timeline.json)，完整行为和负例见[验收矩阵](../docs/architecture/mobile-timeline-plan.md#9-怎样证明改造有效)。

```sh
.venv/bin/python -B scripts/test-backend.py --source-only -p test_mobile_timeline.py
.venv/bin/python -B scripts/test-backend.py --source-only -p test_session_sync.py
node --test tests/harmony-live-reading.test.cjs tests/harmony-offline-archive.test.cjs
(cd mobile/flutter && flutter test --no-pub test/timeline_window_test.dart \
  test/reading_continuity_test.dart test/background_sync_test.dart test/comfort_test.dart \
  test/body_reader_test.dart test/live_text_test.dart test/side_reply_test.dart)
```

专用 Android 模拟器获准后，在 `mobile/flutter` 分别执行 `flutter test --no-pub -d "$CODE_ASSISTANT_EMULATOR" integration_test/timeline_test.dart` 和 `integration_test/chat_test.dart`。首项以合成数据在真实 Flutter 视口逐帧记录旧文字和输入框的位置。正常追底至少有两个中间位置，方向不反转。回看时位置不动。旧网关大单页、命令百次变更、末块丢失、确认删除、保留选区和写入零重放分别核对。

鸿蒙 Node 用例只执行阅读逻辑与虚拟帧。真机只覆盖已核验的正常入口包，安装前确认空闲，保留原应用身份和数据。将设备帧、能耗、网络与[隔离回放](../VERIFICATION.md#移动端正文连续性)分列。

## 私网版本更新验收

在安装了 requirements-test.txt 的隔离环境运行下列命令。用测试公钥和模拟 GitHub 响应核对签名、序号、续传、设备撤权和持久回执。真实签名材料不进入测试夹具。

```sh
python3 -B scripts/test-backend.py -p 'test_release*.py'
python3 -B scripts/test-backend.py -p test_managed_gateway.py
node --test tests/harmony-release*.test.cjs
(cd mobile/flutter && flutter test --no-pub test/release_test.dart)
```

分别验收首次安装和后续升级。用同签名的两个递增构建号验证系统安装取消、继续和覆盖，记录身份、初装时间、版本与合成数据。先断开 HDC，再连接错误目标，确认不向其他设备安装。网关试运行故障后恢复上一版并核对私网来源。回到前台执行无感恢复验收。真机、隔离服务和公开附件复下载分别记录，见[验证记录](../VERIFICATION.md)。

使用 Linux、发行版 Python（本次为 3.14）、OpenSSL、Node.js 24、npm 和 Go 1.27.5。Python 需支持 `os.posix_spawn(..., setsid=True)` 才能执行 Linux ZCode 进程隔离夹具。所有业务测试使用临时数据，请勿连接个人聊天或已部署网关。

## 后台保持验收

先读[模式、能力与回退](../docs/architecture/mobile-background-plan.md)。双端共用[决策表](fixtures/background-session.json)，运行时测试另验目标、版本、交接和取回前台后的归属。

```sh
.venv/bin/python -B scripts/test-backend.py --source-only -p test_background_tasks.py
node --test tests/harmony-background.test.cjs tests/harmony-session-runtime.test.cjs tests/harmony-notifications.test.cjs
(cd mobile/flutter && flutter test --no-pub test/background_test.dart test/background_sync_test.dart test/task_alerts_test.dart test/preferences_test.dart)
(cd mobile/flutter && tool/check_node.sh && tool/check_sync_service.sh --build-only)
```

已授权的专用 API 30 模拟器可设置 `CODE_ASSISTANT_EMULATOR` 后执行 `mobile/flutter/tool/check_sync_service.sh`。探针无网络权限，使用独立包名，退出时只移除自己的包。另跑 `check_resume.sh`、`check_alert_launch.sh` 和 `integration_test/chat_test.dart`。真机只可安装重新从正常入口构建并核对签名的包。

必须分别检查系统授予执行时间、私网可收发、隐藏后产生的事件在返回前已合并，以及待机后停止请求。用不含正文的版本和计数核对。测未获授权、只剩等待、自然结束晚到、突然撤权、划掉、断线和旧网关。按[原位置与输入验收](#后台恢复无感验收)检查中间帧。真实能量、唤醒、流量及长时冻结需单列，不能由进程或服务状态推断。

## Android 冻结与私网恢复独立包

在 mobile 检出的 `mobile/flutter/tool/recovery_lab` 执行 `python3 test_run.py` 和 `bash build.sh`。需已准备 Flutter、Gradle、Android SDK、两种 ABI 的私网库及离线依赖。构建在仓库忽略的临时副本内进行，应用 ID 后缀为 `.recoverylab`，使用本机调试证书，入口限定系统调试权限。包和脱敏结果留在仓库根的 `.tmp/recovery-lab`。不要分发或用来覆盖正式应用。

在本地环境用 `ANDROID_SERIAL` 选择设备。取得设备操作授权后先选专用模拟器，依次运行 `python3 run.py install`、`python3 run.py check`、`python3 run.py run 5`。再用同摘要包在真机重复前三步，运行 `python3 run.py run 30 180 600`。测试会把独立包送回桌面，期间不要切换应用。电脑侧仅查询进程、前台归属和系统冻结状态，返回后再读取应用内存中的枚举和耗时。每轮要求进程未变、只有一次停止与恢复、首帧时 100 条合成记录的最后一条和草稿可用、模拟接续后核对加密副本和草稿。系统不支持查询、抽样未冻结、进程被回收和窗口被打断须分别记录。单次抽样不能证明全程连续冻结。

私网测试单独运行。用本地环境变量 `RECOVERY_HOST` 指定已选电脑的 Serve 域名，执行 `python3 run.py private`，按系统浏览器提示完成新节点授权并返回测试包。使用 `python3 run.py inspect` 核对前台身份阶段，出现 identity 才能执行 `python3 run.py resume 5 30 180 600`。测试使用正式私网传输和网关身份核验，分别报告暂停、唤醒、探测、复用或重建、首次 HTTPS 发起和身份核验完成。首次登录和退后台后的恢复分开计时。只请求身份，不打开真实对话、不操作任务，不能据此推断原会话恢复或可发送耗时。结束后对各设备执行 `python3 run.py remove`，只清理摘要匹配的实验包。私网控制台中测试节点的管理独立于卸载。

### 持久在线交接对照

在同一独立包上执行 `python3 run.py arm`，使用上述授权流程，返回后用 `python3 run.py inspect` 确认 identity 和 armed。执行 `python3 run.py compare 5 5 30 30 180 180`。每档先测现有的回前台暂停再唤醒，再测保留节点。期间不要手动切换测试包。两组都通过正式 Android 前台服务获取执行资格，在只读通道核验身份、读取任务状态、订阅任务事件。电脑对每档抽查三次服务及进程冻结状态。回前台时核对该代服务授权、路由、订阅帧数和末帧时间，重新核验身份。没有任务变更时心跳也计入帧数。授权失效、订阅不新鲜和多次进出后台的样本不能用于比较。

实验组保留 tsnet 节点与本地代理，销毁后台 HTTP 客户端，前台重新探测并核验身份。记录中 probe 到 retained 包含 HTTPS 路由探测，https 到 identity 为身份核验。出现 fallback 单列。该测试仅在临时构建副本加入交接接口，不授予业务写入能力，不保证复用同一 TCP 连接，也不验证真实对话的接续。

## 后台恢复无感验收

把同一进程回前台和冷启动分开。鸿蒙在已核验的主会话分别保留普通回答、只有过程的窗口和失效记录。用 `node --test tests/harmony-offline-archive.test.cjs tests/harmony-session-runtime.test.cjs` 核对仅有位置时不展示旧内容，自动打开不清手工未读。隐去原应用、使旧身份失效、打开再关闭侧栏、暂停查询或延迟归档时，不得误开另一个会话。在单应用和多应用目录中分别复查。真机通过有授权的保数据覆盖核对回到同一页，不用用户消息制造测试样本。

在 Android 和鸿蒙各检查一次主聊顶栏与交接占位，两处都没有新建按钮。左栏搜索右侧只能有一个新建入口，按下后打开原有创建流程，取消保留原会话。仅在隔离数据中确认创建和回执，另验窄屏字号和项目操作锁。

用 `flutter test --no-pub test/connection_recovery_test.dart test/next_draft_test.dart test/paragraph_playback_test.dart test/folding_test.dart` 在 `mobile/flutter` 回放手机输入与正文。仓库根执行 `node --test tests/harmony-reading-recovery.test.cjs tests/harmony-live-reading.test.cjs tests/harmony-composer-sheets.test.cjs tests/harmony-reading-typesetting.test.cjs` 复核鸿蒙。隔离时钟与布局断言只证明受测时序，真实设备另验。

Android 和鸿蒙先验[阅读与输入连续性](../docs/frontend-maintenance.md#后台恢复无感)。对受影响的主聊、侧聊分别测试。固定窗口、字号和键盘状态，对比退后台前、本机首帧、重连中、在线接续、回答结束、长文补齐和图片解码后的画面。检查中间帧，记录可见消息与行内位置、输入框和工具栏坐标、草稿及选区。

| 场景 | 通过条件 |
| --- | --- |
| 私网、目录或历史页延迟，连续切换前后台 | 本机核验通过后原文即可读，重连不清屏、不换会话、不挡住输入。旧连接的迟到结果无效。 |
| 第三段淡入时失流，重复收到网络事件，继续输入，旧回执迟到 | 记录原行与光标、编辑、正文追上、允许写入四个时刻。断流立即停写，约一秒才在原标题区提示，恢复或撤权后不留旧提示。回执不得清掉新输入或触发重发。 |
| 手机窄屏与小平板竖屏，含大字号、输入法、长标题和高权限 | 分别测量图标和触控区，核对停止、审批和权限仍能找到。展开整轮先见阶段说明，单独打开命令。窗口跨过边距分界时比较同一行的偏移。 |
| 回看旧消息时回答结束，或重连期间继续上滑、选字、编辑 | 可见的稳定消息留在原位。旧书签不拉回，输入与选区不被覆盖。贴底时才追随新增内容，触摸可中止。 |
| 同轮选择、追加输入、最终答复，随后恢复或补齐历史 | 正常完成后默认只保留一个过程入口，已答选择和补充前后的说明不冒出。真实补充和最终答复可见，主动展开顺序正确，待处理请求仍可找到。 |
| 长文、文件引用、图片和手动展开的过程 | 已显示的内容不退回短预览。文件框、图片占位与操作栏不因重新核验而消失或挤动正文。 |
| 身份变化、撤权或发送回执丢失 | 旧内容按权限撤下，在线核验前不可执行受限操作，写入不重放。 |

任一适用场景出现可复现的退化即判失败。分别记录本机可读、在线核验和允许发送的时间。隔离回放、授权真机结果和未验项分开列出，不能用平均耗时或最终截图代替中间帧检查。

Android 从 Flutter 的[前后台切换](../mobile/flutter/test/foreground_session_test.dart)、[主聊交接](../mobile/flutter/test/resume_handoff_test.dart)、[侧聊断线与重试](../mobile/flutter/test/side_resume_test.dart)、[历史折叠](../mobile/flutter/test/folding_test.dart)、[滚动与输入](../mobile/flutter/test/comfort_test.dart)和[文件引用](../mobile/flutter/test/reference_continuity_test.dart)开始。鸿蒙从[前台阅读](harmony-live-reading.test.cjs)、[本机预览](harmony-native-startup-preview.test.cjs)和[私网恢复](harmony-private-network.test.cjs)开始。具体运行环境见下文。

设备报告分列[本轮实际结果](../VERIFICATION.md)和[仍需补测的场景](../docs/architecture/mobile-session-continuity-plan.md#4-验收与测量)。覆盖安装核对原签名、包名、版本、设备身份和数据目录。仅完成安装时，不把该设备计入阅读、输入或私网验证。比较稳定画面时注明键盘状态和取样区域，逐帧检查另记。

### Android 主聊增量和任务提醒

在 `mobile/flutter` 运行下列检查。原生服务用例只在专用模拟器运行。

```sh
flutter test --no-pub test/reading_journal_test.dart test/background_sync_test.dart test/task_alerts_test.dart test/resume_latency_test.dart
bash tool/check_node.sh
CODE_ASSISTANT_EMULATOR="$TEST_EMULATOR" bash tool/check_sync_service.sh
```

用合成主聊核对持续生成、同键改写、任务收尾、关闭预览、旧格式迁移、写入中断和跨电脑隔离。回看历史和贴底各测一次。系统通知按来源回放正文、工具、重试、连续选择和最终回答。对照网关事件和「本次运行耗时」的提醒记录，分别统计收到事件、系统接受和重复回执。不得把提交成功算作用户实际看到提醒。

真机按相同负载交替运行基线与候选，后台 5 秒、30 秒、3 分钟和 10 分钟各场景至少 30 次，覆盖生成、完成、等待选择、空闲、锁屏、进程回收、断网换网、弱网和网关重启。分列 P50 和 P95，热首帧目标 100 ms，冷启本机正文 500 ms。核对已提交消息、锚点、选区、草稿、合法提醒和无额外后台唤醒。相同亮度、电量、网络和温度下复测持续输出与待机，功耗、卡顿或内存持续退化超过 5% 时暂停对应优化，排查后重验。

产品分组日志由 `bash tool/check_node.sh` 中的 ReadingJournalTest 验证。覆盖可变长度补丁、1 至 128 条逐次新建读取器、合并边界短写、原线性格式、篡改、清除和容量。独立策略对照仍显式使用线性格式作基线。应用实验包需在模拟器先核对 30 次恢复和两种深度的回读，再用同摘要包上真机。两端分别停止测试进程后重开，核验最后正文与草稿。记录见[接入验收](../VERIFICATION.md)。

#### CA Storage Lab 独立存储测试

在 `mobile/flutter/tool/storage_lab` 运行 `python3 -B test_results.py` 校验结果解析。配置 JDK 17、Android SDK 平台 36、Build Tools 35.0.0、`ANDROID_HOME` 和 adb 后，`python3 -B run.py` 只构建和验签。执行设备测试前显式设置 `ANDROID_SERIAL` 并取得当次安装授权。`python3 -B run.py --run` 会临时安装独立包、显示进度、逐组输出微秒样本并核对清理。专用模拟器可加 `--self-test` 先注入一次超时。仅在比较无窗口行为时加 `--headless`。

测试包无联网权限，使用一次性测试签名和自身的 Android KeyStore。只允许主用户且不覆盖已有测试包。设备 20 秒无进度会报告最后阶段，宿主另设 240 秒总上限。断连时须重新核对安装和清理状态。成功必须具有内容逐帧校验、清理、正常完成和十组各 30 个完整样本，按升序第 15、29 个值复算 P50、P95。只把固定深度结果用于比较相同工作量。递增回读用于观察趋势。旧预览使用合成偏好存储，进程内回读可能命中内存。该实验不测 Flutter 渲染、网络或电池。

同目录运行 `bash check.sh` 核对四种策略每一步的还原、未发布临时文件、中间分组缺失与分位数解析。授权后用 `python3 -B run.py --run --strategies` 运行对照模式。合并相同长度的相邻增量块，合并前后分别回读。对照模式要求 20 组共 998 个完整计时样本，含 7 组写入、13 组回读和 7 个累计字节值，另在第 127 条校验一次逐条追加内容。运行结果见[真机记录](../VERIFICATION.md)。这些格式仅供实验，不能直接迁移应用缓存。

### 会话接续隔离回放

从仓库根目录执行。两端读取[共享事件表](fixtures/session-continuity.json)，每步核对本机可见性、文本、发送许可和写入次数。Flutter 还驱动真实 Workbench 和控件，鸿蒙 Node 用例执行抽取的 ArkTS 逻辑。后者不渲染 ArkUI，需另做设备逐帧检查。

```sh
(cd mobile/flutter && flutter test --no-pub -r expanded test/continuity_test.dart test/session_resume_test.dart test/side_resume_test.dart test/resume_latency_test.dart)
node --test tests/harmony-session-runtime.test.cjs tests/harmony-native-ownership.test.cjs tests/harmony-device-binding.test.cjs tests/harmony-native-commands.test.cjs tests/harmony-live-reading.test.cjs tests/harmony-native-startup-preview.test.cjs tests/harmony-private-network.test.cjs tests/harmony-offline-archive.test.cjs
(cd mobile/harmony/tsnet && go test -mod=readonly -race -count=1 ./...)
(cd mobile/harmony/tsnet && BRIDGE_TEST_NODE_30S=1 go test -mod=readonly -count=1 -v -run '^TestNodeIntervalCost$' .)
(cd mobile/flutter && tool/check_node.sh)
.venv/bin/python -B scripts/test-backend.py -p test_session_resume.py
.venv/bin/python -B scripts/test-backend.py -p test_update_subscriptions.py
.venv/bin/python -B scripts/test-backend.py -p test_session_subscription_lifetime.py
```

- Flutter 固定 20 毫秒 RTT，每条路径跑 30 次，止于首次已核验视图。另用虚拟时钟各回放后台 5 秒和恢复后 30 秒，统计请求、未压缩载荷、订阅和重拨。两种统计有重叠，不相加。
- Go 长测每种策略各用后台 5 秒和静止 30 秒，计数代理代次、目标查询和拨号。测试使用合成对端及路由变化事件，不含真实 tsnet 控制流量。
- 网关隔离监听测试覆盖首帧前后变化、登录撤销和旧协议回退。静止源用可控时钟按 200 毫秒采样 30 秒，含两端点，共 151 次探测。该夹具没有接入管理器，只对文件版本读取计数。另测本机清单，5 秒间隔共 7 次接入检查，不遍历 SSH 主机。各层独立回放，不把计数换算成电量或端到端耗时。
- 设备验收按[计划矩阵](../docs/architecture/mobile-session-continuity-plan.md#4-验收与测量)单列。Android 仅对专用模拟器执行 `flutter test --no-pub -d "$CODE_ASSISTANT_EMULATOR" integration_test/chat_test.dart`、`tool/check_resume.sh` 和 `tool/check_alert_launch.sh`，工作目录为 `mobile/flutter`。这些入口会更换测试应用和操作合成数据。
- 单验 Android 窗口时，在专用 API 30 x86_64 模拟器运行 `flutter run --no-pub -d "$CODE_ASSISTANT_EMULATOR" -t test/preview.dart`。用合成主聊分别测试按键输入和直接点 LatinIME 英文字母。按 Home 5 秒，经启动入口或最近任务返回，分别记录键盘是否显示、无需重新点按能否续写、重新打开键盘后原文和光标是否保留。不要发送。最近任务里点应用图标选分屏，另一窗打开系统设置。核实两窗都可见并处于分屏模式，再将分隔条拖到底部。以相同键盘状态比较分屏前后内容区，排除系统栏并区分光标闪烁。记录进程与实际画面，单凭启动命令成功无法判定分屏。

## 跨平台网关

在 Windows、macOS 和 Linux 上使用 Python 3.13。仓库根目录下先执行第一条，它会创建测试使用的 `.tmp`。Windows 可将 `python` 替换成 `py -3`。

```sh
python -B scripts/test-backend.py -p test_gateway_platforms.py
python -B -m unittest discover -s tests -p test_platform.py -k LifecycleTests -v
```

Windows 测试使用临时命名管道和跨进程 TCP，macOS 读取两个进程的 Unix 凭据。仅在对应系统执行原生用例。启停用例使用合成 MagicDNS 名称与空数据目录，检查控制记录清理和停止确认后的进程退出。Windows 另在临时目录中模拟失效的 `py`，用 `python` 逐一调用运行、管理和停止入口的帮助，并核对 cp1252 重定向下的 UTF-8 输出。实际 Serve 访问需另行按[操作说明](../docs/getting-started.md)在获准设备检查。

## 源码回归

```sh
python3 -m venv .venv
.venv/bin/python -m pip install -r requirements-test.txt
npm ci
.venv/bin/python -B scripts/test-backend.py --source-only
npm test
npm run test:boundaries
npm run verify-notes
python3 -B scripts/check-source.py
(cd mobile/harmony/tsnet && go test -mod=readonly ./...)
```

后端默认发现 `tests/test_*.py`。加 `-p 'test_private_gateway.py'` 可定向核对 Unix 对端、私网会话、CSRF、退出和本机健康检查。`--source-only` 跳过特定原生编译与运行夹具。跳过项须单列。

`npm test` 与兼容命令 `npm run test:desktop` 自动发现 tests 目录中的 Node 测试，保留私网、会话、ArkTS、上游客户端与本地渲染验证。

## 网页退役与移动端资源

- 旧网站、布局、注入宿主、Playwright 和脚本拼接不再发行。替代检查覆盖[私网入口拒绝](test_mobile_only_gateway.py)、[代理与请求边界](test_http_proxy.py)、[设备认证](test_private_gateway.py)、Git、终端与文件权限。
- 运行 `node --test tests/mobile-assets.test.cjs tests/process-icons.test.cjs tests/xterm-dom-grid.test.cjs tests/harmony-resources.test.cjs` 核验离线资源摘要、许可与入口。鸿蒙原生归档、输入、分块传输和撤权由 `harmony-offline-archive`、`harmony-history-transfer` 和 `harmony-native-bridge` 等用例覆盖。
- 运行 `python3 -B scripts/test-backend.py --source-only -p test_managed_gateway.py` 检查新包与过渡安装。兼容 ZIP 只生成一个无执行内容的旧清单。源码与新网关均不读取它。
- 从旧版升级前请自行保存浏览器本地草稿、待发和书签。设备上另验离线公式、图表、终端、应用授权、原会话继续阅读和已撤销授权拒绝访问。不要把 404 或 API 健康检查当作会话可写的证据。

## 原生端

- [Flutter Android](../mobile/flutter/README.md#构建) 运行分析、单元测试、Java 生命周期与 Go 检查，再编译 ARM64 调试包。
- [鸿蒙](../mobile/harmony/README.md#构建与验证) 检查 Go 和 Node 夹具、源码归档与未签名 HAP。真机记录见[验收矩阵](../docs/architecture/harmony-native-coverage.md)。
- [隔离性能验证](../scripts/perf/README.md) 与 [串流验证](../scripts/perf/stream/README.md) 单独执行。真实设备安装、操作会话和串流必须另有授权。

## 双向草图与单窗口串流

```sh
.venv/bin/python -B scripts/test-backend.py --source-only -p test_sketch_stream.py
node --test tests/harmony-sketch.test.cjs tests/harmony-live-reading.test.cjs tests/deepseek-web.test.mjs
```

[草图技能](../.agents/skills/harmony-visual-reply/SKILL.md)的会话验收应在用户同意后分开进行。用合成图，让用户自行选择标记位置，收图后再报告实际位置。只记录路径和结果，不提交图片、原文或标识。

| 场景 | 验收要点 |
| --- | --- |
| 空白草图 | Codex 仅发一张单题卡，受理后不结束轮次。用户发送回答后，原问题带回实际图片 |
| 标注用户上图 | 唯一授权附件与画布底图一致。多图不明确时手选，不自动猜图 |
| 标注助手发图 | 先有用户旧图，再由助手展示不同图片。只从助手图预览标注，收到带原底图和新增笔迹的普通附件，无重复问题卡 |
| 等待与退出 | 仅有回执时不描述图片。DSH 已入队后允许下一轮接图。用户改用文字、放弃或授权过期时不重发 |

上述合成用例核对问题归属、图像分块、重复提交保护、应用登记、授权与撤销。另见[离线媒体夹具](../scripts/perf/stream/README.md)。真实观看只能由用户在平板发起。单次性能验证含准备和清理最多 180 秒，不允许重测、接力或断线续测。不要自动点击真实应用卡片。
