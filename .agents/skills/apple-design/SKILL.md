---
name: apple-design
description: 评审和改进鸿蒙 ArkUI、Android Flutter、Apple 平台及跨平台界面。适用于对照交互 Demo、截图、设计稿或源码检查可读性、触控、布局、动效和操作流程。
---

# 界面评审与改进

以用户确认的设计及后续修订为准。先确定要完成的操作、目标设备和界面状态。对照入口、操作、反馈与返回，定位实际差异。保留原有能力和必要的平台差异。

## Code Assitant 双端

按[项目适配说明](../README.md)和[前端维护规范](../../../docs/frontend-maintenance.md)检查。鸿蒙实现见 [ArkUI 入口](../../../docs/architecture/harmony-arkts-visual-handoff.md)。对照当前交互稿时，先找[对应场景](../../../docs/architecture/mobile-ui-scenarios.md)，再核对源码与实际界面。旧验收只代表当时的版本。

以下尺寸用于样例对照，实际空间以扣除安全区后的可用宽度为准。

- Android 手机按单手操作检查。以 360 dp 为例，正文左右各 16 dp，常用图标约 22 dp。确认加号、模型与发送或停止能同排，完全访问、待审批等状态清晰可辨。
- 鸿蒙以 8.8 英寸 MatePad Mini 竖屏为主。以约 674 vp 主聊为例，正文左右各 40 vp、字号 17 fp、行高 28 fp、常用图标 20 fp。另查分屏跨过 600 vp、长标题、大字号、横滚代码与键盘弹出时的阅读位置。
- 分开量图形和触控区。常用操作至少 48 × 48 dp 或 48 × 48 vp，验证边缘可点、相邻目标不重叠。用深浅色和长中文标签核对同一布局。
- 读一轮接近真实结构的样例。阶段说明应连贯，命令按组点开，异常和审批可发现。回看、流式追加和短断流后，按[无感验收](../../../tests/README.md#后台恢复无感验收)比较同一行、编辑器、草稿和选区。区分本地可读与在线可写。

## 选择参考

从 [HIG 分类与摘要](references/hig-lookup.md) 查找当前界面涉及的条目。Android 和鸿蒙采用本平台控件、单位与导航习惯。

- 通用评审关注[无障碍](references/hig/accessibility.md)、[布局](references/hig/layout.md)、[字体](references/hig/typography.md)和[颜色](references/hig/color.md)。检查读屏名称与顺序、焦点、系统字号、对比度和非颜色提示。涉及转场时核对[动效](references/hig/motion.md)、中断和减少动态效果。
- Apple 平台按 [iOS](references/hig/designing-for-ios.md)、[iPadOS](references/hig/designing-for-ipados.md) 或 [macOS](references/hig/designing-for-macos.md) 检查导航、窗口、键盘及指针交互。跨框架实现按需查[术语与控件映射](references/cross-platform.md)。
- 涉及 Apple Pay、Liquid Glass 或双屏适配时查[源码审查](references/code-audit.md)和[材质指南](references/hig/liquid-glass.md)。需要解释规范取舍时，以[现行原则](references/hig/design-principles.md)为准，[历史原则](references/heritage.md)仅补充背景。

## 输出与复核

优先报告阻断操作、丢失上下文或影响无障碍的问题，再说明层级、间距、文案和反馈的改进。给出触发方式、位置、影响、具体改法和复测结果。引用已核对的文件、章节或代码行，标清项目要求与设计建议。

截图可用于比较布局和文案。精确对比度使用实际颜色值，触控区取控件边界。明确区分源码检查、模拟帧和真机结果。实施改进时复用现有组件，复查修改前后的同一场景，检查返回、取消及异常分支。

[上游来源与固定版本](../README.md) · [MIT 许可](LICENSE) · [参考资料维护](AGENTS.md)
