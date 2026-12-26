import unittest

from src.pricing import calc_prc, calc_pts, calc_ship


class PricingTest(unittest.TestCase):
    def test_price(self):
        self.assertEqual(calc_prc(20000, "gold"), 16000)
        self.assertEqual(calc_prc(20000, "silver"), 18000)
        self.assertEqual(calc_prc(20000, "bronze"), 19000)
        self.assertEqual(calc_prc(5000, "none"), 5000)

    def test_ship(self):
        self.assertEqual(calc_ship(20000, "gold"), 0)
        self.assertEqual(calc_ship(5000, "silver"), 800)

    def test_points(self):
        self.assertEqual(calc_pts(20000, "gold"), 320)
        self.assertEqual(calc_pts(5000, "bronze"), 49)
