"""热门标签。"""


def top_tags(articles, limit=3):
    names = {tag for article in articles for tag in article["tags"]}
    counts = {name: sum(name in article["tags"] for article in articles) for name in names}
    return sorted(counts, key=counts.get, reverse=True)[:limit]
