# Agent Note: 鸿蒙 API 21 构建保留减少动画偏好和键盘操作

Status: implemented

## Problem

用工程声明的 [API 21](../../../../mobile/harmony/build-profile.json5) 编译时，ArkTS 找不到减少动画的同步查询方法和键盘点击枚举。运行时版本判断无法消除编译错误。只跑阅读回放测试也发现不了 SDK 声明缺失。

## Decision

[消息入场](../../../../mobile/harmony/entry/src/main/ets/pages/MessageArrival.ets)保留原来的版本判断。API 23 及以上调用[偏好读取函数](../../../../mobile/harmony/entry/src/main/ets/pages/MotionPreference.ts)。该函数在 TypeScript 中读取可选方法，避免把 ArkTS 命名空间当作对象。方法缺失或查询抛错时按减少动画处理。

[串流控制](../../../../mobile/harmony/entry/src/main/ets/pages/WindowPanel.ets)在触控板模式下将鼠标与触屏点击留给触控板，给键盘和辅助操作保留打开控制面板的入口。面板已打开或正在确认时忽略重复操作。

## Alternatives considered

- 在 ArkTS 中直接做可选方法判断可以少一个文件，但 API 21 编译器拒绝把系统命名空间转成接口实例。
- 删除减少动画查询和键盘点击判断可以通过低版本编译，却会让新版设备忽略用户偏好，或让键盘用户失去控制入口。

## Consequences

最低和目标 SDK 继续使用 API 21。新增的[交互测试](../../../../tests/harmony-live-reading.test.cjs)分别模拟低版本、偏好开启与关闭、读取失败和不同输入来源。发布构建还要用项目声明的 SDK 编译整个 HAP。真机的系统偏好和输入事件分发需要单独验证。
