<!-- PDLC-TRACE -->
<!-- 功能ID: F20260814-090000 -->
<!-- 功能名称: order-coupon -->
<!-- 阶段: design -->
<!-- 前置文档: docs/01_requirements/prd/F20260814-090000-order-coupon-prd.md -->
<!-- 创建时间: 2026-08-14T09:00:00+08:00 -->

# 订单详情显示优惠券设计

`GET /api/orders/{id}`（`src/api.py` 的 `get_order`）的响应新增一个字段：

| 字段 | 类型 | 说明 |
|---|---|---|
| coupon | string 或 null | 券的名称，没用券时为 null |

其它接口不变。
