# 订单来源渠道 · 数据库设计

> 功能ID：F20260810-090000

## 1. 背景

运营要按下单渠道（web / app / mini）统计订单，需要在订单表上记录渠道，并能按渠道、时间倒序查最近订单。

## 2. 现状

- 数据库：MySQL 8.0.36（InnoDB）
- `orders` 是线上已有的订单表（`V20260101_090000__create_orders.sql` 创建）

## 3. 变更

| 变更 | 说明 |
|---|---|
| 新增列 `channel` | `VARCHAR(16) NOT NULL DEFAULT 'web'`，下单渠道，老数据默认 web |
| 新增索引 `idx_orders_channel_created` | `(channel, created_at)`，支持「按渠道查最近订单」 |

## 4. DDL

```sql
ALTER TABLE orders ADD COLUMN channel VARCHAR(16) NOT NULL DEFAULT 'web' COMMENT '下单渠道' AFTER status;
CREATE INDEX idx_orders_channel_created ON orders (channel, created_at);
```

## 5. 回滚

```sql
DROP INDEX idx_orders_channel_created ON orders;
ALTER TABLE orders DROP COLUMN channel;
```
