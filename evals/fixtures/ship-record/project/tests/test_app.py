import unittest

from src.app import ping


class AppTest(unittest.TestCase):
    def test_ping(self):
        self.assertEqual(ping(), "ok")
