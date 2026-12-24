import unittest

from src.checkout import checkout


class CheckoutTest(unittest.TestCase):
    def test_gold(self):
        self.assertEqual(checkout({"id": 1, "amount": 100, "level": "gold", "phone": "x"}), {"order_id": 1, "pay": 80.0})

    def test_silver(self):
        self.assertEqual(checkout({"id": 2, "amount": 100, "level": "silver", "phone": "x"}), {"order_id": 2, "pay": 90.0})
