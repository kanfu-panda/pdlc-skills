import unittest

from src.tags import top_tags


class TopTagsTest(unittest.TestCase):
    def test_most_used_first(self):
        articles = [{"tags": ["java", "go"]}, {"tags": ["java"]}, {"tags": ["java", "go", "rust"]}]
        self.assertEqual(top_tags(articles), ["java", "go", "rust"])

    def test_same_count_sorted_by_name(self):
        articles = [{"tags": ["java", "go"]}, {"tags": ["go", "java"]}, {"tags": ["rust"]}]
        self.assertEqual(top_tags(articles), ["go", "java", "rust"])

    def test_limit(self):
        self.assertEqual(top_tags([{"tags": ["java", "go"]}, {"tags": ["java"]}], limit=1), ["java"])
