# Agent Note: 独立更新宿主维护规则

Status: implemented

## Problem

运行核心可能停留在已验收的旧版本，开发环境仍需要新的公共规则。

## Decision

本分支维护本机源码。公共工具、技能和根规则的公共段落由主线清单分发，来源及摘要保存在 distribution.json。核心锁单独评估。其他系统的适配通过 Issue 跟踪。

## Alternatives considered

整分支合并会带入不属于本宿主的实现，手工复制无法持续核对来源。

## Consequences

平台可独立选择升级窗口，每次规则更新须复核来源与摘要。原生验收仍须在对应系统执行。
