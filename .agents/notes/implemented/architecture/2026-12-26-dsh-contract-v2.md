# Agent Note: DSH 独立安装插件的本机契约 v2

Status: implemented

## Problem

事件、模型服务与账号配置变更曾要求同步修改网关、重打桌面安装包。普通手动档案有可用输入能力，鸿蒙原来要求每条 DSH 会话都提供 Web 版本。旧插件与托管宿主仍需工作。见[原提案及两轮评审](../../proposed/architecture/2026-12-25-dsh-plugin-adapter-layer.md)与[旧版宿主约束](../bug-fix/2026-12-25-dsh-04-connection-and-plugin-bundle.md)。

## Decision

独立包 0.3.0 用 [Harness 驱动](../../../../bridge/clients/deepseek/plugin/drivers/harness.mjs)发现会话能力与账号、目录修订，用[投影](../../../../bridge/clients/deepseek/plugin/drivers/projection.mjs)解释消息、活动、轮次和表单。[本机服务](../../../../bridge/clients/deepseek/plugin/contract/server.mjs)调用共用的原生宿主操作，区分分派前拒绝和派发后结果未知。托管注入保留已审核的单文件来源和协议 1。手动 v1 沿用旧投影和[既有 Web 语义](2026-12-16-harmony-dsh-web.md)。

[绑定适配器](../../../../bridge/clients/deepseek/manual.py)核对安装清单、稳定目录、实例、凭据指纹、端点代次和运行声明。成功握手后保存已确认的契约版本及锁要求。原绑定允许同路径同凭据升级，降级需要重新绑定。网关用[契约检查](../../../../bridge/clients/deepseek/contract.py)消费内部修订字段，投递时核对账号、目录和模型，草图签发前比对完整问题、说明与选项。能力取握手和会话的交集。新建按已连接档案的项目能力发布。普通档案允许已核验的文字投递，协商锁的档案沿用版本字段。手动 v1 到 v2 的草稿身份隔离。

回环请求只到本机，使用 Bearer，校验实例、代次与会话。响应上限 32 MiB。分派前冲突、忙碌、缺能力通过 conflict、busy、unsupported 和 notSent 报告。缺失会话为 not_found。分派后异常为 internal，回执保留 unknown。切换模式已接受但发送预检失败也保留 unknown。相同请求只核对已登记结果。

## Alternatives considered

按每个上游版本追加修订白名单会把维护压力留在所有网关。直接热加载远端脚本会引入新的执行来源。对全部档案强制使用 Web 版本会排除普通桌面档案。仅以插件版本识别账号会误用旧草稿。

## Consequences

兼容现有契约的上游改动可以独立替换插件。新增交互语义、托管启动或配置接管仍需协调对应实现。旧绑定完成迁移和回退演练后再评估移除旧协议。独立包以[已核对的本地快照](../../../../bridge/clients/deepseek/plugin-source.json)记载来源和逐文件摘要，保留前一版来源提交。

## Verification

[导出包联测](../../../../tests/test_deepseek_contract.py)将 ZIP 与 tgz 分别装入隔离宿主，核对普通与带锁档案的历史、投递、回执、身份变化和表单边界。[绑定回归](../../../../tests/test_deepseek_manual.py)覆盖升级及重启后凭据改变。[来源回归](../../../../tests/test_dsh_plugin_source.py)同时核对本地快照与旧提交校验。Windows 原路径安装副本、Codex 登记和原 DSH 接入已核验。真实档案的 v2 升级、发送及其他平台网关待验。
