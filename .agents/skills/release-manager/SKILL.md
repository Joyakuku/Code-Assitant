---
name: release-manager
description: 核对 Code Assitant 独立产品版本、候选来源、官方签名和发行回退。用于发布准备、验签或授权发布。
---

从 main 核对 docs/mobile-release.md、docs/private-releases.md、docs/gateway-hosts.md 和 .github/workflows/release.yml。先确认本轮授权的产品和公开范围，安装或切换在单独授权后执行。

1. 对比远端稳定版与候选提交。逐端核对构建号、包名、证书、ABI、协议和核心锁。主线批次号独立。Android 原公开版与新正式版不能跨包名覆盖，发行说明应标明迁移路径。鸿蒙只公开未签名发行 HAP。
2. 本机网关只从干净宿主提交与锁定核心组装。核对来源证明与实际文件，未更新端先验上一批签名再复用原件。Windows 便携包与同号主线配对，摘要纳入签名说明。平台工作流没有清单签名权限。
3. 核对提交和不可改写的轻量标签。按授权创建草稿。用远端实际正文和 SHA256SUMS 核对库存，签名仅走受信 main 工作流。签名环境不执行候选代码，不上传签名材料。
4. 复下载至空目录，运行 scripts/release.py verify 和 scripts/native_inventory.py verify。核对各产品页及同名文件，先公开平台页并显式禁用 Latest，再将主线设为 Latest。复查公开文件、两份签名与最新指向。写入结果不明时先回读。
5. 核验不符时保留草稿。已经公开的文件和标签不替换。保留前一稳定版、配置与身份，回退前核对数据格式、任务和进程。
