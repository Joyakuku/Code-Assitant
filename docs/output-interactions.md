# 回复中的审查与引用

Android 使用 Flutter 原生阅读页，可复制正文、引用所选文字或打开已授权的文件。鸿蒙的整轮复制与引用遵循[原生规则 A15](frontend-maintenance.md#主聊和侧聊)。Codex 的桌面、CLI、SSH 和 WSL 接入，以及 Claude、DSH，均使用当前会话的账号与工作区范围。

## 审查意见与后续操作

下列标记描述上游审查格式。原生客户端可能只显示文本。只有界面明确提供相应操作时才可打开卡片或跳转，保留源码便于回到原客户端核对。

完整的 `::code-comment{…}` 标记会展示为审查卡片，包含优先级、标题、说明、文件和行号。代码块中的示例和尚未输出完整的标记仍显示源码。卡片提供复制批注源码入口。

文件已获当前会话授权时，点击文件位置可选择“查看代码位置”，在文件标签中查看并高亮对应代码。项目之外或不可访问的文件只显示位置文字，不扩大文件访问范围。

`:codex-followup[…]` 显示为操作按钮。点击后，提示内容追加到当前编辑区；已有输入和引用保留。检查、修改内容后，仍需点击发送。

`codex://review` 链接保留完整目标，可复制链接或在 Codex Desktop 打开。链接包含可识别的 GitHub PR 时，同时提供 PR 网页入口；Desktop 专属审查状态不会被当作普通文件读取。

## 选中片段引用

有「引用」入口时，可选中所需文字后点「引用所选文字」。核对片段、原对话和附件后再发送。接入不支持引用时可复制文字自行编辑。

Android 已保存的引用和输入文字保存在当前设备的草稿中，按电脑、账号、应用、主机和会话区分。返回列表或切换会话后，再次进入会恢复对应草稿。引用只在主动发送时转换为普通引用文本；选择或添加引用不会发起模型请求。

已授权的文件引用标记显示文件名，可通过当前会话的文件链接打开；不可访问的路径只显示文件名。

图片预览中的“添加到对话”可将当前会话的图片添加到附件，保留已有文字和附件；添加后仍需主动发送。切换电脑、账号、应用、主机或会话后，旧预览不能向新的草稿添加图片。

Mermaid 图表继续支持预览、源码复制和全屏缩放。

---

# Reviews and quotes in replies

Android and HarmonyOS use native readers. Review directives below describe upstream formats. A client that lacks the corresponding action may display plain text. Codex Desktop, CLI, SSH and WSL connections, Claude and DSH retain the current chat's account and workspace scope.

Complete `::code-comment{…}` directives appear as review cards with priority, title, explanation, file and line numbers. Code examples and incomplete directives remain readable source. Review source can be copied.

Authorized file links offer **View code location** in a file tab. Files outside the chat's permitted workspace remain plain location text. Review cards do not grant additional file access.

`:codex-followup[…]` actions append their prompt to the editable draft, preserving existing text and quotes. Sending remains a separate action.

`codex://review` links retain their full target for copying or opening in Codex Desktop. Recognized GitHub pull requests also offer a web link. Desktop-only review state is not exposed as an arbitrary file.

Use **Quote selected text** when available. Adding a quote does not send it. Android saves supported quotes with the local draft for the original account and chat. Save important HarmonyOS input before leaving the view.

Authorized file citations display the filename and open through the current chat's file link. Inaccessible paths remain plain filenames.

**Add to conversation** in an image preview adds an image from the current chat to its attachments, preserving existing text and attachments. Sending remains a separate action. Changing the gateway, account, application, host or chat invalidates an old preview's add action.

Mermaid preview, source copying and full-screen zoom remain available.
