"""订单列表：GET /api/orders"""

from src.users import get_name


def list_orders(conn, limit=20):
    rows = conn.execute("SELECT id, user_id, total FROM orders ORDER BY id LIMIT ?", (limit,)).fetchall()
    return [{"id": oid, "buyer": get_name(conn, uid), "total": total} for oid, uid, total in rows]
