# Agent Note: 兼容更新后的 DSH 宿主接口

Status: implemented

## Problem

DSH 更新后，桌面接入直接加载的 [宿主适配器](../../../../bridge/clients/deepseek/host.mjs)仍在调用三个已经换位置的宿主接口：会话历史从 `sessionController.page` 改为 `sessionController.events`，模型目录从 `sessionController.modelCatalog` 改为 `modelController.catalog`，工作区目录不再由 `workspace.path` 提供，而要按 `defaultEnvironmentId` 从工作区环境取得。继续调用旧接口会让历史详情、分支与子任务读取以及模型、账号、项目相关操作失败。

## Decision

适配器在调用点按运行时能力选择接口，不新增注入依赖。会话历史优先调用 `events()`，缺失时才回退到旧 `page()`；模型目录优先向 `ctx.get('modelController')` 的 `catalog()` 读取，缺失时才调用旧会话服务方法；工作区目录优先从 `workspaceRegistry.environments.mainDirectory(defaultEnvironmentId)` 取得，旧宿主才读取 `workspace.path`。新接口仍沿用原请求、超时、响应校验和错误传播，不改变接入认证、问答、批准、成员归属核验或未知写入处理。

## Alternatives considered

直接提高最低 DSH 版本并删除旧调用最简洁，但会让同一份宿主适配器无法接管仍在旧版本上的现有连接；要求每个宿主入口都注入新服务则会改动安装契约和旧版本。把缺失接口吞掉或用空目录继续执行会让用户误以为模型、历史或项目操作成功，因此新接口不可用时仍明确报错，旧接口仅作为真实存在的兼容回退。

## Consequences

同一适配器可服务旧宿主和更新后的 DSH 0.4。仅提供新接口的 [隔离测试](../../../../tests/deepseek-current-host.test.mjs)覆盖模型与账号读取、环境工作区目录、项目关联、会话创建、历史、分支和子任务；原历史分页、桌面、会话操作、项目目录及 Web 测试继续覆盖旧接口回退。未重启真实 DSH、切换服务或做真机联调；以后删除旧接口回退时，应同步简化能力探测。
