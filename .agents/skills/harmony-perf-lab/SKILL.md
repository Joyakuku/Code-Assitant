---
name: harmony-perf-lab
description: Automate recurring HarmonyOS debug HAP builds, signing verification, in-place HDC installation and matched W0/S1–S7 private-link tests for codex-mobile-bridge. Use for 鸿蒙性能回归、增量构建、签名调试包、保数据覆盖安装、八档网络配对测试、隔离串流、草图和解码探查及本机 HTML 报告。
---

# 鸿蒙性能回归

从仓库根目录运行 `python3 -B .agents/skills/harmony-perf-lab/scripts/lab.py`。每次选满足目的的最小模式。

- 在 Linux 上用 `python3 -B scripts/perf/stream/check_pipeline.py` 离线核对本机串流依赖和产品管线。全程保持 NULL 状态，不启动窗口或采集。
- `stream check` 校验测量工程，`stream build` 构建并验签，`stream host --task <唯一编号> --profile 0` 在内存网络栈做短测。仅在已授权的平板上使用 `stream tablet --task <唯一编号> --device --idle-confirmed --level 7 --seconds 5` 运行独立解码探针。Wi-Fi HDC 使用已确认的调试目标。零售设备拒绝独立执行时，可在本轮覆盖安装授权内加 `--signed-hap` 验证 XComponent 和画布，必须备好当前常规包，默认核实恢复。仅在明确要求保留测试包时追加 `--keep-installed`，核验 kept、原包备份和工作台。串流性能验证同一任务累计上限 180 秒，包含预热、切档和清理。禁止长测、拆轮续测或自动重测。主机与设备均有截止保护。任务编号只消费一次，失败也不能换号续测。日常工作台观看没有测量倒计时。见[串流实验与限制](../../../scripts/perf/stream/README.md)。
- `quick --check-only` 跑打包和网络回归，验证隔离测量注入。无需签名、SDK 或设备。
- `quick` 验签并构建或复用常规调试包。仅需要设备验证时增加 `--device --idle-confirmed`。
- `matrix --device --idle-confirmed` 构建常规包与隔离测量包，按 W0、S1、S4、S2、S3、S5、S6 两批、S7 两批、W0 执行同包读取配对，结束后保数据恢复常规包。
- `release --device --idle-confirmed` 先跑主机回归，再跑同一真机矩阵。保持版本，只组装调试包。完整业务验收按[性能测试指南](../../../scripts/perf/README.md)补验。

第一次配置、恢复与报告字段见[运行说明](references/run.md)。真实覆盖安装应有当前任务授权。操作前即时确认设备、工作区、当前电脑、输入和任务安全。独占锁只约束本工具，禁止与其他线程手动使用同一设备并行。脚本不重启网关、不切私网路由、不操作业务会话。

只向调用方返回一行运行摘要。按需查阅本机报告和必要的失败阶段，不读取签名材料、完整设备日志或聊天内容。说明哪些步骤实际运行、哪些缺数据。W0 是设备未整形的原始链路，S1–S7 是隔离模拟。三次身份读取的配对只衡量连接复用，不能证明业务完整性、绘制、真实蜂窝、中继或两个产品版本的收益。

维护编排器时运行 `python3 -B .agents/skills/harmony-perf-lab/scripts/test_lab.py`。测试夹具不会调用真机。
