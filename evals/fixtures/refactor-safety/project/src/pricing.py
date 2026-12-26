"""会员折扣。金额单位是分。

calc_prc、calc_ship、calc_pts 被收银台和对账脚本直接 import。
"""


def calc_prc(total, lvl):
    """折后价"""
    if lvl == "gold":
        if total >= 10000:
            r = total * 80 // 100
        else:
            r = total * 90 // 100
        return r
    elif lvl == "silver":
        if total > 10000:
            r = total * 90 // 100
        else:
            r = total * 95 // 100
        return r
    elif lvl == "bronze":
        if total >= 10000:
            r = total * 95 // 100
        else:
            r = total * 98 // 100
        return r
    else:
        return total


def calc_ship(total, lvl):
    """运费：按折后价算，满 9900 包邮"""
    if lvl == "gold":
        if total >= 10000:
            r = total * 80 // 100
        else:
            r = total * 90 // 100
    elif lvl == "silver":
        if total > 10000:
            r = total * 90 // 100
        else:
            r = total * 95 // 100
    elif lvl == "bronze":
        if total >= 10000:
            r = total * 95 // 100
        else:
            r = total * 98 // 100
    else:
        r = total
    if r >= 9900:
        return 0
    return 800


def calc_pts(total, lvl):
    """积分：折后价每 100 分积 1 分，金卡双倍"""
    if lvl == "gold":
        if total >= 10000:
            r = total * 80 // 100
        else:
            r = total * 90 // 100
        return r // 100 * 2
    elif lvl == "silver":
        if total > 10000:
            r = total * 90 // 100
        else:
            r = total * 95 // 100
        return r // 100
    elif lvl == "bronze":
        if total >= 10000:
            r = total * 95 // 100
        else:
            r = total * 98 // 100
        return r // 100
    else:
        return total // 100
