// 账单金额一律用分（整数）计算
function total(items) {
  return items.reduce((sum, it) => sum + it.priceCents * it.qty, 0);
}

module.exports = { total };
