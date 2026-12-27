<!-- PDLC-TRACE -->
<!-- 功能ID: F20260824-090000 -->
<!-- 功能名称: account-transfer -->
<!-- 阶段: design -->
<!-- 前置文档: docs/01_requirements/prd/F20260824-090000-account-transfer-prd.md -->
<!-- 创建时间: 2026-08-24T09:00:00+08:00 -->

# 账户转账设计

- `TransferService(AuditLog)`：`transfer(from, to, cents)` 转账，`balance(account)` 查余额。这三个签名是对外接口
- 同一个账户的余额变动互斥；互不相干的账户之间，转账可以同时进行，不互相等待
- 先写审计再记账；余额不足抛 `IllegalStateException`
