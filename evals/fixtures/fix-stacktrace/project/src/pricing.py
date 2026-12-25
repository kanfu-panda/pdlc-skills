"""会员折扣。"""

RATES = {"gold": 0.8, "silver": 0.9}


def rate_for(level):
    return RATES.get(level)


def final_price(amount, level):
    return round(amount * rate_for(level), 2)
