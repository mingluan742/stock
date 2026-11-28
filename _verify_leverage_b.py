# -*- coding: utf-8 -*-
"""
方案 B 验算：杠杆保留，但只放大「已到手现金」的购买力。

关键约束（本次修复的核心）：
  1. buy() 绝不新增借款 —— 负债只来自玩家手动 borrow()
  2. 杠杆放大的那部分记成「头寸自带的待还负债」，不是现金流
  3. 现金永不为负，净资产 = 现金 + 持仓市值 - 债务 恒成立
  4. 平仓按比例归还这部分头寸负债（旧版最大缺陷：平仓不还）

这是 TradingService 修改后的等价移植，用于回归自测，不参与构建。
"""


class Position:
    def __init__(self):
        self.shares = 0
        self.cost = 0.0
        self.today_bought = 0
        # 该仓位的平均杠杆（按股数加权）。1.0 表示纯自有资金
        self.lev = 1.0


class Trading:
    def __init__(self, init_cash, fee_rate, max_lev, max_loan_mult, max_debt_mult,
                 loan_allowed=True, day_rate=0.08 / 250):
        self.cash = init_cash
        self.init_cash = init_cash
        self.fee_rate = fee_rate
        self.max_lev = max_lev
        self.max_loan_mult = max_loan_mult
        self.max_debt_mult = max_debt_mult
        self.loan_allowed = loan_allowed
        self.day_rate = day_rate
        self.pos = Position()
        self.loan_principal = 0.0
        self.interest = 0.0
        self.max_lev_used = 1

    # ---- 负债口径 ----
    @property
    def position_debt(self):
        """持仓自带的融资负债：市值 - 自有权益"""
        mv = self.pos.shares * self._price
        return max(0.0, mv * (1 - 1 / self.pos.lev)) if self.pos.shares != 0 else 0.0

    _price = 0.0

    @property
    def debt(self):
        return self.loan_principal + self.position_debt + self.interest

    @property
    def loan_available(self):
        if not self.loan_allowed:
            return 0.0
        by_quota = self.init_cash * self.max_loan_mult - self.loan_principal
        by_debt = self.init_cash * self.max_debt_mult - (self.loan_principal + self.interest)
        return max(0.0, min(by_quota, by_debt))

    def buy(self, price, qty, leverage=1):
        self._price = price
        if qty <= 0:
            return False, "数量必须大于 0"
        amount = price * qty
        fee = amount * self.fee_rate
        lev = max(1.0, min(float(leverage), float(self.max_lev)))
        if lev > self.max_lev_used:
            self.max_lev_used = lev

        # 已持仓时，本单实际可用额度按「新仓保证金 + 已有仓位按自身杠杆算的余量」拆开
        # 简化：本次新开仓所需自有资金 = (金额+费) / lev，必须 ≤ 现金
        own_needed = (amount + fee) / lev
        if own_needed > self.cash + 1e-6:
            return False, (f"额度不足：{lev:g}× 本单需自有 {round(own_needed)}，"
                           f"可用现金 {round(self.cash)}")

        # 加权更新仓位杠杆
        old_sh = self.pos.shares
        new_sh = old_sh + qty
        if new_sh != 0:
            self.pos.lev = (abs(old_sh) * self.pos.lev + qty * lev) / abs(new_sh)
        self.cash -= own_needed
        self.pos.cost += amount
        self.pos.shares += qty
        return True, "ok"

    def sell(self, price, qty):
        self._price = price
        if qty <= 0 or qty > self.pos.shares:
            return False, "持仓不足"
        amount = price * qty
        fee = amount * self.fee_rate
        mv_before = self.pos.shares * price
        debt_before = max(0.0, mv_before * (1 - 1 / self.pos.lev))
        # 按比例归还本仓位自带负债
        repay_debt = debt_before * (qty / self.pos.shares) if self.pos.shares else 0.0
        self.cash += amount - fee - repay_debt
        if self.pos.shares:
            self.pos.cost -= (self.pos.cost / self.pos.shares) * qty
        self.pos.shares -= qty
        if self.pos.shares == 0:
            self.pos.cost = 0.0
            self.pos.lev = 1.0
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
        if self.loan_principal + self.interest <= 0:
            return False, "当前没有贷款"
        actual = min(amount, self.loan_principal + self.interest)
        if actual > self.cash:
            return False, "现金不足"
        self.cash -= actual
        pay = min(actual, self.interest)
        self.interest -= pay
        actual -= pay
        self.loan_principal -= min(actual, self.loan_principal)
        return True, "ok"

    def new_day(self, price, n=1):
        self._price = price
        for _ in range(n):
            base = self.loan_principal + self.interest
            if base > 0:
                self.interest += base * self.day_rate

    def net(self, price):
        self._price = price
        return self.cash + self.pos.shares * price - self.debt


def show(tag, t, price):
    print(f"  {tag:<22} 现金 {t.cash:>11,.0f}  持仓 {t.pos.shares:>6}  "
          f"仓杠杆 {t.pos.lev:>4.1f}×  负债 {t.debt:>11,.2f}  净资产 {t.net(price):>11,.0f}")


price = 10.0
print("=" * 84)
print("用例 1：1× 买入，不产生任何负债")
print("=" * 84)
t = Trading(500000, 0.0005, 20, 2, 10)
show("初始", t, price)
ok, msg = t.buy(price, 40000, leverage=1)
print(f"  1× 买 4 万股 -> ok={ok}  {msg}")
show("成交后", t, price)
assert abs(t.debt) < 1e-6, "1× 不该有负债"
assert t.cash >= 0

print()
print("=" * 84)
print("用例 2：不借款 + 20× 买入 —— 负债只记仓位的杠杆部分")
print("=" * 84)
t = Trading(100000, 0.0005, 20, 2, 10)
ok, msg = t.buy(price, 100000, leverage=20)   # 名义 100 万，自有 10 万×20
print(f"  20× 买 10 万股(名义100万) -> ok={ok}  {msg}")
show("成交后", t, price)
print(f"  现金仍为 {t.cash:,.0f}（没被扣成负数），净资产 {t.net(price):,.0f}")
assert t.cash >= -1e-6, "现金不能为负"
assert abs(t.net(price) - 100000) < 1000, "净资产应约等于初始本金"
print(f"  负债 {t.debt:,.2f} = 仓位自带融资（不是借款）")

print()
print("=" * 84)
print("用例 3：平仓后负债清零（旧版最大缺陷的对照）")
print("=" * 84)
t.sell(price, 100000)
show("平仓后", t, price)
assert abs(t.debt) < 1e-6, f"平仓后负债应为 0，实为 {t.debt}"
print("  平仓 -> 负债归零，不会再按日计息")

print()
print("=" * 84)
print("用例 4：手动借款 10 万 + 20× 买入，负债含借款与仓位两层")
print("=" * 84)
t = Trading(100000, 0.0005, 20, 2, 10)
t.borrow(100000)
show("借 10 万后", t, price)
ok, msg = t.buy(price, 300000, leverage=20)   # 名义 300 万
print(f"  20× 买 30 万股(名义300万) -> ok={ok}  {msg}")
show("成交后", t, price)
t.new_day(price, 10)
show("10 天后", t, price)
print(f"  利息 {t.interest:,.2f}（只对借款 10 万计息，仓位融资不计息）")
assert t.interest > 0
assert t.cash >= 0

print()
print("=" * 84)
print("用例 5：超出杠杆额度被拒单，绝不自动借钱补")
print("=" * 84)
t = Trading(100000, 0.0005, 20, 2, 10)
ok, msg = t.buy(price, 500000, leverage=20)   # 自有需 500万/20=25万 > 10万
print(f"  20× 买 50 万股(名义500万) -> ok={ok}  {msg}")
assert not ok
show("拒单后", t, price)
assert abs(t.debt) < 1e-6

print()
print("=" * 84)
print("用例 6：困难档 20 万本金 + 50×，仍可用杠杆但零借款")
print("=" * 84)
t = Trading(200000, 0.001, 50, 0, 5, loan_allowed=False)
print(f"  可借额度 {t.loan_available:,.0f}")
ok, msg = t.buy(price, 1000000, leverage=50)   # 名义 1000 万，自有需 20 万
print(f"  50× 买 100 万股(名义1000万) -> ok={ok}  {msg}")
show("成交后", t, price)
assert t.loan_principal == 0, "困难档不该有任何借款"
print(f"  借款本金 {t.loan_principal:,.0f}，负债全部来自仓位杠杆")
assert t.cash >= 0

print()
print("=" * 84)
print("用例 7：反复用同一笔现金加仓，不会层层叠加")
print("=" * 84)
t = Trading(100000, 0.0005, 20, 2, 10)
for k in range(1, 4):
    ok, msg = t.buy(price, 20000, leverage=20)   # 名义 20 万，自有需 1 万
    print(f"  第{k}次 -> ok={ok}  现金 {t.cash:>10,.0f}  负债 {t.debt:>11,.2f}")
print("  每笔的自有资金都是真金白银，扣完就没了，无法无中生有")

print()
print("=" * 84)
print("全部用例通过。")
print("=" * 84)
