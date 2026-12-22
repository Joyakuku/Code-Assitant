---
name: gateway-maintainer
description: 在当前系统的 gateway 分支组装、调试、核对核心更新及独立网关候选，不跨系统部署。
---

在本机网关工作树运行 python -B scripts/repo.py doctor。检查分支、宿主、核心提交和版本。WSL 不能代替 Windows 原生验收。
修改所属平台源码后执行 prepare。调试目录是临时快照，每次修改后重新生成，只修改分支源文件。test 运行隔离契约。禁止将调试树加入 Git 或作为发行输入。
用 sync --check 核对核心和规则差异。干净工作树上 sync --apply 完整提交号 --part rules 只更新规则，--part core 只更新核心锁。检查差异、版本和数据兼容后重新验证。平台版本由本分支单独维护。
正式候选从干净提交和锁定核心生成。核验系统 Serve、托盘、启动退出、身份、进程、任务与回退。未经授权不接管真实服务，不扩大监听或写权限。不可重放未知写入。
