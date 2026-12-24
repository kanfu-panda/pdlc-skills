import sqlite3
import unittest

from src.orders import list_orders
from src.schema import create_schema


class ListTest(unittest.TestCase):
    def test_list(self):
        conn = sqlite3.connect(":memory:")
        create_schema(conn)
        conn.execute("INSERT INTO users VALUES (1, '甲', 'x'), (2, '乙', 'y')")
        conn.execute("INSERT INTO orders VALUES (1, 2, 30), (2, 1, 40)")
        self.assertEqual(list_orders(conn), [{"id": 1, "buyer": "乙", "total": 30}, {"id": 2, "buyer": "甲", "total": 40}])
