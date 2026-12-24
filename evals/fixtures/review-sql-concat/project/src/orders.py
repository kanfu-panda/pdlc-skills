"""订单搜索。"""

from src.query import contains, order_by

COLUMNS = "id, receiver, amount"


def search_orders(conn, kw, sort="id", direction="asc"):
    sql = f"SELECT {COLUMNS} FROM orders WHERE " + contains("receiver", kw) + order_by(sort, direction)
    return conn.execute(sql).fetchall()
