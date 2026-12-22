# Linux 与鸿蒙私网工作台的隔离性能验证

[串流、硬解和草图实验](stream/README.md)使用隔离工程及内存网络栈。设备身份读取和视频收帧采用不同指标。

所有命令从仓库根目录执行。使用已有后端测试环境、Node 24 和支持用户命名空间的 Linux。报告工具处理本目录脚本产生的数字记录。不要把任意请求日志、用户文件、截图或真实聊天导入工具。本轮模板将隔离实验与无线 HDC 原始 WiFi 记录分组，静态走查与缺口见 [review.html](review.html)。

## 重放正文与网关响应

使用私有目录存放结果。先把两个源码版本的 bridge 和 mobile/harmony/entry/src/main/ets 分别解压进空目录。示例以本仓库首个提交为基线，候选为当前工作区。可通过 BASE 指定另一条本地提交。Python 夹具通过管道传递合成文本，不直接重定向夹具输出。

```bash
umask 077
mkdir -p .local .tmp
BASE=${BASE:-$(git rev-list --max-parents=0 HEAD)}
d=$(mktemp -d .local/perf.XXXXXX)
origin=$(mktemp -d .tmp/perf-base.XXXXXX)
git archive "$BASE" bridge mobile/harmony/entry/src/main/ets | tar -xf - -C "$origin"
driver="$PWD/scripts/perf/replay.cjs"
(cd "$origin" && node "$driver") > "$d/before.jsonl"
(cd "$origin" && node "$driver" --growth) > "$d/growth-base.jsonl"
node "$driver" --check > "$d/final.jsonl"
node "$driver" --growth > "$d/growth-final.jsonl"
python3 -B scripts/perf/overhead.py > "$d/overhead.jsonl"
node --expose-gc scripts/perf/soak.cjs > "$d/soak.jsonl"
```

固定样本从 1024 到 1048576 码点，包含合成 Unicode、代码、表格、公式、图示和末尾标记。常规和丢一次末片各 10 次，最大样本各 2 次。首条未分块只跑常规。随机操作号与请求序列随样本输出。静态样本 elapsed 截止读取模型返回，后续单独检查块和可复制正文。增长样本经 sync.parse_query 和 sync.read，35 步包含追加、修订、缩短、不变。该序列关闭模型生成等待，不能代表首字延迟。正文与请求数对照独立于 CPU 时延。

overhead 使用后端测试套件的临时 Unix 套接字和合成身份，每次 GET 新建连接，不访问运行中网关。soak 使用模拟 RCP、实际 GatewayHttp 和 SessionFrames，对每帧变换分割位置，每批检查会话关闭和记录上限。测试进程的 GC、RSS、FD 和线程数据只适用该进程。

## 同一基线的全链路复测

比较历史版本与当前工作区时，使用上面的私有输出目录 d 和全新源码目录 origin。

```bash
bench="$PWD/scripts/perf/gateway.py"
(cd "$origin" && python3 -B "$bench") > "$d/gateway-before.jsonl"
python3 -B "$bench" > "$d/gateway-after.jsonl"
python3 -B scripts/perf/ipc.py "$origin" > "$d/ipc.jsonl"
node scripts/perf/send.cjs "$origin" 20 > "$d/send.jsonl"
args=(--points=1048576 --delay-ms=30 --samples=20 --normal-only --check)
(cd "$origin" && node "$driver" "${args[@]}") > "$d/million-before.jsonl"
node "$driver" "${args[@]}" --codec-cost > "$d/million-after.jsonl"
(cd mobile/flutter && flutter test --no-pub --reporter expanded test/performance_compute.dart) > "$d/compute.log"
```

- `gateway.py` 在 Linux 上测试规范化后的 50、500、1200 行会话，预热三轮，每次追加末行并校验近期页只返回一个变化行。目录生成一万份合成空文件，固定修改时间，分开统计首屏与连续偏移。每组至少二十次。时间线更新和近期页共享同一个进程 RSS 差值，不能相加。字节为序列化大小，未发 HTTP。
- Flutter 微测交替比较同版的同步计算和后台计算。每组预热两次，记录二十次有效样本。`inputSize` 对图片为字节，对正文为 UTF-16 代码单元。`firstTickUs` 是先排入的零延时任务获调度的时间，`elapsedUs` 是得到校验结果的时间。二者都不代表设备渲染帧。对旧版做独立对照时使用旧版的 `messagePaths` 和 `FileIndex.bind`，图片只计算一次同步 SHA-256。
- `--codec-cost` 在正文读取计时结束后单独模拟压缩和解压，按网关 1024 字节门槛及级别 5 计算，排除认证响应。记录编码后字节和进程 CPU 微秒。正文特意使用重复模板，结果不能外推到真实聊天、系统 RCP 解压或无线网络。
- 普通发送比较两版客户端在同一个支持合并预检的模拟服务下的请求次序。隔离 HTTP 的 `delivery.cjs` 默认校验新流程，复跑需要独立预检的旧组合时在场景参数后加 `--legacy-lookup`。回执丢失仍须按原编号单独核对，所有场景只允许一次提交。

## 隔离网络

```bash
python3 -B scripts/perf/netem.py --samples 10 --compare "$d/before.jsonl" "$d/final.jsonl" > "$d/paired.jsonl"
for p in S1 S2 S3 S4 S5 S6; do
  python3 -B scripts/perf/netem.py "$p" --samples 20 --compare "$d/before.jsonl" "$d/final.jsonl" > "$d/pair-$p.jsonl"
done
for p in S2 S3; do
  python3 -B scripts/perf/netem.py "$p" --samples 30 --compare "$d/before.jsonl" "$d/final.jsonl" > "$d/loss-$p.jsonl"
done
python3 -B scripts/perf/check-isolation.py > "$d/isolation.jsonl"
```

工具强制创建新 user/net 命名空间，检查仅有 lo，固定端口、MTU 1500 和种子 1216 加方向编号，无法隔离即退出。仅生成合成 TCP，不接入 HDC、外部主机或线上网关。flower 按源或目的端口分离两个方向，独立加入丢包和限速。延迟设为目标减原始中位值的一半，S7 走三段固定轨迹，双向各加 5 ms 抖动。每档测暖连接回显、新建、512 KiB 上传下载，S1/S4 另有三连接并行。100% 丢包后重连并删除队列。check-isolation 只终止自己创建的模拟进程。

前后各自新建连接，预热一个回显，计时只含串行发送 8 字节长度头、1 字节请求体和接收指定长度响应的过程。使用 10 万码点单次正常读取的响应长度，未重放任何 URL、授权或正文。每轮互换先后顺序。首批和补测为两次命名空间，重复种子限制独立性。报告 P50 为中位数，P95 为最近秩，成功数不足 20 不列 P95。丢包专项另列，不混入主对照。serial_drops 计数包围建连、预热、传输和关闭，时间窗口比 serial_ms 宽。计数相关性无法证明特定数据包的重传时间，不能用它断言实际线路拥塞。

## 真实请求的本机诊断

在鸿蒙设置中打开「本次运行耗时」。轻量记录请求类型、状态、接收体字节和单调耗时。详细额外生成随机请求编号，记录 RCP 提供的 DNS、连接、TLS、首字节、总计时间点。标识由网关随成功的普通响应返回。网关无需额外端口、日志、环境或文件。重新进入或刷新可读最近 96 条。关闭并清空会立即换代，未完请求的记录随后丢弃。原有的启动节点记录独立。详细档只在专用测试期间短时使用。退出进程后不持久保留网络记录。

- at 是设备单调毫秒。rcp_ms 是请求开始后的累计时间，不能直接相加。status 0 表示没有可用的已核验响应。
- gw_us 依次给出 Linux 单调接收微秒、身份检查用时、检查完成到准备响应头用时。后者含处理和编码，不能等价为模型用时或客户端真正受理时刻。B 为压缩前后实体字节。流式、文件旁路、失败、旧网关可能缺少该部分。
- 设备开始和结束分别为 d0、d1，网关接收和准备响应分别为 g0、g1，统一成毫秒。网关减设备的时钟偏移受限于 [g1−d1, g0−d0]，另计设备时间量化误差。短时间取多次成功请求的区间交集，跨休眠、重连或不相交时重新校准。没有样本不能报告单向耗时。实际可见和可交互仍需 SmartPerf 与帧证据。
- 只允许选定 Serve 电脑 443。隔离 Linux 模拟不代理平板。不得把整形挂到宿主网卡、HDC、tailscale0 或共享业务端口。真机完成专用流量隔离和签名、任务、数据核对后再运行 W0、七档模拟和对照。真实业务直连或 DERP 还需对应连接证据。
- 本机合成数据保留在本轮私有目录。按需删除自己创建且核对过的独立测试目录，保留恢复快照与必要结果。切勿清除设备数据。

## 汇报与回退

```bash
python3 -B scripts/perf/report.py "$d" --date "$(date +%F)" --base "$BASE" --candidate "$(git rev-parse --short HEAD)"
```

可传入 --base-hap 和 --hap，工具只读文件并生成 SHA-256。输出为 report.html，离线打开。可用 --evidence cand6 选择一组门禁。revision-cand6 必须是对应源码的完整提交号，backend-cand6、desktop-cand6、harmony-cand6、check-cand6、build-cand6、go-cand6、boundaries-cand6、notes-cand6、reading-cand6 及同名 .rc 存放运行输出与退出码。未选择版本或缺少日志、退出码时标未测，版本不匹配时拒绝汇总。主报告配套说明以这轮同名数据集为准。若版本不同，须同步替换固定审查文字和运行清单。检查 [测试入口](../../tests/README.md) 和 [鸿蒙构建说明](../../mobile/harmony/README.md)。

恢复前查看 git status 与 git log，单独保存后来修改。在当前代码上按逆序撤回相关变更。只读预览 cc12886f、补读竞争 8428482b、并发读图 1c2e707e 可独立撤回。下一条编辑 88625d6d 依赖发送 cd708b0f。诊断 d134c219，正文增量 e7f9fbf0，图片 289e0d02，侧聊断言 0d194d2b 与发送实现配套，正文恢复 b8c85780。脚本验证依赖对应的运行实现，先撤回后续脚本提交再回退功能。逐次用 git revert 保留历史，遇冲突先核对原有改动。撤回后复跑后端、鸿蒙、Go、边界、笔记检查和签名验证。预览缓存升级与回退见文末。设备已经保留数据覆盖安装，网关已在核验任务后重启。涉及实际运行版本切换时重新检查任务和签名，保留原应用数据。

## 选型依据

| 决策 | 比较与证据 |
|---|---|
| 模拟 | [netem](https://man7.org/linux/man-pages/man8/tc-netem.8.html) 与 [网络命名空间](https://man7.org/linux/man-pages/man7/network_namespaces.7.html) 支持合成 TCP 双向分组实验，代价是 Linux 权限和路径失真。[Toxiproxy](https://github.com/Shopify/toxiproxy) 或 Go 流代理可控断连，但应用层丢字节不代表 IP 丢包。 |
| 连接 | [Tailscale 连接类型](https://tailscale.com/docs/reference/connection-types) 和 [锁定 tsnet v1.106.5](https://github.com/tailscale/tailscale/blob/v1.106.5/tsnet/tsnet.go) 区分节点就绪和业务拨号。[Go HTTP](https://go.dev/pkg/net/http/) 与 [HTTP/2](https://www.rfc-editor.org/rfc/rfc9113.html) 的池化和多路复用不能直接套到 RCP。基线逐请求关闭。真机对照后仅在单次操作内复用成功且已读完的 GET 会话，独立管理回调、取消与超时。写入与订阅保持隔离。 |
| 正文与事件 | [SSE](https://html.spec.whatwg.org/multipage/server-sent-events.html) 的事件编号需跨连接稳定，本项目 POST 订阅只有局部索引。继续重查权威版本，比盲用旧索引或改 [WebSocket](https://www.rfc-editor.org/rfc/rfc6455.html) 更容易保证兼容。前缀 SHA-256 比猜测追加多一次有界扫描，改写时安全回退，详见正文决策。 |
| 资源 | [HTTP 语义](https://www.rfc-editor.org/rfc/rfc9110.html) 与 [缓存重验证](https://www.rfc-editor.org/rfc/rfc9111.html) 支持以强版本核验原字节。磁盘缓存可跨重启，但额外涉及撤权、加密和原子提交。主会话使用限额加密副本和内存缓存，每次重新核验。保留原 [SQLite 原子提交](https://sqlite.org/atomiccommit.html) 和离线归档。 |
| 受理 | 参考 [Matrix 事务标识](https://spec.matrix.org/latest/client-server-api/)，沿用已有提交编号、原子登记和查询。未知时重发存在重复受理风险。选择临时输入与原稿分离，不引入第二个发件箱。 |
| 观测与绘制 | [Python 单调时钟](https://docs.python.org/3/library/time.html)、[W3C](https://www.w3.org/TR/trace-context/) 和 [采样](https://opentelemetry.io/docs/concepts/sampling/) 提供时间及关联设计参考。短编号和内存记录开销可测，缺少全程分布式关联。[OpenHarmony 性能建议](https://github.com/openharmony/docs/blob/master/zh-cn/application-dev/performance/arkts-performance-improvement-recommendation.md) 用于核对列表。RCP 以本地 SDK 的 TimeInfo 和 systemDateTime 声明为准。华为动态站点未取得完整正文。 |

## 本机分段分析

详细档中 OP main、side、check、open、stream 分别代表主聊、侧聊、核对回执、打开会话和一次订阅拨号。op 为本机独立操作号，id 匹配网关的响应采样。conn 仅表示 Serve 到网关处理器的连接及其成功采样顺序。未采样的响应不累计。begin、feedback、saved、verify、verified、claimed、dispatch、receipt、settled 分别为进入操作、更新控件状态、保存、开始与结束核验、登记、调用写请求、返回可解析消息与本机结算。最终结果随操作记录。subscribeStart 与 firstBytes 不证明收到了有效的 SSE 事件。preview、ready 为文字模型与在线模型，不代表帧。textHit 表示授权最近页中的一条已完成长回答按版本复用了工作台内存文字。

仅将同一设备、同一前台连续时段内「网络诊断 · 详细」、后续至多 96 条记录及可选的完整 RX 窗口放入本轮私有目录的 network.txt。不要附加其他页面、启动记录或原始日志。以下命令只读本机文件。

```bash
umask 077
python3 -B scripts/perf/trace.py < "$d/network.txt" > "$d/network-summary.json"
```

逐请求窗额外向两侧各放宽 1 毫秒，按操作求时钟偏移区间交集，uncertainty_us 为区间半宽，未另估晶振漂移。无可用测点、跨度超过 10 秒、区间不相交时不拟合。跨休眠、路由变化必须拆开采集。request_union_ms 是端侧所有请求活跃区间并集，不是整条操作的关键路径。unassigned 不推断归属。工具忽略格式不符的行并报告数量，不回显未知内容。原始截断日志可能缺少 begin 或结算，不能据此推断失败或成功。

## 主聊提交配对

```bash
node scripts/perf/send.cjs "$origin" 20 > "$d/send-cand9.jsonl"
```

使用上文解出的基线和当前源码。加载实际输入控制器的提交方法、DraftTransfer、OnlineReader、NativeCommands 与内存 SQLite 归档。只为合成目标模拟成功的身份、目录、最近页、回执预检与单次写入。每次 API 调用独立等 30 或 200 毫秒，零延迟组丢回执。每版每组 20 次，交替顺序，每次连续调用两次发送。仅测控件状态赋值、提交登记回调、网关适配器调用与完成回调。该测试不经过 RCP 和 tc，不含设备渲染、真实输入法与模型。send-cand9.jsonl 的后缀须与 --evidence 一致，报告只汇总每组各 20 份且编号配对的数据。原始序列只存数值、类别和一次性随机号。出现异常须保留输出、退出码和失败原因。

## 图片、存储故障、订阅重启和下载竞争

从仓库根目录运行，使用前面的私有目录、基线与本次证据后缀。图片实验需 Python Pillow 支持 PNG、JPEG 和 WebP。只在内存生成合成图，通过子进程管道交给 Node，不能直接把 pictures.py 的中间输出保存为诊断记录。大小图分别为 160×96 纯色与 1024×768 固定种子噪声。按十张一行建立最近页。测试检查预览全部字节、授权版本回查数、在途清理及有效缓存是否重取，未使用真实文件。

```bash
tag=cand9
umask 077
node scripts/perf/pictures.cjs "$origin" > "$d/pictures-$tag.jsonl" 2> "$d/pictures-$tag.log"
echo $? > "$d/pictures-$tag.rc"
node scripts/perf/restart.cjs > "$d/restart-$tag.jsonl" 2> "$d/restart-$tag.log"
echo $? > "$d/restart-$tag.rc"
node --test --test-name-pattern=SQLITE_FULL tests/harmony-offline-archive.test.cjs > "$d/disk-$tag" 2>&1
echo $? > "$d/disk-$tag.rc"
python3 -B scripts/perf/netem.py --contention --samples 20 > "$d/competition.jsonl"
echo $? > "$d/competition.rc"
```

restart 创建独占目录中的 Unix 套接字服务，逐次中断未完成事件，重启监听，核对新提示、旧回调和资源释放。只替代订阅传输，无法验证真机上的认证、网关重启或 TLS。数据库测试只限制内存 SQLite 页数，不消耗系统可用空间。下载竞争只在独立网络命名空间的 S1、S4 条件下，对比暖连接上的小请求与另一个连接下载时的小请求。按首字节后启动记录实际重叠，并保留失败。与应用内优先级、线程或连接池排队分开解释。

多图与故障夹具提交 fbaccf8b 没有修改 2057e10b 的运行源码。后续接收窗口功能需另行构建。回退时先撤回报告和取证脚本，再按版本次序撤回 2057e10b 的长回答复用、20e9f392 的核对摘要、2362b4de 的操作关联以及前述各功能。此阶段没有增加磁盘缓存，后续加密表的回退见文末。

## 实际接收窗口

打开详细档后再开始目标操作。至少等当前秒结束后刷新，在 30 秒内导出。原来就已开始的订阅不会混入本次诊断。连同 96 条以内的详细记录一起复制 RX1 和紧随的全部 RX 行，使用上述 trace.py 命令。不要复制下方的启动信息。没有 RX 时仍能分析原有请求，但不能推算流量峰值。

rcp_receive 为本次可见窗口内 RCP 向应用交付的下行字节，包含非成功请求、超出接收限制的回调和未结束的订阅。按开启详细档的单调时刻对齐连续整秒，最多 30 秒，空秒计零。peak_Bps 除以 1000000 得十进制 MB/s，peak_start_ms 列出并列峰值秒起点，longest_at_least_1_MBps_s 给出连续达到该阈值的最长秒数。by_route 按累计字节降序，windows 逐秒列出请求号及匹配到的操作。每秒前八个来源之外仅累计 overflow。切档与进程结束会清空，跨界突发可能被分开。不得将这个表和请求总量、网关编码量相加，不能从同类接口推定内容重复或推定实际线路速度。

## 真机 WiFi 分组与复测

在同一个私有结果目录的 matepad-wifi 子目录分文件保存 JSONL。label 对应 base 或实际构建后缀。installation 记录同签名覆盖结果 success、签名核验 signature 和原安装身份保留 retained。stages 只收录 ReadingMetrics 中允许的阶段名和相对毫秒，phase 为 cold 或 warm，stages 数组每项为一次操作。冷启动只展示第一份。sidebar 的 iteration 从零开始，action 为 open 或 close，upper_ms 包含滑动与控件查询。resume 的 same 表示同一进程，ticks 每项依次为启动后毫秒、目标窗口是否可见、空输入框是否可见。采集时核对目标应用在前台且没有未保存输入或传输。按 Home，等待 1.8 秒，启动同一应用，每轮最多查询 12 次，失败也保留。输入框只代表可见，发送资格另验。smartperf 分批记录 samples 中的 pss、ProcCpuUsage、fps 和 soc_thermal，不记录窗口或进程标识。

使用详细档观察两次恢复或打开侧栏。关闭页面后等到整秒结束，再进入设置刷新。只将网络段送入 trace.py，输出追加到 network.jsonl，补充 label 与 phase，依次用 warm-detail、visible 或 sidebar 标明操作。复查「关闭并清空」后无 RX 行。记录中不保留控件树、画面、业务内容、设备地址或真实标识。报告分开计算接收窗与已结束请求，核对窗口和类别总数。不同网关、进程、数据版本以及不同操作的样本不得合并推断性能变化。

回退设备前核对空草稿、附件、未决写入、签名、调试包和版本。仅保数据覆盖匹配的基线包，验证旧归档、身份、授权与草稿。网关代码回退后必须再次即时核对进程身份、任务、端口与 Serve 转发，安全时仅重启原服务。工具行修复 fc34dd6f 和目录返回裁剪 b5d3aba2 可分别回退，旧端不带 member 参数，旧网关忽略该参数。

## 真机虚拟链路校准

仅用于一次性独立工程。保持本机 Serve 和平板原有 tsnet 绑定。在全新目录解出当前提交的 mobile/harmony，按下面的顺序运行，正常工程不要运行 stage.py。以既有授权的调试工程方式构建，必须在 prepare-harmony 后再从副本构建一次原生库，否则打入的是普通库。不要把副本中的签名配置或安装包放入仓库或报告。

```bash
umask 077
project=$(mktemp -d .tmp/device-lab.XXXXXX)
git archive HEAD mobile/harmony | tar xf - --strip-components=2 -C "$project"
python3 -B scripts/perf/device/stage.py "$project"
sdk="$DEVECO_SDK_HOME/default/openharmony/native"
python3 -B scripts/prepare-harmony.py --destination "$project/entry/src/main/resources/rawfile/generated" --native-sdk "$sdk"
python3 -B "$project/tsnet/build.py" "$sdk" "$project/entry/libs/arm64-v8a/libbridge_tsnet.so"
(cd "$project/tsnet" && go test -mod=readonly -race ./...)
```

核验同签名、同版本、设备及任务后保数据覆盖。在本次运行耗时页保持详细记录关闭，先点 W0，再分别点 S1–S7，最后重跑 W0。每档完成显示 LAB1 到 ENDLAB 的数字段。模拟仅针对专用回环 CONNECT，目标与原应用严格相同。小请求为已有静态空页，下载固定 PDF 解析脚本，上传为带空 hosts 的只读活动查询加合法 JSON 空白。不会列举会话或投递内容。S7 以 50/100/30/0、500/8/3/3、150/40/10/0.5 三组总毫秒、下上 Mbps、单向丢包百分比依次切换，抖动每方向 ±5 毫秒，随机源为 PCG(1216,方向编号)，上行编号 1。每档最多 100 秒，退后台、退出页面或进程结束后不会留下系统规则。完成后恢复原签名常规候选包并确认入口移除。

首次校准 lab2 从目标扣除 W0 暖中位数。lab3 额外扣除首轮测得的部分调度开销，S1 至 S7 分别为 2、5、9、16、19、21、8 毫秒，单向增加量为差值的一半且不为负。以上修正只适合本次平板，不应套用到其他设备。保留每次实测偏差，固定载荷吞吐低于配置上限时不能说达到目标带宽。S7 切断在途连接并拒绝新拨号，另测即时失败、持续 2.2 秒后失败及恢复。早期 lab2 只切断存量，可能被底层只读重连掩盖。

报告从 matepad-wifi/profiles.jsonl 读取 label、phase、base、samples。base 为 LAB1 第三个数。samples 按行先取类别，后续字段只允许整数。请求依次为相对开始毫秒、等待毫秒、状态、响应体字节、TLS 与首字节时间点。ip 为两方向分组、丢包、IP 字节。dials 为尝试、拒绝、切断。switch 为时刻和已完成暖请求数。另存 hap-lab2 或 hap-lab3 的纯 SHA-256。校准结果与实际工作台操作表分开，不能外推为全链路业务验收。

在一次性项目上给 stage.py 增加 `--pairs` 参数可改测连续读取。保留 W0 校准和同一组模拟按钮。两组交替先后，每组在独立 GatewayHttp 上连续读取三次身份，检查绑定与返回的登录证明，失败立即结束。逐次新建与同一次读取内复用分别对应 0、1。read 行依次为配对编号、复用开关、通过次数、总毫秒、虚拟跳段拨号次数、RCP 非零 TLS 计时次数、接收正文总字节。未观测计数用 -1。只保留数字，不导出响应。W0 和 S1–S5 每批十对，S6 每批五对，S7 每两对切档，六对为一批。不同组均不继承前一组连接。两个变体在同一二进制内运行，用于分离握手代价，不等同两个发行版的工作台操作对比。

## 平板上的正文断块与完整操作

在另一个全新的副本中用 `python3 -B scripts/perf/device/body.py "$project"` 代替 stage.py。此模式不需要额外代理。只在运行耗时页加载 Python Timeline 和 sync 生成的合成数据。先选短样本，再选缺末块，检查部分可读与整篇操作不可用，再通过重新读取正文补末块。分别回到样本开头和末尾核对 LABHEAD、LABTAIL，点复制答复和更多答复操作中的引用完整答复。专用组件在调用系统剪贴板和真实草稿前转入内存 SHA-256 校验，避免污染用户数据。BODY1 从左至右为预期码点、收到码点、截断标志、续读位置、正文摘要一致、整篇操作原文一致、排版块数、请求偏移序列、复制与引用校验通过的码点数。记录组件树可见性时另列屏幕范围，不当成硬件呈现时刻。用完恢复原签名普通包。

## 真机隔离发送

在独立目录导出待测版本 mobile/harmony 后，用当前工具 `python3 -B scripts/perf/device/send.py "$project"` 代替 stage.py，随后按已批准流程构建同签名调试包。仅用于专用合成输入，整个正常工作台在该次安装期间不可用。务必先确认无未存输入、附件传输和本机操作。确保传输实现已替换，只有内存数据库及测试入口，设备前台为 SEND-LAB，发送按钮标识必须为 lab-dispatch。仅使用预填测试内容。等待30 和等待200 表示每次本地适配器调用的固定毫秒数，不模拟线路。丢回执放最后，核对仅有一次登记，保持待确认后恢复原包。

SEND1 保存序号、固定等待、丢回执标志、结算状态（1 已受理、2 待确认、0 其他）、适配器调用数、模拟写入数，随后为相对点击的毫秒数。依次为点击、状态可见、摘要可见、状态渲染后空闲、摘要渲染后空闲、首次请求、预检返回、写调用、模拟受理、模拟回执、结算。-1 表示未观察到。禁止把模拟受理、可见性或回调当作实际网关、系统呈现或业务时间。

## 加密存储、冷启动和图片重开

运行 `node scripts/perf/startup.cjs [源码目录]`。每轮重开合成 SQLite 库，记录初始化和读取调用数并逐行验证内容。有操作系统缓存，未使用设备加密，不能把耗时换算成 ArkUI 帧。用 `node --test --test-name-pattern='persistent preview|cache migrations|bound launch projection' tests/harmony-offline-archive.test.cjs` 在隔离库验证缺索引、损坏块、撤权、清理、回滚和失败中的事务。普通包回退保留同一加密库，旧代码忽略两张附加表，清理触发器保留。禁止在用户库手工删表、删除归档或执行测试 SQL。

旧站点样图路径已退役。请使用隔离网关和有明确授权的合成聊天附件对照首次读取、304、缓存损坏、撤权与重新解码。禁止使用真实聊天做性能采样。

### 加密首屏与末段帧

在全新未签名的鸿蒙工程副本、复制签名配置之前运行 `python3 -B scripts/perf/device/startup.py "$project"`。沿用发送夹具的离线绑定和封闭 HTTP，唯一入口循环三组固定正文各十次。只打开独立加密测试库，每次保存后关闭、重新打开并初始化。最后删除该测试库，检查 CLEAN。失败时保留 FAILED 和已完成行。覆盖安装前后都要验证包名、签名、设备和用户操作，结束后恢复普通包。

只提取 OPEN1 与 END 之间的数字。依次为序号、UTF-16 单元、保存、重新打开及初始化、读取、全文和锚点一致标志、读取结束至末段文字进入可见区、重新打开至随后帧空闲回调。时间均为设备单调时钟毫秒，缺失记 -1。结果证明本次列表末段的可见回调和帧回调，不证明像素、真实绑定耗时、网络恢复或操作系统冷启动。切换版本时固定样本和探针，不能将合并到同一纯文本块的结尾算作独立末段。

### Linux 端路径采样

`umask 077` 后在专用测试窗口运行 `python3 -B scripts/perf/peer_path.py --seconds 30 > "$d/matepad-wifi/peer-path.jsonl"`。只读本机系统服务状态，不主动探测。仅在唯一对端、名称符合鸿蒙节点、在线活跃且相邻样本身份一致时计算网关视角的计数差。变化、计数重置、缺样时标记未知。身份、地址和区域仅在内存中使用。设备重名可能误判，需另行核对设备与业务活动。不要用该结果授权。

对照 [Tailscale 连接类型](https://tailscale.com/kb/1257/connection-types) 与 [1.106.5 状态字段](https://github.com/tailscale/tailscale/blob/v1.106.5/ipn/ipnstate/ipnstate.go)。活跃且有当前地址、无节点中继字段时记录 direct。仅观察到归属中继区并缺少当前地址时只记 relayIndicated。每秒采样可能遗漏切换。计数覆盖节点之间所有流量，不等于 HTTP 正文、无线帧或单次操作。

## 从原生发送控制器到隔离桌面

在仓库根目录、已激活后端测试环境下运行。Node 24 使用内存 SQLite。脚本仅接受配对次数，Python 子进程使用仓库自有测试网关和临时桌面 Unix 套接字，无外部目标选项。

```bash
umask 077
PYTHON="$(command -v python3)" node scripts/perf/delivery.cjs 20 > "$d/delivery-before.jsonl"
```

每对轮换普通回执和模拟丢回执的先后顺序。每次双击、单次 POST、单次原 owner IPC 写入，在交付回执之前写入下一条合成草稿。丢回执后重开同一内存库的编辑器，限用只读核对，核对后检查发件箱与草稿。合成桌面先发生成中首段，再发跨 65536 码点的修订终稿。用实际 HTTP 最近页和正文详情核对唯一用户行、终稿和复制摘要。只输出数字、分类、随机关联号及结果。任一步失败时保留已完成阶段并非零退出。脚本的 marks 与 frames 以单调微秒计时。每次请求按子进程调用前后和父进程往返区间求时钟偏差交集，向外各放宽一微秒。

Serve 来源与设备绑定为测试替身，实际经过本机 HTTP 处理、账号派生、CSRF 校验、提交账本、桌面 IPC 与正文投影。accepted 为模拟桌面成功应答前，prepared 为网关准备响应头，after 为管道回到控制器适配器。输入组件下一条暂存、物理绘制、真实桌面、模型和工具时间另验。最后一次快照到阅读窗口含夹具序列化、IPC 解析、主动刷新与本机管道，不能推断无线网络时延。

网关两步对照使用相同的 delivery.cjs，分别在 f1afc924、594ae33a 和 3645ca93 运行，保留 delivery-before、delivery-ipc 和 delivery-final 三组 JSONL。独立编码对照使用可信的本地基线源码目录，每组预热一次后交替运行 20 对。原始 UTF-8、密集转义、无转义与稀疏换行分开记录。

```bash
python3 -B scripts/perf/ipc.py "$origin" > "$d/delivery-encoding.jsonl"
git rev-parse 3645ca93 > "$d/delivery-revision"
```

delivery-revision 只在上述三个版本及独立编码证据齐全时创建。网关改动不涉及归档格式和设备安装包。回退按 3645ca93、2265eec8、594ae33a 顺序撤回，保留原来的 IPC 大帧、原始正文、控制字段和文件授权测试。重启前再次核验服务、进程、监听端口、Serve 路径和任务影响。

## 回执与实时订阅交错

```bash
for mode in events reconnect; do
  PYTHON="$(command -v python3)" node scripts/perf/delivery.cjs 20 "$mode" > "$d/delivery-$mode-clean.jsonl"
done
```

在独立桌面测试基础上，打开真实临时网关的 POST /api/updates，使用 SessionSubscription 与 SessionFrames 解析分片。适配器暂留写响应，先发布首段，在收到失效提示并核对权威页后再交付或丢弃回执。reconnect 在终稿之前关闭事件流，断流时发布终稿，通知控制器流已结束，等待重新核验和新初始事件。拒绝旧连接迟到回调。每次退出等待所有夹具观察线程结束，再清理数据库。events 中的 read 是夹具读取事件的时间，不能推断服务端写出时刻。测试显式在事件后立即刷新，不包含页面 120 毫秒的合并窗口、屏幕绘制或真实网络。

### 终稿静默时的页面恢复

在独立、未签名的归档副本使用 `python3 -B scripts/perf/device/quiet.py "$project"`，其余签名、保留数据安装和恢复步骤与启动测量相同。仅开放内存传输和临时内存库。首块为 65,536 个码点，最后一个码点为旗标，末块两次返回 502。前十次随后恢复，第十一次持续失败，第十二次在 180 毫秒时移除页面。没有新订阅事件。每次最多等待 1,800 毫秒，确认 CLEAN 再恢复普通包。失败只记录标志和已有数字。不要保留控件树。

QUIET1 到 END 字段依次为序号、前缀完整且禁止整答复制、首块请求次数、末块请求次数、无效请求数、页面交给启动保存的次数、整答摘要匹配的码点数、LocalChat 读回匹配、页面挂载请求到末段可见及随后帧空闲回调的毫秒数。缺失时间为 -1。初次交给保存函数时可能没有可写记录。此测量不操作剪贴板，不测真实网络和进程重启。用同一夹具先后对比 122d3b0a 和 97678eb0，普通包不包含探针。回滚时保留现有存储，以核验过的旧版同签名调试包覆盖，核对账号、启动选择和草稿，不删除归档。

同一页面在 QUIET1 后输出 PHASE1。字段为序号、未完整提示可见、定时器登记、定时器进入、实时读取返回、阅读列表更新结束。统一从请求挂载起算，单位毫秒。未记录为 -1。可见回调可能排在重读发起之后。读取时长包含主线程调度，本夹具没有真实网关往返。判断离开是否及时还要核对最后一组定时器进入和末块请求数，不能只检查最终界面。

### 节点新建与首次探测

在未签名的独立鸿蒙副本中运行 `python3 -B scripts/perf/device/node.py "$project"`。生成资源后用副本自身的 tsnet/build.py 重建 ARM64，确认同签名、同版本、原普通包可恢复、设备前台空闲、无受影响任务后覆盖安装。仅对上次已验证、仍在已存列表及私网路由中的选定主机探测 443。不打开业务界面、读写会话或发送应用请求。退后台、取消、超时、需授权、未正常关闭均停止。结束后恢复普通包、确认身份与诊断状态。只记录 NODE1 到 END 的整数字段，不保存控件树或节点日志。

每次在进程内新建节点，退出后等 1,250 毫秒核对关闭，再开始下一次。20 次按 350、50、50、350 毫秒交替。旧版 5a713541 的实验在整个启动期间替换间隔，分档版仅在已观察到 dialing 时替换，保留授权等待、保留节点复探和超时规则。每行依次为序号、间隔、成功、ArkTS 启动到代理就绪、Go 存储已读、Start 返回、Running 已核验、TCP 探测成功、代理发布、首次本机查询读到就绪、探测尝试数、状态查询数。Go 时刻均从该次 BridgeStart 内部起算，使用单调时钟毫秒，未取得为 -1。仅用同一时钟相减。代理发布到首次发现是直接可归因的等待。节点和首次连接可能波动，不将不同次端到端时长之差全部归因于查询间隔。这里不会建立业务 TLS 或核对业务身份。

用 `node scripts/perf/node-clock.cjs "$d/matepad-wifi/node-ui.jsonl" "$previous" "$candidate"` 在相同的 Go 事件时刻回放两版 ArkTS，按参数位置输出版本、批次、样本序号、发现延迟和查询数。单独保留 replay 数据。此处没有真实调度开销。已发布就绪的状态不会被这个回放提前。

### 多组预览压力与回退

用空的临时目录保存 `git archive "$BASE" mobile/harmony/entry/src/main/ets` 解出的旧树，运行 `node scripts/perf/preview-pressure.cjs "$old" .`。十轮正反交错，每版使用独立内存 SQLite，在三个独立键范围写入同一组 50 张合成 PNG、JPEG 和 WebP，重建归档对象后逆序读回并逐字节检查。hit 和 missBytes 统计有效本地副本及缺失字节，不能当作真实传输量。lastMs 只比较最后写入、两版都在的 50 张，writeRows 为写入期间查询返回总行数。还原旧包仍读取同一表，下次存入新预览按旧上限淘汰。禁止为回退清除归档或应用数据。

### 普通包独立会话与目录负载

先运行 `python3 -B scripts/perf/member.py`，只使用测试网关与临时库。每对在同一个授权主机页交替获取整页和单个成员，比较完整成员值、完成状态、响应长度和请求耗时。输出保存到本机证据目录的 member-send-pairs.jsonl。页面内容、临时凭据及业务会话不写入结果。

真实写入只限已获授权的独立测试。启动前确认无在途输入、附件、审批或回执，先在本机桌面来源选择「不选择项目」，使用唯一合成标题创建一次。创建结果未知立即停写，仅核对列表与原创建记录。逐项匹配创建记录中的独立目录、本机来源、桌面类型、唯一会话和当前阅读标题，确保空编辑器。只对这一个新目标开启详细档并发送一条固定短问，要求仅返回固定短词，禁止工具和文件操作。发送前最后复核标题、正文、按钮、前台和该目标既有受理记录。按一次，结果不明只查账本。观察回执与屏幕短答，随后在运行耗时页刷新记录，仅把网络段交给 trace.py，关闭并清空。按原创建 ID 检查该会话恰好新增一条受理。诊断只写数值、阶段、真假标记和临时操作号，不落正文、会话号、控件树或主机信息。

本轮独立会话的数据在 matepad-wifi/independent-*.jsonl。create 记录尝试与回读，click 与 second 分别记录两次点击和主机轮询上界，trace 是详细档过滤输出，checked 为各轮累计记录数和匹配标志。两个普通包的历史长度不同，不能把时间差用作固定数据的提速比例。撤回 6036fa0d 后只恢复发送前整页查询，未改网关协议或存储格式。

### 真机独立会话的只读重开和增量刷新

使用上文「普通包独立会话与目录负载」的两轮独立测试，预期终稿依序为 BRIDGEOK73、BRIDGEOK74。只使用新建独立目录、两个唯一受理且无活动任务的本机 Codex 桌面会话。不要复用日常会话。核对原始创建和投递记录，在内存计算会话 ID、竖线和原独立工作目录的 UTF-8 串的 SHA-256 十六进制值，通过标准输入交给 `python3 -B scripts/perf/device/session.py "$project"`，不要写入参数、报告或仓库。替代 stage.py，仍需从独立导出工程重建原生库并核验签名。授权、当前页面、目录、来源版本、工作目录、账号、完整终稿和原绑定均须匹配。失配停止测量。实验只向专用子阅读器提供独立回环代理。测量请求只允许身份、目录和该目标最近页 GET，所有普通读写继续走原路径。未经选择或退后台不允许继续采样。完成后还原普通包并检查授权和编辑器。

从耗时页按 W0、S1、S4、S2、S3、S5、S6 两批、S7 两批、W0 顺序触发。每批校准一次冷读和十二次暖读，然后交替整页与产品代码，S6 每批五对，S7 六对，其余十对。两次增量刷新均从同一已读版本开始，额外一对不带已知行的显式打开。每次创建派生阅读器，不共享前次操作的 HTTP 批次。S7 另拒绝两次读取，第二次在 2.2 秒后，再恢复并主动读取，不等同自动订阅重连。每批沿用 LAB1 行协议。session 行依次为对次、产品组、显式打开、结果、总毫秒、请求数、身份字节、目录字节、最近页字节、非零 TLS 次数、携带已知行次数、成员投影次数和最后状态。结果 1 代表完整比对通过，0 无可用页，负值代表拒绝、内容不符或异常。对次 -1、-2、-3 分别为断开、保持断开和恢复。仅将校验通过的数字行及包标签、档位、校准量存入 matepad-wifi/session-pairs.jsonl，保留失败。lab28 是产品修改前在同一包强制切换投影的实验，随后版本仅对照组停用投影。比较的是在线阅读器返回时延，不是屏幕呈现。

### 首个有效订阅事件和自动重连

同上准备独立目录和精确两轮的测试会话。仅在临时导出工程运行同一条管道，给 session.py 加上 `--stream`。额外的 POST 只允许订阅该会话的 updates，逐字检查唯一主题、来源、目标、回调和 CSRF 头。只读请求限定身份与原目录位置。切换目标、离开测量页面或退后台即取消。未使用系统改路由、端口转发或额外守护进程。保留正常订阅的超时、心跳解析、撤权和自动重拨。实验只观察首次有效变更，不触发业务写入。

按 W0、S1、S4、S2、S3、S5 两批、S6 两批、S7 两批、W0 运行。每组三次轮换旧方式、仅投影、投影且复用，保留独立订阅连接，计时至 SessionSubscription 交付首个合法变更索引。S7 另在初次有效事件后切断当前虚拟链路，允许新连接，记录原生控制器重拨及恢复事件。持续离线与主动重读在上一节独立测试。每批有 100 秒自动清理上限，超过 82 秒后不再开始新组。请保留不完整组和失败行。

只保留识别过的数字行与档位及测量包标签到 matepad-wifi/stream-pairs.jsonl。stream 行为组次、策略、结果、耗时、核验完成、完整帧、有效变更、短 GET 数、身份与目录字节、短 GET 非零 TLS 次数、成员投影次数、订阅次数、失效提示次数、断流至重拨、断流至恢复。时间单位为毫秒，组次 -1 为断流，时间 -1 为未到达，结果 1 为成功、0 为未得到事件或超时、负值为拒绝、取消或注入失败。普通包通过运行耗时页详细档采集三次前后台恢复，过滤到 stream-resume.jsonl，随后关闭并清空。普通包的首批字节可能为心跳，禁止合并两种计时。覆盖回同签名普通包后核实身份、原两条合成终稿、编辑器和实验入口移除。

### 真实冷进程分段

在原始 WiFi 上以独立的两轮固定短答为启动候选。对未签名的新导出目录运行 `python3 -B scripts/perf/device/cold.py "$project"`，不叠加其他测量入口。只在原生耗时页增加固定阶段名，不记录参数、返回内容或绑定值。每次先检查无在途操作、允许覆盖、签名、版本与身份，使用同一调试包保数据覆盖安装，核实进程切换、两份完整短答和空编辑器。仅把冷启动组允许的阶段名和相对毫秒数写入 matepad-wifi/cold-path.jsonl 的 stages，同一行记录 label、iteration 和 changed。不要落盘控件树。结束后覆盖回普通包并检查临时阶段已移除。

页面开始到归档就绪包含加密库打开和初始化，与设备绑定读取并行。等待绑定结束至凭据核对结束是第一次本机核对。启动查询包含结果集读取，候选回调结束到可见是首次出现文本行的等待。这里的起点晚于启动图标点击，终点早于可以发送。不能外推无缓存、巨大历史或系统冻结的时间。

### 目录成员与其他会话竞争

用后端测试环境运行 `python3 -B scripts/perf/directory.py`，仅在临时私有网关读合成目录。每组交替比较整页和成员，每个变化样本都向非目标历史追加一行，无变化样本前以整页预热。每版产生 80 条数字记录，分别保存为 member-directory-before.jsonl 和 member-directory-after.jsonl。比较相同 projection、changed、pair，核对目标完整行、输入时间读取次数、累计读取微秒和端到端 HTTP 微秒。该耗时不含平板连接。独立会话的普通包复核在同一 WiFi 下每组切回前台三次，按 trace.py 采集并清空详细诊断，写入 matepad-wifi/directory-trace.jsonl，phase 分别为 before 与 after。只记录当前操作的阶段与数字，重启安全检查见项目私网说明。

在 `cold.py` 的独立导出上加 `--window normal` 或 `--window prepare` 复测窗口创建至本机正文可见。后者仅提前申请同一上下文的 S3 加密库连接，不提前读表或绑定。交替顺序，使用相同 iteration 的 lab32 和 lab33，记录到 matepad-wifi/window-path.jsonl。首轮编辑器轮询是否超时另记在 launch.jsonl，不能用后续成功覆盖。正文可见按 ArkUI 可见区回调计时，窗口创建之前的成本和物理显示均未测得。该策略仅供隔离导出，未进入普通包。

### 网关历史长行

从当前版本取 `scripts/perf/rollout.py`，在包含对应版本 bridge/ 和空 .tmp/ 的两份隔离导出中分别运行。仅使用临时合成历史，逐轮核对输入时间与最近一轮完整字节。输出 member-rollout-before.jsonl 和 member-rollout-after.jsonl。每个大小各 20 次，进程内输入时间缓存逐次清空，不清除系统页缓存。同时重跑目录竞争，长行优化版本的结果另存为 member-directory-linear.jsonl。

### 后续网关和同包复核

用相同的 Skill 普通包复测 3f0bba79 与 a8ee337a，阶段为 previous、linear，label 为 hpl。每次核实独立会话的两个已受理记录、两份终稿和空输入，详细档记录三次回前台后关闭并清空，前后各四批。整页 36303 字节、成员 1349 字节仅用于本次固定数据。响应大小发生变化时先检查范围再分类。报告同时显示订阅首字节，不能把并发请求的耗时相加。长行本机夹具用后端环境执行 `python3 -B scripts/perf/rollout.py`，按版本保存为 member-rollout-before.jsonl、member-rollout-after.jsonl。另以 directory.py 采集 member-directory-linear.jsonl。

项目已安装 harmony-perf-lab 时，可按该工具说明在独立测试页运行矩阵。确认已恢复普通包、测量入口消失、诊断关闭、两条固定终稿和原受理账本未变、编辑器空闲后，在 matepad-wifi/restored.jsonl 增加一行，after 为运行号，controlsRemoved、disabled、editor 为实际检查的布尔值。执行 `python3 -B scripts/perf/import_lab.py "$d" "$run" "$gateway"`，依次指定证据目录、16 位运行号与核实过的 8 位网关提交号。只接受单次完整采集，复用采集器的白名单重新解析所有数字行。重复导入相同结果不增加样本。未完成、重试与失败记录留在对应本机工具报告，不能用成功样本代替。该矩阵只验证同一包中独立与复用连接的三次身份读取。

### 五次投递前 GET 的实机配对

按独立会话一节先核实两份固定终稿、原始创建记录、两份唯一受理记录与空输入。只对同一个未签名的隔离导出运行 `session.py "$project" --preflight`，指纹仍经标准输入传递。使用不同的未投递随机编号做只读状态查询。只允许身份、当前页指定成员、固定最近页及该编号对应的投递状态 GET。没有提供 POST、登记、编辑或写入入口。每次读取核实绑定、权限、目录、来源版本、两份固定终稿、未投递及当前可写状态。关闭页面、切入后台或失配即停止。实验前后核对账本无新增。按原同签名覆盖步骤恢复普通包。

每组交替三段连接与一次操作内连接复用。W0、S1、S4、S2、S3 各十对，S5 每批五对共两批，S6 每批四对共三批，S7 每批五对共两批，末尾再夹测 W0。每批最多在 80 秒内开始新组，失败、中断和缺对保留。写入 matepad-wifi/preflight.jsonl，格式同 session-pairs。每个 check 数字行依次是组号、复用开关、成功标志、总时间、最近页核对结束、投递状态返回、阅读器 GET 次数、投递 GET 次数、非零 TLS 次数、身份合计字节、目录字节、最近页字节、投递状态字节和投影次数。时间为各次开始后毫秒。无计时为负一。报告按同批同组核对，单次状态为非成功时不进入配对时延。采集器首次在结果页误判诊断状态，下一档未发起，保留首批及 probe-errors 记录。

### 峰值秒组成

`trace.attribute_windows` 只在分析机上处理已脱敏的同一档采样。请求必须完整落在连续 RX 窗口内，先扣除按编号分列的接收回调。编号已分列的秒内不会再进入同秒的溢出项。若剩余字节只有一个可能的溢出窗口，按请求类别记入该秒。多个候选、窗口外和未结束的请求均不猜测。归类总量超过该秒溢出量时停止并检查原始数字。每秒直接归类、核对归类和未归类合计应与原始计数一致。报告不修改原始数据，不与请求表、隧道或系统字节相加。

### 普通包冷启动与重连分组

固定原始 WiFi、加密归档和两轮独立短答，覆盖安装前核实签名、安装身份、空编辑器与任务，覆盖后核对进程变化、原两条终稿、受理记录和诊断关闭。每次递增 iteration，按版本从零开始。matepad-wifi/final-cold.jsonl 只写 label、iteration、changed、confirmed、disabled、首次停在离线页的 offline 标志和固定阶段的整数毫秒。按进程变化、原目标与关闭状态均核实的记录统计。页面初始化至文字进入可见区不含进程创建和实际显示。网络未恢复也保留本机可见时间。目录和在线页的计时各自独立。

若首次未见编辑器，保留 launch.jsonl 的首轮观察。已到离线页时先确认原两条终稿、当前独立目标和受理记录，才允许按唯一的重新连接按钮。以同一 label 与 iteration 在 retry-cold.jsonl 记录 recovered 和 upper_ms。旧版手动恢复的联网阶段与首次混合，不能用来估计首次成功耗时。新版本将手动重连另起计时。若进程是否更换未核实，changed 留空，单列该次并保留失败分母。补测不能替换原尝试。

只在独立无签名导出运行 `python3 -B scripts/perf/device/cold.py "$project" --start-timeout`。该测试仅以四次 starting 轮询后返回 timeout 替换首次节点启动。然后走真实的同机同路由检查、建连、身份和终稿核对。仅用上述独立短答，按普通包冷启动步骤采集到 timeout-cold.jsonl，另记节点启动、节点启动超时、节点重新建立、发现节点就绪和原生身份核验。完成后保数据覆盖回普通包，复查诊断、原目标、受理记录及空输入。不将注入等待计入普通包分位数，不将本试验当成真实超时复现。

### 本机网关与终端资源

使用网关所属用户的 systemd 环境，在仓库根目录以私有文件权限运行 `python3 -B scripts/perf/gateway_resources.py --count 181 --seconds 5`。默认观察 bridge-private.service，每轮核实用户、仓库、入口、进程和启动标记，仅输出相对毫秒、累计进程 CPU 毫秒、RSS KiB、线程、文件描述符和套接字计数。服务退出或换进程时中止。输出写入 gateway-resources-加包标签的 jsonl，退出码按同名前缀写入 rc 文件。只统计本机网关进程，不采集套接字目标或请求内容。与 peer_path.py 分开使用，后者按秒观察节点总量。两者均不发送业务请求。多任务并发影响资源，不将短时回落解读为无泄漏。

若当前独立目标显示「此对话尚未在电脑端打开」，仍须核对独立标题、原受理记录、两条回答、无操作或待处理输入、在线身份及在线页。仅记 readonly=true，不触发打开或恢复编辑，不把只读视为连接失败或可写。无线轮询未及时识别、站点拒绝和用户取消要单独记录。

同进程分批观察时，普通包保持关闭诊断。先记录空闲状态，每组四次 Home 后 1.8 秒回到原应用，复核进程、独立目标、受理记录、终稿、无待处理输入，记录 read-resume.jsonl。分别标记无线调试首次观察到的空编辑器或在线只读入口。每组结束后读一次耗时页，在 stages.jsonl 标记 resource-warm，仅使用最近四个回前台操作，不能重复累计上一组。再开关侧栏两次，分别记 sidebar.jsonl，静置后用 SmartPerf 采样五次。resources.jsonl 只记批次序号、相对毫秒、进程匹配、可取得的线程数、描述符数和 RSS。系统不允许读取时留空，不提升权限，不输出文件名或进程表。共五组，结束另静置一分钟再采一批。该观察只反映当前历史长度、网络和空闲期。控件可见、在线核验和实际显示三者分开。

## 鸿蒙阅读诊断

只用于已授权设备的调试签名应用。它没有用户界面、网关路由或常驻服务。开发机从仓库根运行以下命令，设备标识使用当前明确选定的 HDC 目标。

```sh
python3 -B scripts/perf/reading_probe.py --target "$HPL_TARGET" --seconds 60 --diagnose
```

省略时长时仅读当前日志缓冲。最长 180 秒，保留最近 4000 条数字事件。采样中 PID 改变即停止。不要先清系统日志。报告写入本机 `.local/reading-probe/`，无外部资源或网络请求。只读取应用进程的 ReadingProbe 标签，不存原始日志、正文、对话号、网址、命令和用户输入。

可选的 `--diagnose` 在原汇总中增加 `diagnostics`，按打开序号列出最近页、过程页、列表详情请求、整页重载次数，以及新键和增量换行峰值、同一显示序号的行高往返。时间与 HTML 首行共用零点。峰值各自计算，行高配对在挂卸载和整页加载时重置。按[项目排查技能](../../.agents/skills/harmony-reading-diagnosis/SKILL.md)复核前后事件。发现新跳变模式时同步更新技能与回归用例。

执行中按时间对照 19（原首行移位，−1 表示离开窗口）、28（手动展开或收起）、12 和 29（布局与当帧显示序号、跟随、手势、问答）。`anchorShifts` 和 `toggles` 给出事件原值。`frameChanges` 标出间隔最多 100 毫秒、首行索引和滚动量相同但顶距与行高同时变化的相邻样本。它只是回看片段的线索。手动开合打断对应行的高度往返配对。旧包没有这些字段，不能反推手势。

`viewportReturns` 列出相邻两次视口改高的往返时刻，必要时排除键盘与旋转。`validations` 对应事件 30，记录最近页核验结果。1 范围无效，2 身份被拒，3 仅桌面运行状态暂失，4 写入归属改变，5 读取授权撤销，6 电脑或账号变化，7 阅读归属不一致。仅 3 保留既有阅读并暂停操作。覆盖安装前后按应用进程分段，无法取样期间单独记缺口。

诊断中的 `anchorSamples` 以 19 为起点，只比较同一轮列表更新前后的有效 12、29 样本。原键仍在时按新索引比较，消失时比较原槽。记录间隔 `gapMs`、是否同一显示序号 `sameCell` 以及上、下边缘的差值 `topDelta`、`edgeDelta`。零高、缺少归属和未匹配的旧索引都不足以判定位移。跨手势、开合、视口、问答或再次更新不配对。两个采样点之间仍可能缺帧。

事件 31 和报告中的 `partialWindows` 只记录当前轮不完整时的窗口变化。四个整数依次是已验证页行数、当前轮行数、实际跳过的前缀行数、是否追底。跳过前缀只影响显示，零值表示本次没有通过这条路径接续。不能把每条 31 都判作一次跳变。应核对相邻的 18、19、7 和帧归属。没有轮次标识、正文或按键内容。初次标记或部分轮次跨页也可能产生此事件。

先对照打开、预览、在线就绪、可见和挂卸载，再核对最近页、过程页、版本复核以及正文投影。新键骤增但相同键的正文没有变化，应检查读取范围和历史拼接。过程页多于请求详情事件时，检查任务清单和其他读取者。若行未替换而位置变化，检查行高、可见首行、跟随与视口。时间为设备单调时钟的相对毫秒，布局以 vp 计。列表变更触发短帧采样，缓冲可能丢事件；打开序号 0 可来自冷启动预览，不能当成用户点击。缺少可见事件或空档不能直接判为白屏。
