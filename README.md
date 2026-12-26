# Code Assitant · windows 网关

本分支独立维护 windows 宿主。构建需要完整 Git 历史、Python 3.13 和本机工具链。平台文件归属由组装器核对。运行时仍是用户自有电脑的系统 Tailscale Serve 私网服务。客户端为 Android、鸿蒙。

## 本地构建

在本分支提交平台改动后，使用未占用的临时目录。组装器只读取已提交的对象和 [锁文件](gateway-core.lock)。先组装和测试，再构建并复验安装包。

```sh
python -B scripts/gateway_assembly.py windows .tmp/source --contract
python -m pip install pyinstaller==6.17.0 -r .tmp/source/requirements-optional.txt
python -B .tmp/source/scripts/build-native-gateway.py --output-dir .tmp/package
python -B scripts/test-host-package.py .tmp/package --zip .tmp/candidate.zip
```

可选托盘需在运行网关的 Python 环境安装组装目录下的 requirements-tray.txt，使用 manage.py tray。无图形环境时仍可独立运行网关。上述命令不进行安装、接管、部署或发布。

## 更新共享核心

先获取并审核目标提交、兼容性和核心树变化。运行 `python -B scripts/gateway_assembly.py windows --lock-core <完整提交号>`，单独提交锁文件后重复上述测试。升级宿主版本时同步维护 gateway-version.json。构建流水线仅产生候选，统一清单审核由主线负责。发布、回退及维护规则可在锁定提交查看 docs/gateway-hosts.md。

## 平台版本

本分支使用独立的 `gateway-version.json`，当前宿主版本为 `v0.13.4`。平台标签格式为 `windows-vX.Y.Z`。共享源码来自 `gateway-core.lock` 记录的主线提交，平台标签只标识宿主。更新其他平台或主线发布批次不会自动提高本分支版本。候选构建不代表正式发布。

## 三条开发线

先使用 [project-coordinator](.agents/skills/project-coordinator/SKILL.md)，运行 python -B scripts/repo.py status 和 python -B scripts/repo.py issues。使用 prepare 调试当前工作区，test 执行隔离契约。正式组装仍从已提交对象读取。公共规则和核心分别使用 sync --apply SHA --part rules 与 sync --apply SHA --part core 更新，干净目录中核对变更后再提交。完整说明见主线 docs/architecture/coordination.md。
