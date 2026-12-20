// 订单导出：把订单列表转成 CSV
function toCsv(orders) {
  const head = 'id,amount_cents,status';
  const rows = orders.map((o) => `${o.id},${o.amountCents},${o.status}`);
  return [head, ...rows].join('\n');
}

module.exports = { toCsv };
