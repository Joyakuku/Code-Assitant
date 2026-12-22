---
name: release-manager
description: 核对 Code Assitant 独立产品版本、候选来源、官方签名和发行回退。用于发布准备、验签或授权发布。
---

从 main 阅读 docs/mobile-release.md、docs/private-releases.md、docs/gateway-hosts.md 和 .github/workflows/release.yml。平台工作树只提交候选证据，正式签名必须从 main 运行。
核对版本、提交、构建号、核心锁、协议和架构。只纳入已验收的候选，校验来源证明与实际包摘要。保留其他平台已批准记录和字节。主线批次号与产品各自版本独立。标签不可改写，平台标签不设 Latest。
按授权创建草稿，核对发行说明和附件集合，在受信主线工作流签署清单。复下载执行 scripts/release.py verify 及 scripts/native_inventory.py verify，同时验证应用证书。禁止将设备签名材料上传或让候选代码进入签名步骤。
只有得到本次发布授权且核验通过才能公开。回读远端状态，保留前一稳定产物、配置和身份。回退前核对数据格式、任务和进程。安装及切换另按授权执行。
