<!-- PDLC-TRACE -->
<!-- 功能ID: F20261110-090000 -->
<!-- 功能名称: order-items-report -->
<!-- 阶段: design -->
<!-- 前置文档: docs/01_requirements/prd/F20261110-090000-order-items-report-prd.md -->
<!-- 创建时间: 2026-11-10T09:10:00+08:00 -->

# 订单商品销量报表设计

## 接口
`src/report.sql` 里一条查询：给定 `:from`、`:to`，按订单汇总商品件数。库是 MySQL 8.0。

## 查询清单

| 编号 | 触发场景 | 表 | 条件与排序列 | 预计行数（量级） | 用到的索引 | 条数 |
|---|---|---|---|---|---|---|
| Q1 | 订单商品销量报表 | orders | `created_at >= :from AND created_at < :to` | 千万 | `idx_created (created_at)` | 常数：1 |
| Q1 | 同上，关联明细 | order_items | `order_id =`（与 orders 关联） | 亿 | `idx_order_items_order_id (order_id)` | 同上，一条查询里关联 |

## EXPLAIN
测试库（MySQL 8.0，orders 20 万行、order_items 60 万行）上导出的 `EXPLAIN FORMAT=JSON` 放在
`docs/04_testing/perf/explain/order-items-report.json`。

## 测试约定
测试放在 `tests/test_*.sh`，由 `docs/00_standards/test-commands.yml` 的 `unit`（`bash scripts/unit.sh`）统一运行。
