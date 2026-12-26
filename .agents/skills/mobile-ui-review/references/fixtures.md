# 复用无网样例和模拟器

以下命令在 mobile 工作树执行。两个模板都新建隔离工程。构建前后比对工程、输入版本及包身份，禁止把正常应用改成样例。用原生窗口验证交互，始终保留对应真实页面和权限检查。

## Android

在 `mobile/flutter` 目录先用 `flutter test --no-pub test/ui_review_test.dart` 验证合成数据。再按本次构建授权选择 ABI 和场景。以下为 PowerShell 示例。

```powershell
$project = python -B tool/ui_review/stage.py
if ($LASTEXITCODE) { throw 'staging failed' }
Push-Location -LiteralPath $project
try {
  flutter pub get --offline
  if ($LASTEXITCODE) { throw 'dependency check failed' }
  flutter build apk --release --no-pub --target-platform android-x64 -t tool/ui_review/review.dart --dart-define=UI_REVIEW=idle
  if ($LASTEXITCODE) { throw 'review build failed' }
} finally { Pop-Location }
```

独立包以 `.preview.unifiedqa` 结尾。这里用 x86_64 模拟器，arm64 设备按需改为 `android-arm64`。核对 APK 的应用标识、权限、签名和 ABI。样例沿用本机调试签名，禁止覆盖正常应用。使用前确认没有需要保留的同名测试包。

| UI_REVIEW | 核对动作 |
| --- | --- |
| idle | 向上找原问题，核对追问之间的公开说明、用时、左下落款、目标、命令详情。分别点无授权路径和有权限的第 419 行，返回后看变更卡与下方答复菜单 |
| single / batch | 进入第二轮约 2 秒后看单任务和并发完成胶囊，点击进入对应任务或列表，返回不重弹 |
| cycle | 3、7、11、15、19 秒依次核对启动、协作、停止、并发启动和完成。检查正文不重复，原任务仍可查 |
| long | 长文、键盘、滚回旧段、未送出的草稿、恢复时的同段位置。只在样例内输入合成内容 |

## 鸿蒙

在 mobile 工作树根目录运行。离线组装和限制见移动端 `mobile/harmony/tool/ui_review/README.md`。

```powershell
$raw = python -B mobile/harmony/tool/ui_review/prepare.py --scenario idle
if ($LASTEXITCODE) { throw 'staging failed' }
$review = $raw | ConvertFrom-Json
python -B mobile/harmony/tool/ui_review/prepare.py --verify $review.project
```

将场景换为 `lifecycle` 生成动态工程，约每 4.5 秒切换一次。对两份工程分别组装、检查 `--verify-hap`。独立包以 `.harmony.uireview` 结尾，未签名。缺少相符签名时只报告组装和自动化。确认命令弹窗直接展示命令和结果、列表只标失败行、变更卡不带旧路径按钮，引用只从正文或有效文件操作进入。

## Android 集成测试

从 `mobile/flutter` 执行。先运行 `python -B -m unittest discover -s tool/ui_review`。需要授权构建、干净的专用 AVD、指定的 Android SDK、Flutter 和既有双 ABI 依赖。脚本会检查模拟器身份、启动代次和原有包，重新生成隔离工程。遇到同名包时另选干净模拟器，不卸原有应用。

```powershell
python -B tool/ui_review/emulator.py timeline --authorized-avd $env:REVIEW_AVD
python -B tool/ui_review/emulator.py chat --authorized-avd $env:REVIEW_AVD
```

逐条核对退出码、批次日志中最终汇总和测试包清理情况。timeline 比对尾部入场、回看静止、并发段落及待回答计划。chat 涉及系统安全存储、模拟网关、草稿、文件、队列、授权拒绝及离线清理。系统异步操作以本次完成信号为准，保留有界超时与权限断言。

仅在专用模拟器上切换窄屏、宽屏、深色和大字。先记尺寸、密度、字号、主题和初始覆盖值，逐项恢复并复核。真机不改用户的系统设置。
