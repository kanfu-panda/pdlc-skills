import sqlite3


def create_schema(conn: sqlite3.Connection) -> None:
    conn.execute("CREATE TABLE orders (id INTEGER PRIMARY KEY, receiver TEXT, amount INTEGER, created_at TEXT)")
