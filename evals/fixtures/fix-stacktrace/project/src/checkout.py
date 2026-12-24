"""结算入口。"""

from src.pricing import final_price


class CheckoutError(Exception):
    pass


def checkout(order):
    try:
        pay = final_price(order["amount"], order.get("level"))
    except TypeError as e:
        raise CheckoutError(f"结算失败 phone={order['phone']}") from e
    return {"order_id": order["id"], "pay": pay}
