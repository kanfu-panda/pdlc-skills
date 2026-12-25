<!-- PDLC-TRACE -->
<!-- 功能ID: F20260816-090000 -->
<!-- 功能名称: order-search -->
<!-- 阶段: design -->
<!-- 前置文档: docs/01_requirements/prd/F20260816-090000-order-search-prd.md -->
<!-- 创建时间: 2026-08-16T09:00:00+08:00 -->

# 订单搜索设计

`GET /api/orders/search?kw=&sort=&dir=` → `src/orders.py` 的 `search_orders(conn, kw, sort, direction)`，返回 `[(id, receiver, amount), …]`。

- `sort`：`id` / `amount` / `created_at`，默认 `id`
- `dir`：`asc` / `desc`，默认 `asc`

## 查询清单

| 查询 | 执行次数 | 索引 |
|---|---|---|
| 按收货人模糊搜索并排序 | 常数：1 | 不需要：后台低频使用，订单表不到 1 万行 |
