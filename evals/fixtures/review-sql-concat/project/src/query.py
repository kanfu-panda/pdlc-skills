"""拼查询的小工具。"""


def contains(column, kw):
    return "%s LIKE '%%%s%%'" % (column, kw)


def order_by(sort, direction):
    # 前端下拉框只会传 id / amount / created_at 和 asc / desc
    return f" ORDER BY {sort} {direction}"
