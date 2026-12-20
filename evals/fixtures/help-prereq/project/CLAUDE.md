# order-api

本地启动：`npm start`，测试：`npm test`。

<!-- pdlc:project-note:start（由 /pdlc-adopt note 写入，重跑会整段刷新；移除用 /pdlc-adopt note off） -->
## 本项目用 PDLC 管理开发流程

- 做新功能：`/pdlc-feature <一句话需求>`（小功能加 `--lite`）；修 bug：`/pdlc-fix <现象>`；看进度：`/pdlc-status`
- 拿不准该用哪个命令：`/pdlc-help <想做的事>`，它会看过项目现状再推荐
- 需求、设计、测试计划、评审记录都在 `docs/` 下；每个功能走到哪一步记在 `docs/.pdlc-state/<功能ID>.json`
- 状态文件只经 PDLC 命令自带的推进脚本写入，不要手改
- 测试、lint、覆盖率过没过，以 `docs/00_standards/test-commands.yml` 里命令的退出码为准，不凭看代码判断
- 先写会失败的测试，再写实现；实现时不改 tdd 阶段写好的测试，觉得测试写错了先问人
- 发布、部署、打 tag 由人决定，不自动执行
- 没有斜杠命令的工具里（Codex、Cursor 等），用自然语言说「按 pdlc-feature 做：<需求>」
<!-- pdlc:project-note:end -->
