# Code Assitant 验证入口

使用 Linux、发行版 Python（本次为 3.14）、OpenSSL、Node.js 24、npm 和 Go 1.27.5。Python 需支持 `os.posix_spawn(..., setsid=True)` 才能执行 Linux ZCode 进程隔离夹具。所有业务测试使用临时数据，请勿连接个人聊天或已部署网关。

## 跨平台网关

在 Windows、macOS 和 Linux 上使用 Python 3.13。仓库根目录下先执行第一条，它会创建测试使用的 `.tmp`。Windows 可将 `python` 替换成 `py -3`。

```sh
python -B scripts/test-backend.py -p test_gateway_platforms.py
python -B -m unittest discover -s tests -p test_platform.py -k test_gateway_process_start_auth_and_graceful_stop -v
```

Windows 测试使用临时命名管道和跨进程 TCP，macOS 读取两个进程的 Unix 凭据。仅在对应系统执行原生用例。启停用例使用合成 MagicDNS 名称与空数据目录。实际 Serve 访问需另行按[操作说明](../docs/getting-started.md)在获准设备检查。

## 源码回归

```sh
python3 -m venv .venv
.venv/bin/python -m pip install -r requirements-test.txt
npm ci
.venv/bin/python -B scripts/test-backend.py --source-only
npm test
npm run test:boundaries
npm run verify-notes
python3 -B scripts/check-source.py
(cd mobile/harmony/tsnet && go test -mod=readonly ./...)
```

后端默认发现 `tests/test_*.py`。加 `-p 'test_private_gateway.py'` 可定向核对 Unix 对端、私网会话、CSRF、退出和本机健康检查。`--source-only` 跳过特定原生编译与运行夹具。跳过项须单列。

`npm test` 与兼容命令 `npm run test:desktop` 自动发现 tests 目录中的 Node 测试。历史宿主交互保留少量[隔离夹具](fixtures/legacy/)，不参与移动端构建。

## 浏览器

```sh
PLAYWRIGHT_BROWSERS_PATH="$PWD/.local/tools/playwright" npx playwright install chromium webkit
npm run test:browser -- --project=chromium-wide --project=chromium-narrow
```

Playwright 启动本机合成网关，默认使用 18279 端口。测试结果在 `.tmp/browser-results`。完整配置还包含 WebKit，具体运行范围见[验证记录](../VERIFICATION.md)。独立脚本的检查方式见[浏览器说明](browser/README.md)。

## 原生端

- [Flutter Android](../mobile/flutter/README.md#构建) 运行分析、单元测试、Java 生命周期与 Go 检查，再编译 ARM64 调试包。
- [鸿蒙](../mobile/harmony/README.md#构建与验证) 检查 Go 和 Node 夹具、源码归档与未签名 HAP。真机记录见[验收矩阵](../docs/architecture/harmony-native-coverage.md)。
- [隔离性能验证](../scripts/perf/README.md) 与 [串流验证](../scripts/perf/stream/README.md) 单独执行。真实设备安装、操作会话和串流必须另有授权。

## 双向草图与单窗口串流

```sh
.venv/bin/python -B scripts/test-backend.py --source-only -p test_sketch_stream.py
node --test tests/harmony-sketch.test.cjs tests/harmony-live-reading.test.cjs tests/deepseek-web.test.mjs
```

上述合成用例核对问题归属、图像分块、重复提交保护、应用登记、授权与撤销。另见[离线媒体夹具](../scripts/perf/stream/README.md)。真实观看只能由用户在平板发起。单次性能验证含准备和清理最多 180 秒，不允许重测、接力或断线续测。不要自动点击真实应用卡片。
