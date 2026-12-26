# 鸿蒙真机 UI 验收样例

在移动端工作树根目录运行。需要本机 Node 和 Python 3.10 以上。脚本只生成可单独编译的 ArkUI 工程，不调用构建、签名、安装、网络或设备命令。

```powershell
node --test tests/harmony-ui-review.test.cjs
$review = python -B mobile/harmony/tool/ui_review/prepare.py --scenario idle | ConvertFrom-Json
python -B mobile/harmony/tool/ui_review/prepare.py --verify $review.project
```

还要检查子任务通知时，把 `idle` 换成 `lifecycle`。每次运行都会新建 `.tmp/harmony-ui-review/<批次>/mobile/harmony`。输出的 `project` 是工程目录，`manifest` 指向文件摘要清单。编译前运行 `--verify`，检查内容、独立包名、入口、权限和签名配置。

若已获构建授权，使用本机配置好的离线工具链，在 `project` 目录执行标准 Hvigor `assembleHap --mode module -p product=default -p module=entry@default -p buildMode=release --no-daemon`。不需要构建原生库。回到移动端工作树根目录执行 `python -B mobile/harmony/tool/ui_review/prepare.py --verify-hap $review.project`。脚本检查原输入摘要以及未签名 HAP 的包名、权限、路由和原生载荷，返回文件路径与 SHA-256。该结构检查不能代替后续系统签名与验签。

## 对照检查

| 场景 | 操作与检查 |
|---|---|
| 空闲主聊 | 观察标题、目标、正文链接、变更卡及卡片下的复制和更多。展开“用时”，确认三个命令只在失败行标红，点击直接显示命令和结果。检查上下文折叠。 |
| 动态主聊 | 第二轮先显示原问题，每隔 4.5 秒依次出现单项启动、协作、中断、两项启动和两项完成。点击提醒检查任务详情或列表。会话可见性、聚合和去重沿用原生逻辑。 |
| 任务失败提示 | 等待 4.5 秒，检查错误提示和任务详情。 |
| 长文阅读与引用 | 从 16 轮记录中选一段文字，引用后输入虚构草稿。弹出键盘、切换前后台，检查原阅读位置、原稿和引用。 |
| 流式答复 | 查看 12 次追加，每次间隔 950 毫秒。切后台暂停计时，返回后检查恢复。 |
| 公式与图表预览 | 检查公式、成功图表和故意损坏的图表。 |
| 侧栏 | 切换 Codex 和只读 DeepSeek 样例。平板能检查串流不可用提示。 |

样例复用工作区、阅读页和编辑器。仅在内存保存虚构草稿，禁止发送和排队。退出进程后草稿消失。请使用虚构文字，手动复制仍会写入系统剪贴板。数据、提醒和流式输出均为模拟，不能证明真实接入、持久化、网络恢复、文件授权、上传或串流已通过。

## 安装与回退边界

临时工程仅有一个可启动的样例入口，包名为 `io.github.try2love.codexbridge.harmony.uireview`，桌面标记为“Code Assitant · UI 验收”。工程不含生产登录路由、网络权限、私网原生库、真实凭据和数据库实现。HTTP 调用与原生串流都被阻止。准备脚本不会读入私有签名材料，不接受自定义输出目录。

需要真机时按项目授权使用匹配该独立包名的本机测试签名。缺少对应材料时仅记录未签名构建和自动化结果。不得将模板移入产品工程、使用产品签名配置或拿样例冒充生产版本。回退时退出独立应用，重新打开原应用即可。按需清理由本次生成的临时批次。
