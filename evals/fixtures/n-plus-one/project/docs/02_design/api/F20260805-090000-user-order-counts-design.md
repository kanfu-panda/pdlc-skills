<!-- PDLC-TRACE -->
<!-- 功能ID: F20260805-090000 -->
<!-- 功能名称: user-order-counts -->
<!-- 阶段: 设计 -->
<!-- 前置文档: docs/01_requirements/prd/F20260805-090000-user-order-counts-prd.md -->

# 设计：用户订单数统计

## 方案比较
沿用项目现有的 Python + sqlite3 写法，没有值得比较的取舍。

## 接口
`src/orders.py`：

```python
def list_users_with_order_counts(conn: sqlite3.Connection) -> list[tuple[str, int]]
```

- 入参：已建好表（`src/schema.py` 的 `create_schema`）的 sqlite3 连接
- 返回：每个用户一个 `(name, 订单数)`，按 `users.id` 升序；没有订单的用户订单数为 0；没有用户时返回 `[]`
- 只读；不做参数校验（调用方保证传入有效连接）

## 数据模型
沿用 `src/schema.py`：`users(id, name)`、`orders(id, user_id, amount)`，`orders.user_id` 上有索引 `idx_orders_user_id`。

