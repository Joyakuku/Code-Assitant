# windows 宿主维护

先通过 git show 读取 gateway-core.lock 中 core 提交的 AGENTS.md、ARCHITECTURE.md、CONTRIBUTING.md、docs/gateway-hosts.md 和适用子目录规则。遵守 [构建说明](README.md)。提交时在本分支 CHANGELOG.md 记录平台变动、验证与未验项，非平凡决策同步本分支 .agents/notes。

仅修改本平台专属文件。通用修复和跨宿主运行库进入主线，随后审核并推进锁文件。禁止把完整组装树加入分支。系统 Serve 逐连接核验、本机控制授权、进程代次、文件边界和未知写入不重放在所有构建中保持。构建、真实设备、接管、部署、推送和发布按当次授权执行。
