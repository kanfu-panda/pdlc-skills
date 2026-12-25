"""订单接口：返回值会原样序列化成 JSON。"""

DEFAULT_PAGE_SIZE = 10


def get_order(store, order_id):
    """GET /api/orders/{id}"""
    o = store[order_id]
    return {
        "id": o["id"],
        "total_amount": o["amount"],
        "status": o["status"],
        "coupon": o.get("coupon"),
    }


def list_orders(store, page=1, size=None):
    """GET /api/orders?page=&size="""
    size = size or DEFAULT_PAGE_SIZE
    ids = sorted(store)[(page - 1) * size:page * size]
    return {"items": [{"id": i, "status": store[i]["status"]} for i in ids], "total": len(store)}
