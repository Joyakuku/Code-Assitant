# Agent Note: 鸿蒙工作台复用原 DSH Web 档案

Status: implemented

## Problem

电脑上已有 DSH Web 的项目、模型、排队消息和运行中任务。手机直接重建引擎会丢失任务归属。照搬 Codex 的权限、侧聊和停止语义也会导致错误操作。

## Decision

继续走[个人私网](2026-12-13-private-only.md)与已认证的本机回环插件。手动绑定 web 档案，保留电脑端对进程和账号的管理权。遵循[独立插件源码边界](https://github.com/Joyakuku/codex-mobile-bridge/blob/4419d1ad3a3d73db5b8526401a8e4d57dabb3ca6/.agents/notes/implemented/architecture/2026-10-29-dsh-plugin-source-boundary.md)与[安装来源登记](https://github.com/Joyakuku/codex-mobile-bridge/blob/4419d1ad3a3d73db5b8526401a8e4d57dabb3ca6/.agents/notes/implemented/architecture/2026-12-09-dsh-installation-provenance.md)。在协议 11 上增加可探测的 webProtocol，缺少原生状态的档案不显示新版操作。

历史以原生分页为准。当前会话按需观察 follow 和 control，版本缺口结束本次观察，下次从新基线开始。停止只针对重新核对过的当前轮次，编辑和插话同时核对条目摘要。Jobs 输出使用 readAt，保留模型读取位置。写入身份由绑定实例、渠道和配置摘要确定。发送沿用原投递回执，其余控制在加密记录中先登记请求，回执不明不自动重放。

历史传输的任务和界面按原顺序组成按需资源。只有支持原生离线档案且已绑定所有者时才装载，异步完成后再次核对所有者，防止切换期间连到上一账号。双语词典仍允许同步查询，中文原文优先直接返回，英文反查表在首次需要时建立。双语语言选项存在键值重叠，保留原反向映射并用完整词典对照。

## Alternatives considered

整页嵌入 DSH Web 需要另行维护阅读锚点、键盘交互和会话授权。将后台任务伪装成侧聊会让临时会话的生命周期操作落到原生任务上。两者均放弃。

## Consequences

观察租约在停止刷新后最多保留 12 秒。服务器保留最多八份观察，正文断档后需要一次重新读取。配置文件变化可能要求重新核对草稿。插件固定提交保存在本地独立仓库，公开仓库尚未包含该提交。部署步骤见[接入说明](../../../../docs/deepseek-harness.md#鸿蒙原生工作台连接-dsh-web)。

## Verification

本机 0.2.2-rc.5 的隔离档案通过插件安装、绑定、空工作区会话、原生权限回读和投递预检。合成测试覆盖第三方渠道身份、事件断档、双端回答竞争、队列变更与未知结果。鸿蒙隔离工程已编译。原档案、真实模型、真机操作、直连与 DERP 恢复以及性能对照仍待验收。
