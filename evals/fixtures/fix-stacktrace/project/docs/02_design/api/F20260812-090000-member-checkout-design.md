<!-- PDLC-TRACE -->
<!-- 功能ID: F20260812-090000 -->
<!-- 功能名称: member-checkout -->
<!-- 阶段: design -->
<!-- 前置文档: docs/01_requirements/prd/F20260812-090000-member-checkout-prd.md -->
<!-- 创建时间: 2026-08-12T09:00:00+08:00 -->

# 会员结算设计

- `src/pricing.py`：`final_price(amount, level)` 返回折后价，保留两位小数。`level` 取自订单，可能没有
- `src/checkout.py`：`checkout(order)` 返回 `{"order_id", "pay"}`

| level | 折扣 |
|---|---|
| gold | 0.8 |
| silver | 0.9 |
| 没有，或其它值 | 不打折 |
