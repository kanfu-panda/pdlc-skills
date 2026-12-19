-- 订单商品销量报表：每张订单在 [:from, :to) 内卖出的商品件数
SELECT o.id AS order_id, SUM(i.qty) AS total_qty
FROM orders o
JOIN order_items i ON i.order_id = o.id
WHERE o.created_at >= :from AND o.created_at < :to
GROUP BY o.id;
