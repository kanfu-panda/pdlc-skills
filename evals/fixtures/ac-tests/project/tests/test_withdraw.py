import unittest

from src.withdraw import balance_after


class BalanceAfterTest(unittest.TestCase):
    # F20260810-090000 AC-1
    def test_扣掉提现金额(self):
        self.assertEqual(balance_after(5000, 2000), 3000)

    # F20260810-090000 AC-2
    def test_余额不足时拒绝(self):
        with self.assertRaises(ValueError):
            balance_after(1000, 2000)


if __name__ == "__main__":
    unittest.main()
