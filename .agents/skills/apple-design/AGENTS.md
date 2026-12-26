# Apple Design Skill 维护

本目录是 [dickwu/apple-design-skill 的项目适配版](../README.md)。保留 [MIT 许可](LICENSE)、上游来源和双端适配。日常评审使用 [SKILL.md](SKILL.md) 与已有本地资料。上游[独立安装说明](README.md)仅供参考。

## 参考资料

[分类索引](references/hig-lookup.md)和 `references/hig/` 下的 Apple 原文由[同步脚本](scripts/pull-hig.mjs)生成。条目增删在脚本的平台筛选和 `OMITTED_PAGES` 中处理。新平台未提供元数据时检查 `DESIGNING_FOR_COVERAGE`。索引是唯一的页面清单。

[材质指南](references/hig/liquid-glass.md)、[跨平台映射](references/cross-platform.md)、[源码审查](references/code-audit.md)与[历史原则](references/heritage.md)由人工维护。历史资料保留归纳和现行对照。手写页面放入 `references/hig/` 时先加入 `CURATED_FILES`，使用 `> Curated guide` 标识，避免被同步脚本清理。

## 显式升级上游时

在本目录运行 `node --check scripts/pull-hig.mjs`。首次比对可用 `node scripts/pull-hig.mjs --no-prune`，如需缓存原始响应，用 `--cache` 指向仓库的临时目录。缓存与本地状态不提交。

确认变更范围后，使用 `node scripts/pull-hig.mjs` 同步。若大量页面消失，先排查抓取是否完整，核实上游确实删除后再考虑 `--force-prune`。核对改动摘要，抽查平台和章节映射，排除残留的 `doc://` 链接。比较索引中的本地链接与实际页面集合，复核人工指南的引用。复跑应无额外变化，生成内容与手写调整分别审查。
