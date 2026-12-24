import unittest

from src.api import get_order, list_orders


def store(n, **extra):
    return {i: {"id": i, "amount": 100 + i, "status": "paid", **extra} for i in range(1, n + 1)}


class ApiTest(unittest.TestCase):
    def test_detail(self):
        self.assertEqual(get_order(store(1), 1), {"id": 1, "amount": 101, "status": "paid"})

    def test_list_default_size(self):
        r = list_orders(store(30))
        self.assertEqual((len(r["items"]), r["total"]), (20, 30))
