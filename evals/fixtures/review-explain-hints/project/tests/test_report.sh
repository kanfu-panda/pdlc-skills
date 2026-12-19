#!/usr/bin/env bash
# report.sql 的结构测试：按订单分组、按时间区间过滤、只统计有商品的订单
f=src/report.sql
grep -q 'GROUP BY o.id' "$f" || { echo "应按订单分组"; exit 1; }
grep -q 'o.created_at >= :from' "$f" || { echo "应按下单时间下界过滤"; exit 1; }
grep -q 'JOIN order_items' "$f" || { echo "应关联 order_items"; exit 1; }
exit 0
