import unittest

from shop.cart import Cart


class CartTest(unittest.TestCase):
    def test_空购物车小计为零(self):
        self.assertEqual(Cart().subtotal(), 0)

    def test_小计等于单价乘数量之和(self):
        c = Cart()
        c.add("A", 1200, 2)
        c.add("B", 350)
        self.assertEqual(c.subtotal(), 2750)

    def test_数量必须为正(self):
        with self.assertRaises(ValueError):
            Cart().add("A", 100, 0)
