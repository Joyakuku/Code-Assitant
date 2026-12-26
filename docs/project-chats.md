# 新建项目聊天 / Create a project chat

1. 在 Android 或鸿蒙打开左侧对话栏，点应用图标切换到目标接入。核对电脑、主机和接入后，点「搜索对话」右端的方笔图标。
2. 选择项目，按需填写标题。Android 可按项目名或路径搜索。想创建不属于项目的 Codex 对话，在列表里选「独立对话」（Android）或「不选择项目」（鸿蒙）。
3. 在 Android 点「创建」，在鸿蒙点「创建对话」。若显示结果待确认，先返回原会话列表和电脑核对。再次进入时点「已核对会话列表」只清除本机标记，不会创建、删除或重发对话。

找不到项目时点「刷新项目」。仍然没有目标目录，或新建按钮不可用时，先核对应用连接、原工作目录与创建权限。浏览项目不会创建对话或发送消息。

## 不同接入的创建方式

只有当前接入支持的操作才会出现。Codex App、CLI 和 WSL 支持创建空对话，标题留空时由原客户端后续命名。CLI 或 WSL 的目录属于所选运行环境。DSH 使用本机 Harness 工作区。

Codex App 和 DSH 会复用原项目，不迁移已有会话或改写项目设置。遇到未登记的目录时按原环境处理。

- **本机 Codex**　若桌面应用支持登记新目录，可能会打开空白新建页。按提示确认目录。网关会等待原生项目记录，结果未确认时请勿重复登记。旧运行时请先在电脑上保存项目。
- **SSH**　先把新的 SSH 目录添加到电脑 App 的项目列表。已有项目和 Codex CLI 创建不受影响。
- **DSH**　创建新目录需要连接器和原生工作区接口共同支持。未提供目录选择时，先在原客户端准备项目，再选已有的工作区。DSH 没有独立的 CLI 或 SSH 接入选项。

需要首条消息才能新建的 Claude 接入，请使用提供「创建并发送」的客户端。遇到工作区信任提示时，在电脑的 Claude Desktop Code 打开目录并亲自确认。超时或断线后先核对原环境的创建结果。网关不会代为授权或自动改用其他账号。

## English

On Android and HarmonyOS, choose the app in the conversation sidebar. Check the host, then tap the pencil next to **Search conversations**. Select a project and optionally enter a title. Android can search by name or path. For a standalone Codex chat, choose the option without a project. Browsing never creates a chat or sends a message.

If the result is uncertain, check the original computer and conversation list first. Acknowledging the check clears only the local reminder. It does not submit another request.

Codex and DSH use the selected native project. Confirm any new folder on the computer, and register new SSH projects there before creating a Codex App chat. CLI and WSL paths belong to the selected environment. DSH requires a compatible local workspace. If Claude requires an opening message, use a client offering **Create and send**. Approve workspace trust yourself in Claude Desktop Code.
