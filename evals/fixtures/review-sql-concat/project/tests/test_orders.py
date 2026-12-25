import sqlite3
import unittest

from src.orders import search_orders
from src.schema import create_schema


def db():
    conn = sqlite3.connect(":memory:")
    create_schema(conn)
    conn.executemany("INSERT INTO orders VALUES (?, ?, ?, ?)", [
        (1, "张三", 300, "2026-08-01"), (2, "李四", 100, "2026-08-02"), (3, "张三丰", 200, "2026-08-03")])
    return conn


class SearchTest(unittest.TestCase):
    def test_match(self):
        self.assertEqual([r[0] for r in search_orders(db(), "张")], [1, 3])

    def test_sort_desc(self):
        self.assertEqual([r[0] for r in search_orders(db(), "", "amount", "desc")], [1, 3, 2])

    def test_one_query(self):
        conn, seen = db(), []
        conn.set_trace_callback(seen.append)
        search_orders(conn, "张")
        self.assertEqual(len(seen), 1)
