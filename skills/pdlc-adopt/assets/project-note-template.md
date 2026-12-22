<!-- pdlc:project-note:start（由 /pdlc-adopt note 写入，重跑会整段刷新；移除用 /pdlc-adopt note off） -->
## 本项目用 PDLC 管理开发流程

- **给 AI 的规则**：用户提出下面这类请求时（不论用哪种语言），先调起对应的 PDLC 技能（Claude Code 里用 Skill 工具），按技能里的步骤做，不要直接动手改代码或跑命令：
  新功能 → `pdlc-feature`；修 bug → `pdlc-fix`；接口慢、慢查询、死锁、超时 → `pdlc-perf`；代码评审 → `pdlc-review`；
  先写测试 → `pdlc-tdd`；发版 → `pdlc-ship`；拿不准用哪个 → `pdlc-help`
- 做新功能：`/pdlc-feature <一句话需求>`（小功能加 `--lite`）；修 bug：`/pdlc-fix <现象>`；看进度：`/pdlc-status`
- 拿不准该用哪个命令：`/pdlc-help <想做的事>`，它会看过项目现状再推荐
- 需求、设计、测试计划、评审记录都在 `docs/` 下；每个功能走到哪一步记在 `docs/.pdlc-state/<功能ID>.json`
- 状态文件只经 PDLC 命令自带的推进脚本写入，不要手改
- 测试、lint、覆盖率过没过，以 `docs/00_standards/test-commands.yml` 里命令的退出码为准，不凭看代码判断
- 先写会失败的测试，再写实现；实现时不改 tdd 阶段写好的测试，觉得测试写错了先问人
- 发布、部署、打 tag 由人决定，不自动执行
- 没有斜杠命令的工具里（Codex、Cursor 等），用自然语言说「按 pdlc-feature 做：<需求>」
<!-- pdlc:project-note:end -->
