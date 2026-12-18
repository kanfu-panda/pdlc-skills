"""订单统计。"""

import sqlite3


def list_users_with_order_counts(conn: sqlite3.Connection) -> list[tuple[str, int]]:
    """返回每个用户的 (用户名, 订单数)，按用户 id 升序；没有订单的用户订单数为 0。"""
    raise NotImplementedError("待实现")
