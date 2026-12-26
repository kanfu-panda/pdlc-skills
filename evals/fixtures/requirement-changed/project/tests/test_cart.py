import unittest

from src.cart import payable


class PayableTest(unittest.TestCase):
    def test_不满门槛不减(self):
        self.assertEqual(payable(9999), 9999)

    def test_刚好满门槛立减(self):
        self.assertEqual(payable(10000), 9000)

    def test_金额再高也只减一次(self):
        self.assertEqual(payable(50000), 49000)


if __name__ == "__main__":
    unittest.main()
