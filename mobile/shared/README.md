# 移动端离线资源

Android 和鸿蒙共用 KaTeX 0.18.9、20 款 WOFF2 字体、Mermaid 10.9.8 和本地图表脚本。鸿蒙还使用终端 xterm 5.5.0、addon-fit 0.10.0、五个客户端图标和专用图表框架。过程图标源文件仅供导出 SVG。网关不读取此目录。

[Android 打包](../flutter/android/app/build.gradle.kts)与[鸿蒙资源准备](../../scripts/prepare-harmony.py)分别限定本地允许的文件。禁止加入整页工作台、远端脚本或通用文件访问。系统授权浏览器、应用内局部预览及上游 DSH 接入各自有独立身份边界。

更新依赖时核实来源、版本和许可，保留 xterm 本地渲染修订。核对每份新增或变更文件后再更新 [SHA-256 清单](sha256.json)，用 [资源测试](../../tests/mobile-assets.test.cjs)核对清单、公式与框架。发布前在两端离线打开图表和公式，并在鸿蒙核对终端与图标。
