# 单窗口串流和草图实验

遵守[短测上限与验收约定](../../../docs/architecture/harmony-sketch-stream.md)。同一验证任务累计最多 180 秒，含预热、切档和清理。禁止循环、拆轮和断线续测。host 和 tablet 从整次调用建立单调截止，任务号在本机一次性占用，包括中断和失败。每个任务只选一个命令，不得换号串接。主机进程组在总截止前终止，保留 25 秒清理，设备按启动时钟独立截止。HDC 中断仍会停止测试，恢复安装需另行核对。日常产品播放与测试预算分离。

Linux 网关的离线检查用 `python3 -B scripts/perf/stream/check_pipeline.py`。核对固定工具、两种编码、两种内存路径、八个档位的输入格式和私有反馈。管线保持 NULL，不接入实际窗口，不能证明驱动可用性和吞吐。

从仓库根目录按需选择一个示例。TASK 是本次授权任务唯一的 6–64 位小写字母、数字或连字符编号。正式入口仍只使用选定 Serve 主机的 HTTPS 443。此工具没有真实 UDP 监听、窗口采集或远程输入入口。默认不安装应用。测量工程中的 mediaEcho 只通过内存替身验证固定目标和短期回包，不向 ArkTS 导出拨号能力。构建和设备环境见[实验室配置](../../../.agents/skills/harmony-perf-lab/references/run.md)。

```sh
lab=.agents/skills/harmony-perf-lab/scripts/lab.py
python3 -B "$lab" stream check
python3 -B "$lab" stream host --task "$TASK" --profile 0
python3 -B "$lab" stream build
python3 -B "$lab" stream tablet --task "$TASK" --device --idle-confirmed --level 2 --seconds 5
# 仅在允许保数据覆盖与恢复、已确认当前常规包和空闲状态时执行
python3 -B "$lab" stream tablet --task "$TASK" --device --idle-confirmed --signed-hap --level 3 --seconds 5
# 仅在明确要求保留同包名测试版时使用
python3 -B "$lab" stream tablet --task "$TASK" --device --idle-confirmed --signed-hap --keep-installed --level 3 --seconds 5
```

- check 在本机私有临时工程校验源码注入。build 复用本机签名、版本和可信包校验，生成专用 measurement-only.hap。单独授权安装时遵守[保数据安装和恢复要求](../../../mobile/harmony/README.md)。在设置的「本次运行耗时」中使用画布、底图、压力线宽、缩放、撤销、PNG 自检和硬解枚举。只保留当前页面内存，未连接发送栏。
- host 需要 Python 3、Pillow、Go 1.27.5、FFmpeg（drawtext、NVENC 或 libx264）、ffprobe。仅在临时副本中复制现有 gVisor 栈并引入锁定的 quic-go。首次需获取 Go 模块。没有系统网络接口或转发路径。合成视频使用一秒循环 GOP。编码时间包含 FFmpeg 启动。H.264 作为所有传输的共同输入。HEVC 和 AV1 另做编码探查。CPU 回退另行标记。
- profile 0 为无整形内存链路，1–6 沿用 [probe](../../../mobile/harmony/tsnet/internal/probe/link.go) 的往返、上下行和千分比丢包。7 在测量时段按三等分切换轨迹，随机抖动沿用原实现。原始 IP 包在接收栈之前受损。手机真实 W0、移动数据和 DERP 都需要独立采样。现有 [peer_path.py](../peer_path.py) 中的 relayIndicated 不证明实际经过 DERP。
- 默认 L2，每组短测 2 秒，无预热，只查连通和缺帧。历史 full 组合超过本任务上限，不再执行。该组合每组预热 10 秒再测 60 秒，协议顺序轮换三次。历史 sweep 增加无整形 UDP 900、1100、1200、1232 字节 × 2、5、10、20、40、80 Mbps 组合。档位 L1–L7 为 720p30、1080p30、1080p60、1440p60、2160p60、1080p120、1440p120。
- tablet 只对唯一且已授权的 HDC 目标运行。要求 API 20 以上的 ARM64、现有 SDK、NVENC、调试执行权限和空闲设备。把独立探针和一秒合成视频传到随机私有测试目录并核对摘要，结束后只删除这两份文件和空目录。不会关闭应用。强制指定单一档位，默认 H.264 / HEVC 各 5 秒，按整个任务预估预算。硬解枚举含 AV1，实际解码只测 AVC、HEVC。缓冲区取出不含上屏、音画同步和功耗。
- Wi-Fi 调试使用已授权的 HDC 目标。只从本机已确认的设备配置加载 HPL_TARGET，必要时运行 `hdc tconn "$HPL_TARGET"`，核对唯一 Connected 和目标身份。不要把地址、完整布局和日志写入报告。HDC 只用于部署和取数，不能据此判断实际媒体链路。
- 零售平板可能拒绝执行临时目录中的程序。出现 device-exec-denied 时保留失败记录，禁止改变系统执行权限。可在本次授权允许覆盖时选用 --signed-hap，要求 API 21 以上。先按[恢复步骤](../../../.agents/skills/harmony-perf-lab/references/run.md)准备与当前安装匹配的 HPL_TRUSTED_HAP。手动确认没有活动终端、未保存输入或未结算写入，保持前台。工具检查本应用编辑器和忙碌标志，保数据覆盖后通过本次测量标记进入独立页面，不加载工作台。常规短测每档分别测 AVC 和 HEVC 的缓冲区取出与 XComponent 提交，每组使用 5 秒。四组各 30 秒加准备和清理超出预算，会在启动前拒绝。返回后台后停止，不能自动续测。保留逐帧数字，不保存完整日志。安装前复制并验签 recovery.hap。默认对已确认安装的测量包保数据恢复，预期 restore 为 verified。显式 --keep-installed 只适用于签名平板模式，预期 restore 为 kept，测试中断或部分未通过也保留。install-unconfirmed 时核对实际安装结果，禁止自动重试。确认原有授权和工作台加载情况。
- 留存版本从「设置 → 关于 → 本次运行耗时 → 串流与草图实验」进入。普通启动不触发测试。新版仅从本次标记和截止进入测试，提供停止，取消后不能重新播放。旧留存包没有新截止保护，不得用于重测。播放时仅设置本窗口常亮，离开后释放。画布只用于当前页面测试。恢复时按[安装核验](../../../mobile/harmony/README.md#真机覆盖安装与核验)使用同一报告目录下的 recovery.hap 保数据覆盖。
- 本地探针报告按连续帧号统计输入与取出间隔，按最后一条已记录帧区分输入与取出偏移。取出时刻减去在途时间近似为送入解码器前的时刻，两个计时点存在少量采样误差。偏移相对于原始帧号的计划，不把超时后未观察的帧当成已处理。相同视频只按完整来源摘要比较，汇总目录重复引用的样本只计一次。这些时序不能证明实际呈现。
- 历史长测仅用于解释旧报告，禁止复跑。当时先对 L4、L5、L6 分别执行 AVC 和 HEVC 的 5 秒显示测试，再以一个 HEVC 解码器持续播放 L3 30 分钟。用工作线程和有界队列每秒送出逐帧数字，按帧号去重并写入 frames.jsonl，结束时校验 108000 个连续帧号、正常结束码与至少 57 FPS。长测或高负载某档失败需独立说明。卡顿按取出相邻帧间隔至少 200 ms 计，包含启动等待。返回码 16 表示超时或帧数不符，22 表示待取样缓冲区已满。HDC 仅收集 BridgeMedia 标签的本次数字样本，使用 hilog -x，不能与 -z 同用。日志缺失不补造数据。约每 30 秒采样电池温度、剩余电量、充放电和进程 PSS。净电池功率取电压和电流估算，充电时不能推算解码器耗电。
- 历史长测采集断开时保留原始 frames.jsonl。若从本次签名包匹配的测量标记中找回末段和结束码，可另存 recovered.json，字段为 samples、result 和 done，帧号必须严格递增且与原记录不重叠。重新生成报告只统计可核实的连续区间，区间之间不计卡顿。末帧和正常结束码可证明输出计数与平均帧率，缺少逐帧证据时仍保留部分结果状态。
- 画布自检使用固定笔迹，逐次等待 ArkUI 绘制，canvasMask 各位 1、2、4、8 依次表示初始 PNG 解码、绘制后 PNG 解码、超过 100 个像素变化、撤销后逐像素还原。16 表示异常。即使全部通过也未验证手写笔、压感或真实发送。
- 结果在 .local/harmony-perf-lab 下。state.json 列出证据范围，transport.jsonl 每行一个组合，Times 为自该帧计划发送至重组校验的微秒数，零为未收齐。Stats 为上下行各自的包、整形丢包、字节。device.json 的 samples 为帧号、解码微秒、累计微秒、输出释放或提交耗时微秒。后者仅在 surface=1 时表示提交显示。首帧计时从解码器启动后开始。返回码 0 为正常结束，6–7 为配置或启动失败，8–11 为输入失败，12–16 为取帧、释放或帧数异常，17 为 Surface 绑定失败，18 为取消。结果未完整或超时须保留。三轮配对只解析历史数据，当前短测不补轮次。低延迟可能伴随缺帧，没有同画质和等线路预算验证前禁止推荐协议。
- 本地 PNG 检查经过 Uploads 与 DesktopUploads 的合成会话存储和解析。不会发送真实消息。授权检查为离线模型，不提供实际授权接口，也不代替 AI、设备或网关鉴权验证。后续真实网络、采集、输入及业务发送独立授权。没有窗口级隔离时保持只读。

回归使用 `python3 -B scripts/perf/stream/test_stream.py` 和 `python3 -B .agents/skills/harmony-perf-lab/scripts/test_lab.py`。host 自动跑 Go 丢片与重组测试。
