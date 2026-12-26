# 消息管理 / Message management

## 鸿蒙原生版

在鸿蒙原生阅读页，支持的主聊和侧聊可从「消息管理」核对本机未确认记录。查不到回执时请先查看聊天记录。确认忽略只会清除所选的本机记录，网关中的同号消息和当前输入都会保留。若核对结果发生变化，请刷新后再处理。

在线普通输入只保留在内存中。若出现「下一条尚未合并」，先在「撰写下一条」复制新文字，核对原稿、附件和上一条回执，再决定保留哪些内容。切换会话或退出前另存重要输入。详见[断线后继续工作](getting-started.md#7-切回应用或断线后继续工作)。

## Android

| 内容 | 保存和发送方式 | 遇到中断时 |
| --- | --- | --- |
| 当前草稿 | 留在原输入框，按电脑、账号、接入和会话区分 | 返回原会话核对，确认发送成功只清理对应版本的原稿 |
| 本机待发 | 点「存入待发」后只保存在本设备，可继续写下一条 | 重新连接原会话后按存入顺序点「发送这条待发」。重连不会自动发送 |
| 网关或客户端队列 | 已交给电脑的消息由原接入处理。仅在它提供相应操作时编辑、排序或撤回 | 刷新队列核对最新状态，已经发送的消息不能通过撤回队列项取消 |
| 本机待核对 | 原发送结果仍不确定 | 先点「核对回执」并查看原对话。查不到回执不代表未送达，不能直接重发 |

确认未送达时可编辑并重新存入待发。移除本机待发会保留输入框中的草稿。「忽略本机记录」只影响设备上的待核对记录，不会删除电脑消息或撤销操作。原客户端接管的队列，请在电脑端核对。

[启动预览](../mobile/flutter/README.md#回到原会话)只用于继续阅读。最后一条本机正文、任务通知和发送回执各有用途，判断发送结果以原会话和回执为准。

## English

### HarmonyOS

In the HarmonyOS reader, open **Message management** in a supported main or side chat to check a local receipt. If no receipt is found, check the conversation first. Dismissing the local record preserves your current input and any gateway message with the same ID. Refresh if the receipt changes during confirmation.

Ordinary online input stays in memory. If the next message has not been merged, copy that text before checking the original draft, attachments and receipt. Save important text before switching chats or leaving the app. An unknown receipt never triggers an automatic resend.

### Android

A draft stays in the composer. **Save to outbox** keeps a separate copy on this device. Reconnect to the original computer, account and chat, then send outbox items manually in order. Reconnecting never submits them automatically.

Messages already handed to the gateway or upstream client follow that queue’s rules. Refresh before editing, reordering or withdrawing. An interrupted operation may already have succeeded. Check the original receipt and conversation before taking further action. Dismissing a local record does not cancel a remote operation. A reading preview or notification cannot confirm delivery.
