# -*- coding: utf-8 -*-
"""
验证「买入上限 = 可用余额，负债只能手动借款产生」的规则。
本脚本是 TradingService 修改后逻辑的等价移植，用于回归自测，不参与构建。
"""

LIMIT_TOLERANCE = 0.95


class Trading:
    def __init__(self, init_cash, fee_rate, max_loan_mult, max_debt_mult, loan_allowed=True):
        self.cash = init_cash
        self.init_cash = init_cash
        self.fee_rate = fee_rate
        self.max_loan_mult = max_loan_mult
        self.max_debt_mult = max_debt_mult
        self.loan_allowed = loan_allowed
        self.shares = 0
        self.cost = 0.0
        self.loan_principal = 0.0
        self.leverage_principal = 0.0
        self.interest = 0.0
        self.day_rate = 0.08 / 250

    @property
    def debt(self):
        return self.loan_principal + self.leverage_principal + self.interest

    @property
    def loan_available(self):
        if not self.loan_allowed:
            return 0.0
        by_quota = self.init_cash * self.max_loan_mult - self.loan_principal
        by_debt = self.init_cash * self.max_debt_mult - self.debt
        return max(0.0, min(by_quota, by_debt))

    def buy(self, price, qty, leverage=1):
        if qty <= 0:
            return False, "数量必须大于 0"
        amount = price * qty
        fee = amount * self.fee_rate
        # 改后逻辑：纯粹现金校验，不再有配资分支
        if self.cash < amount + fee:
            return False, f"现金不足：本单需 {round(amount + fee)}，可用 {round(self.cash)}"
        self.cash -= amount + fee
        self.cost += amount
        self.shares += qty
        return True, "ok"

    def sell(self, price, qty):
        if qty <= 0:
            return False, "数量必须大于 0"
        if qty > self.shares:
            return False, "持仓不足"
        amount = price * qty
        fee = amount * self.fee_rate
        open_qty = max(0, qty - self.shares)
        if open_qty > 0:
            if self.cash < price * open_qty + fee:
                return False, "做空保证金不足"
        self.cash += amount - fee
        self.cost -= (self.cost / self.shares) * qty if self.shares else 0
        self.shares -= qty
        if self.shares == 0:
            self.cost = 0.0
        return True, "ok"

    def borrow(self, amount):
        if not self.loan_allowed:
            return False, "本档不开放借款"
        if amount > self.loan_available:
            return False, f"超出可借额度（剩余 {round(self.loan_available)}）"
        self.cash += amount
        self.loan_principal += amount
        return True, "ok"

    def repay(self, amount):
        if self.debt <= 0:
            return False, "当前没有贷款"
        actual = min(amount, self.debt)
        if actual > self.cash:
            return False, "现金不足"
        self.cash -= actual
        remain = actual
        pay = min(remain, self.interest)
        self.interest -= pay
        remain -= pay
        pay = min(remain, self.leverage_principal)
        self.leverage_principal -= pay
        remain -= pay
        pay = min(remain, self.loan_principal)
        self.loan_principal -= pay
        return True, "ok"

    def new_day(self, n=1):
        for _ in range(n):
            base = self.loan_principal + self.leverage_principal + self.interest
            if base > 0:
                self.interest += base * self.day_rate

    def net(self, price):
        return self.cash + self.shares * price - self.debt

    def max_buyable(self, price):
        per_share = price * (1 + self.fee_rate)
        return int(self.cash / per_share // 100) * 100


def show(tag, t, price):
    print(f"  {tag:<26} 现金 {t.cash:>12,.0f}  持仓 {t.shares:>6}  "
          f"负债 {t.debt:>11,.2f}  净资产 {t.net(price):>12,.0f}")


print("=" * 78)
print("用例 1：不借款，20 倍参数下单也不产生任何负债")
print("=" * 78)
t = Trading(init_cash=500000, fee_rate=0.0005, max_loan_mult=2, max_debt_mult=10)
price = 10.0
show("初始", t, price)
ok, msg = t.buy(price, 49900, leverage=20)  # 49900*10=49.9万 + 手续费，仍在现金内
print(f"  20倍参数买 49900 股 -> ok={ok}  {msg}")
show("成交后", t, price)
assert ok
assert t.debt == 0, "不该产生负债"
assert t.leverage_principal == 0
t.new_day(30)
print(f"  推进 30 个交易日后负债仍为 {t.debt:.2f}")
assert t.debt == 0

print()
print("=" * 78)
print("用例 2：超出可用余额直接拒单")
print("=" * 78)
t = Trading(init_cash=100000, fee_rate=0.0005, max_loan_mult=2, max_debt_mult=10)
ok, msg = t.buy(price, 12000)  # 名义 12 万 > 10 万
print(f"  买 12000 股(名义12万) -> ok={ok}  {msg}")
assert not ok, "应该拒单"
show("拒单后", t, price)

print()
print("=" * 78)
print("用例 3：借款只能手动，借来的钱可以用来买")
print("=" * 78)
t = Trading(init_cash=100000, fee_rate=0.0005, max_loan_mult=2, max_debt_mult=10)
print(f"  可借额度 {t.loan_available:,.0f}")
ok, msg = t.borrow(100000)
print(f"  手动借 10 万 -> ok={ok}")
show("借款后", t, price)
ok, msg = t.buy(price, 19000)
print(f"  买 19000 股(名义19万) -> ok={ok}  {msg}")
show("买入后", t, price)
t.new_day(10)
print(f"  10 天后利息累计 {t.interest:,.2f}（这部分负债是借款产生的，合理）")
assert t.interest > 0
assert t.leverage_principal == 0

print()
print("=" * 78)
print("用例 4：还款结清后负债归零，不再计息")
print("=" * 78)
ok, msg = t.sell(price, 19000)
print(f"  平仓 19000 股 -> ok={ok}")
show("平仓后", t, price)
owed = t.debt
ok, msg = t.repay(owed)
print(f"  全额还款 {owed:,.2f} -> ok={ok}")
t.new_day(50)
show("还款+50天后", t, price)
assert t.debt == 0, f"清债后不该再涨，实为 {t.debt}"

print()
print("=" * 78)
print("用例 5：困难档不开放借款，可借额度恒为 0")
print("=" * 78)
t = Trading(init_cash=200000, fee_rate=0.001, max_loan_mult=0, max_debt_mult=5, loan_allowed=False)
print(f"  可借额度 {t.loan_available:,.0f}")
ok, msg = t.borrow(1000)
print(f"  尝试借款 -> ok={ok}  {msg}")
assert not ok
ok, msg = t.buy(price, 19900)
print(f"  买 19900 股(名义19.9万) -> ok={ok}  {msg}")
assert ok and t.debt == 0

print()
print("=" * 78)
print("用例 6：maxBuyable 不再被杠杆放大")
print("=" * 78)
t = Trading(init_cash=100000, fee_rate=0.0005, max_loan_mult=2, max_debt_mult=10)
n = t.max_buyable(price)
print(f"  现金 10 万、价格 10 元 -> 最多可买 {n} 股（名义 {n*price:,.0f}）")
assert n * price <= 100000, "可买名义不得超过现金"

print()
print("全部用例通过：买入上限 = 可用余额，负债只来自手动借款。")
