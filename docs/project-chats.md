# 新建项目聊天 / Create a project chat

**Android**　在「新建对话」选择当前接入下的项目，可以搜索项目名或路径，按需填写标题并点「创建」。找不到项目时先刷新，再到电脑核对原客户端和工作目录。若提示上次创建的结果待确认，先回会话列表核对，避免重复创建。

**鸿蒙**　从左侧会话栏新建。按当前接入选择主机与项目，成功后按创建回执打开会话。目录同步较慢时先查看原列表。

### 不同接入的创建方式

下表说明各接入的创建条件，按钮和可选目录以当前客户端返回的能力为准。切换电脑或接入后重新核对目录。

| 接入 | 项目目录所在位置 | 最后一步 |
| --- | --- | --- |
| Codex App | 选定的本机或已登记 SSH 主机 | 创建并打开 |
| Codex CLI | 选定的本机或已登记 SSH 主机 | 创建聊天 |
| WSL Codex | 选定发行版、用户及配置目录对应的环境 | 创建聊天 |
| Claude Desktop Code / Cowork | 当前 Desktop 环境 | 填写首条消息，创建并发送 |
| Claude Code CLI | 本机或已登记 SSH 环境 | 填写首条消息，创建并发送 |
| DeepSeek Harness Desktop | 当前 Harness 工作区所在电脑 | 创建并打开 |

浏览和选择目录不会创建聊天或发送消息。Claude 需要首条消息才能创建会话，因此按钮明确标注 **创建并发送**；其他接入先创建空聊天，之后由用户输入发送。提交后若结果尚不能确认，请先检查原环境，不要重复创建。

Codex App、CLI 和 WSL 的聊天名称可留空；填写后使用该名称，留空保留原生无名称状态，后续由原客户端命名。创建空聊天本身不会调用模型生成名称。

Codex App 和 DSH 的项目聊天会复用所选目录对应的原生项目。本机 Codex 目录尚未登记时，会打开电脑 App 的空白新建页，由 App 登记项目；若电脑端需要确认目录，请先完成确认，再返回重试。确认原生项目已保存后才创建聊天，登记结果未知时不会重复登记或创建。支持项目归属接口的 Codex 会核对新聊天保存后的归属，DSH 使用原生工作区 ID 创建聊天。此操作不移动已有聊天，也不改写已有项目设置。

Codex 本机新目录需要 App 支持目录登记入口；旧运行时仍可沿用 App 已保存的项目。SSH 的新目录请先在电脑 App 添加为项目，再返回选择；已有 SSH 项目及 Codex CLI 创建不受此限制。DSH 的任意新目录创建需要更新后的连接器及支持原生工作区接口的 Harness；旧连接器仍可使用其已有能力，升级连接器后才显示选择其他目录的入口。DSH 没有独立 CLI 或 SSH 接入选项。

Claude Desktop Code 若提示需要信任工作区，请在电脑的 Claude Desktop Code 页面打开所选目录，亲自确认“信任工作区”，再返回重试。所选目录、聊天名称和首条消息会保留；网关不会自动授予信任。超时或连接中断仍需先检查原环境，不能按信任拒绝直接重试。

目录权限使用原运行环境的权限；创建失败不会自动切换用户、账号或执行环境。选择项目不迁移已有会话，也不修改原项目配置。

## English

On Android, open **New conversation**, search by project name or path, select a project and optionally enter a title. On HarmonyOS, start from the conversation sidebar. Check the selected host before creating a chat.

Available projects and creation actions depend on the active client. Paths belong to the selected runtime environment. Recheck the selection after switching hosts.

Browsing does not create a chat or send a message. Codex App and DSH use **Create and open**; Codex CLI and WSL use **Create chat**. Claude requires an initial message and explicitly uses **Create and send**. An uncertain submission is not replayed automatically. Codex App and DSH reuse the native project for the selected directory. A new local Codex directory opens an empty Desktop creation page so the App can register the project. Complete any folder confirmation on the computer before retrying. The bridge waits for the native project record before creating a chat and does not repeat an unconfirmed registration. Existing chats and project settings are retained. Older runtimes retain the saved-project path. For a new SSH directory, add it as a project in the computer App first; existing SSH projects and Codex CLI creation keep their current behavior. Arbitrary DSH directories require an updated connector and Harness native workspace support. DSH does not offer a separate CLI or SSH connection.

If Claude Desktop Code requires workspace trust, open the selected folder in Desktop Code, explicitly approve trust, and return to retry. The selected folder, chat title and first message remain in the dialog. The bridge never grants trust automatically. A timeout or disconnect remains an uncertain submission: inspect the original environment before retrying.

Creation uses the original environment's permissions and account. Existing chats, project settings and connections are not migrated.
