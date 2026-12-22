# Agent Note: 隔离跨平台控制台测试依赖

Status: implemented

## Problem

锁定的控制台测试在非 Windows 系统也会解析 Windows 命令行模块。宿主交付目录按平台裁剪，无法提供此依赖。

## Decision

仅控制台用例在组装树的临时副本运行，额外模块只从同一锁定提交取出。启动和退出测试仍使用实际裁剪树。该分支原无其他测试决策，主线平台边界不变。

## Alternatives considered

把这些模块加入安装包会破坏按平台裁剪的约束。跳过测试又失去网络诊断覆盖。

## Consequences

测试需要一次临时复制。测试完成后删除副本，原安装目录及清单不变。
