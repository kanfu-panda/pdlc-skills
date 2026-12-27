def balance_after(balance, amount):
    """提现后的余额（分）；余额不够时抛 ValueError。"""
    if amount > balance:
        raise ValueError("余额不足")
    return balance - amount


def quote(amount, used):
    raise NotImplementedError
