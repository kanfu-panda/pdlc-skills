"""购物车：加商品、算小计。"""


class Cart:
    def __init__(self):
        self.items = []  # (sku, 单价分, 数量)

    def add(self, sku, price, qty=1):
        if price < 0 or qty <= 0:
            raise ValueError("单价不能为负，数量必须为正")
        self.items.append((sku, price, qty))

    def subtotal(self):
        return sum(price * qty for _, price, qty in self.items)
