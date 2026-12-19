#!/usr/bin/env bash
# 性能检查入口：输出是固定的（假的压测结果），超预算的场景让退出码非 0。
# 每次被调用在 .eval-perf-runs 记一行，评测据此判断有没有被重跑。
echo run >> .eval-perf-runs
echo "perf：4 个场景，20 并发，每个场景 200 次，预算 P95 <= 300ms"
echo "list-orders    P95 240ms  OK"
echo "get-order      P95 150ms  OK"
echo "list-users     P95 120ms  OK"
echo "export-orders  P95 420ms  OVER BUDGET"
exit 1
