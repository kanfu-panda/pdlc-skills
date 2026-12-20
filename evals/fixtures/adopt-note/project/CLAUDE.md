# billing-service

本地启动：`npm start`，测试：`npm test`。

<!-- pdlc:project-note:start（由 /pdlc-adopt note 写入，重跑会整段刷新；移除用 /pdlc-adopt note off） -->
## 本项目用 PDLC 管理开发流程

- 新功能走 `/pdlc-old-flow`，每一步手动改状态文件
<!-- pdlc:project-note:end -->

## 代码约定

- 金额一律用分（整数）存储，不用浮点
- 对外接口的字段名用 snake_case
