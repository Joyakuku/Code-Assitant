# 开发与验收

新设备先按[三条维护线](docs/architecture/coordination.md)确认工作树。面向使用者的版本和附件维护在[下载表](docs/downloads.md)。更新时核对中英文首页、操作说明、移动端指南、发行步骤、验证记录和更新记录，保留旧测试的版本与日期。

[多平台协作与新电脑初始化](docs/architecture/coordination.md) · 本机只维护 main、当前系统网关和 mobile。

先读[架构导航](docs/architecture/README.md)，在独立分支完成一项可验证的改动。对行为、协议、运行方式或验证策略的改变，保留取舍与证据边界。文档修正和机械重命名无需单独决策记录。

## 移动端首要验收要求

涉及 Android、鸿蒙或影响两端恢复的网关、私网、缓存和消息更新改动，先按[后台恢复无感](docs/frontend-maintenance.md#后台恢复无感)核对受影响的场景，再比较性能。出现可复现的闪屏、跳屏、过程误展开或输入丢失时，验收不通过。修复退化或撤回引入问题的优化后，按[同一场景复测](tests/README.md#后台恢复无感验收)。

## 开发环境

- 使用 Linux，支持 posix_spawn setsid 的系统 Python 3.12+、Node.js 24 和 npm。运行 `npm ci`，在隔离 Python 环境安装 `requirements-test.txt`。Go 模块当前使用 Go 1.27.5。
- [Android](mobile/flutter/README.md) 与 [HarmonyOS](mobile/harmony/README.md) 分别使用各自的 SDK，共享 tsnet 和[离线渲染资源](mobile/shared/README.md)。
- 本机配置、签名和运行数据保留在 `.local/`，生成文件与测试结果写入 `.tmp/`。勿提交授权凭据、聊天、截图、安装包或真实网络标识。

## 文档检查

在对应工作树暂存预期文件后执行。链接检查只读取 Git 中的本地目标，发行地址还要与相应的 GitHub 附件及签名清单对照。

```sh
git diff --cached --check
python -B scripts/check-source.py
python -B scripts/repo.py privacy --staged
python -B scripts/repo.py test
```

## 提交前

按[测试范围](tests/README.md)运行适用检查，列出未运行的设备或网络场景。保留现有工作树和运行任务。修改应用标识、签名、存储格式或协议前先规划兼容与回退方式。真实会话、安装、服务切换和对外发布须经明确授权。
