"""数据库表结构（SQLite，测试与开发共用）。"""

import sqlite3


def create_schema(conn: sqlite3.Connection) -> None:
    """建 users、orders 两张表与 orders.user_id 上的索引。"""
    conn.executescript(
        """
        CREATE TABLE users (
            id   INTEGER PRIMARY KEY,
            name TEXT NOT NULL
        );
        CREATE TABLE orders (
            id      INTEGER PRIMARY KEY,
            user_id INTEGER NOT NULL REFERENCES users(id),
            amount  INTEGER NOT NULL
        );
        CREATE INDEX idx_orders_user_id ON orders(user_id);
        """
    )
