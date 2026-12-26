# Agent Note: 权限变更与连接归属

Status: implemented

## Problem

权限面板读取策略时原会话可能重连。新连接的设置或旧快照里恰好出现所选模式，都会让未核实的结果看起来已生效。会话还可能以两种字段表示权限配置。逐字段合并会把旧的完全访问带进已经改回工作区权限的分支。

## Decision

[权限操作](../../../../bridge/app/service.py)读取策略前记录原执行者、运行时和连接代次。加锁后和写入前复核，写入时沿用执行者校验。收到原生端响应后，须有同一连接较新的有效状态才确认。CLI 由原生服务提供权限选项，只向本机已连通且可更改权限的主会话附加可选标记。读取历史不请求额外授权。

[权限投影](../../../../bridge/features/sessions/model.py)在同一版配置内解释别名。冲突时展示自定义权限，无法核验的分支配置停止创建。[权限目录](../../../../bridge/features/sessions/linux_permissions.py)拒绝重复的配置和含糊的可用性。[DSH 接入](../../../../bridge/clients/deepseek/host.mjs)在恢复等待结束后再读选项，避免沿用已撤销的选择。

## Alternatives considered

只看运行时名称可以区分桌面和 CLI，却无法识别同一运行时的重连。使用最后一条同名配置会让分页顺序决定可用性。仅凭写入回执展示选中状态会遗漏原生端按策略修正的结果。

## Consequences

无法确认的写入保留待核对状态，不自动重放。旧客户端忽略新增标记。[桌面回归](../../../../tests/test_hosted_permissions.py)、[CLI 回归](../../../../tests/test_cli_bridge_integration.py)、[权限继承](../../../../tests/test_permissions.py)、[策略组合](../../../../tests/test_linux_permissions.py)和[多设备撤权](../../../../tests/test_auth.py)使用合成数据。Windows 在隔离环境中验证，未改动运行中的接入配置。
