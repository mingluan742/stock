import { describe, expect, it } from '@ohos/hypium';
import { AppConfig } from '../main/ets/config/AppConfig';
import { MarketRuleConfig } from '../main/ets/models/Scenario';
import { TradingService } from '../main/ets/services/TradingService';

/** 构造一套规则（可覆盖单项） */
function makeRules(priceLimit: number, tPlus: number, feeRate: number, shortSell: boolean): MarketRuleConfig {
  return {
    priceLimit: priceLimit,
    tPlus: tPlus,
    feeRate: feeRate,
    shortSell: shortSell
  };
}

export default function tradingServiceTest() {
  describe('TradingService', () => {

    it('买入应扣除金额与手续费', 0, () => {
      const t = new TradingService();
      t.setRules(makeRules(0, 0, 0.001, false));
      const r = t.buy(100, 100, 0);
      expect(r.ok).assertTrue();
      // 100 * 100 = 10000 元，手续费 10 元
      expect(t.cash).assertEqual(AppConfig.INIT_CASH - 10010);
      expect(t.shares()).assertEqual(100);
      expect(t.feeTotal).assertEqual(10);
    });

    it('现金不足应拒绝', 0, () => {
      const t = new TradingService();
      t.setRules(makeRules(0, 0, 0.001, false));
      const r = t.buy(1000, 2000, 0); // 需要 200 万 + 手续费
      expect(r.ok).assertFalse();
      expect(r.message).assertContain('现金不足');
    });

    it('卖出应按均价结转并计算盈亏', 0, () => {
      const t = new TradingService();
      t.setRules(makeRules(0, 0, 0, false));
      t.buy(100, 100, 0);   // 成本 10000
      t.buy(200, 100, 0);   // 成本 20000，均价 150
      expect(t.avgCost()).assertEqual(150);
      const r = t.sell(200, 100, 0);
      expect(r.ok).assertTrue();
      expect(t.shares()).assertEqual(100);
      expect(t.cash).assertEqual(AppConfig.INIT_CASH - 10000); // 卖出 100 股 @200 = 20000，成本扣 15000
    });

    it('T+1 下当日买入不可卖出', 0, () => {
      const t = new TradingService();
      t.setRules(makeRules(0.1, 1, 0, false));
      t.newDay('2026-01-05');
      t.buy(100, 100, 0);
      const r = t.sell(100, 100, 0);
      expect(r.ok).assertFalse();
      expect(r.message).assertContain('T+1');
      // 换一天后可以卖
      t.newDay('2026-01-06');
      expect(t.sellableShares()).assertEqual(100);
      const r2 = t.sell(100, 100, 0);
      expect(r2.ok).assertTrue();
    });

    it('强平应无视 T+1 全部平仓', 0, () => {
      const t = new TradingService();
      t.setRules(makeRules(0, 1, 0.001, true));
      t.newDay('2026-01-05');
      t.buy(100, 100, 0);
      // 当日买入被 T+1 冻结，但强平必须允许全部卖出
      expect(t.forceClose(100)).assertTrue();
      expect(t.shares()).assertEqual(0);
      expect(t.sellableShares()).assertEqual(0);
    });

    it('空头强平应按现价买回并结算', 0, () => {
      const t = new TradingService();
      t.setRules(makeRules(0, 0, 0, true));
      t.newDay('2026-01-05');
      t.sell(100, 100, 0); // 开空 100 股 @100，现金 +10000
      const before: number = t.cash;
      expect(t.forceClose(120)).assertTrue(); // 价格涨到 120，亏 2000
      expect(t.shares()).assertEqual(0);
      expect(t.cash).assertEqual(before - 12000);
    });

    it('无持仓时强平应返回 false', 0, () => {
      const t = new TradingService();
      t.setRules(makeRules(0, 0, 0, false));
      expect(t.forceClose(100)).assertFalse();
    });

    it('涨停封板不可买入', 0, () => {
      const t = new TradingService();
      t.setRules(makeRules(0.1, 0, 0, false));
      const r = t.buy(100, 100, 0.1); // 当日 +10%
      expect(r.ok).assertFalse();
      expect(r.message).assertContain('涨停');
    });

    it('跌停封板不可卖出', 0, () => {
      const t = new TradingService();
      t.setRules(makeRules(0.1, 0, 0, false));
      t.buy(100, 100, 0);
      const r = t.sell(100, 100, -0.1); // 当日 -10%
      expect(r.ok).assertFalse();
      expect(r.message).assertContain('跌停');
    });

    it('不可做空的市场卖出超过持仓应拒绝', 0, () => {
      const t = new TradingService();
      t.setRules(makeRules(0, 0, 0, false));
      t.buy(100, 100, 0);
      const r = t.sell(100, 200, 0);
      expect(r.ok).assertFalse();
      expect(r.message).assertContain('持仓不足');
    });

    it('可做空市场允许负持仓并按卖价记成本', 0, () => {
      const t = new TradingService();
      t.setRules(makeRules(0, 0, 0, true));
      const r = t.sell(100, 100, 0); // 开空 100 股
      expect(r.ok).assertTrue();
      expect(t.shares()).assertEqual(-100);
      expect(t.avgCost()).assertEqual(100);
      // 价格跌到 80 时买入平仓，应盈利 2000
      const r2 = t.buy(80, 100, 0);
      expect(r2.ok).assertTrue();
      expect(t.shares()).assertEqual(0);
      expect(t.cash - AppConfig.INIT_CASH).assertEqual(2000);
    });

    it('做空规模超出净资产 50 倍应拒绝', 0, () => {
      const t = new TradingService();
      t.setRules(makeRules(0, 0, 0, true));
      // 净资产 100 万，敏口上限 = 5000 万市值；@100 元最多 50 万股
      const r = t.sell(100, 600000, 0);
      expect(r.ok).assertFalse();
      expect(r.message).assertContain('做空规模');
      const r2 = t.sell(100, 500000, 0);
      expect(r2.ok).assertTrue();
      expect(t.shares()).assertEqual(-500000);
    });

    it('借款应增加现金与负债，还款应冲减', 0, () => {
      const t = new TradingService();
      t.setRules(makeRules(0, 0, 0, false));
      const r1 = t.borrow(200000);
      expect(r1.ok).assertTrue();
      expect(t.cash).assertEqual(AppConfig.INIT_CASH + 200000);
      expect(t.debt).assertEqual(200000);
      const r2 = t.repay(50000);
      expect(r2.ok).assertTrue();
      expect(t.debt).assertEqual(150000);
      // 超出可借额度应拒绝
      const r3 = t.borrow(1000000);
      expect(r3.ok).assertFalse();
    });

    it('贷款按交易日复利计息', 0, () => {
      const t = new TradingService();
      t.setRules(makeRules(0, 0, 0, false));
      t.borrow(100000);
      t.newDay('2026-01-05');
      const interest1 = t.debtInterest;
      expect(interest1 > 0).assertTrue();
      t.newDay('2026-01-06');
      expect(t.debtInterest > interest1).assertTrue();
    });

    it('日利息应随负债变化，还清后归零', 0, () => {
      const t = new TradingService();
      t.setRules(makeRules(0, 0, 0, false));
      expect(t.dailyInterest).assertEqual(0);
      t.borrow(100000);
      // 日利率 0.032%，10 万约 32 元/交易日
      expect(Math.round(t.dailyInterest)).assertEqual(32);
      t.repay(100000);
      expect(t.debt).assertEqual(0);
      expect(t.dailyInterest).assertEqual(0);
    });

    it('杠杆买入应按保证金检查并自动融资', 0, () => {
      const t = new TradingService();
      t.setRules(makeRules(0, 0, 0, false));
      // 5 倍杠杆买 1000 股 @100：市值 10 万，保证金 2 万
      const r = t.buy(100, 1000, 0, 5);
      expect(r.ok).assertTrue();
      expect(t.shares()).assertEqual(1000);
      // 现金：100 万 - 保证金 2 万 = 98 万（融资 8 万计入负债）
      expect(t.cash).assertEqual(AppConfig.INIT_CASH - 20000);
      expect(t.debt).assertEqual(80000);
    });

    it('50 倍杠杆按保证金买入', 0, () => {
      const t = new TradingService();
      t.setRules(makeRules(0, 0, 0, false));
      // 50x 买 1000 股 @100：市值 10 万，保证金 2000，融资 9.8 万
      const r = t.buy(100, 1000, 0, 50);
      expect(r.ok).assertTrue();
      expect(t.cash).assertEqual(AppConfig.INIT_CASH - 2000);
      expect(t.debt).assertEqual(98000);
    });

    it('杠杆配资不占用普通借款额度', 0, () => {
      const t = new TradingService();
      t.setRules(makeRules(0, 0, 0, false));
      const r = t.buy(100, 10000, 0, 50); // 融资 98 万
      expect(r.ok).assertTrue();
      expect(t.loanAvailable).assertEqual(AppConfig.MAX_LOAN);
      const r2 = t.borrow(AppConfig.MAX_LOAN);
      expect(r2.ok).assertTrue();
    });

    it('50 倍全仓后超出总债务上限应拒绝', 0, () => {
      const t = new TradingService();
      t.setRules(makeRules(0, 0, 0, false));
      // 50x 全仓：现金 100 万 → 市值 5000 万，融资 4900 万
      const r = t.buy(100, 500000, 0, 50);
      expect(r.ok).assertTrue();
      expect(t.debt).assertEqual(49000000);
      const r2 = t.buy(100, 10000, 0, 50);
      expect(r2.ok).assertFalse();
    });

    it('杠杆保证金不足应拒绝', 0, () => {
      const t = new TradingService();
      t.setRules(makeRules(0, 0, 0, false));
      // 先花光大部分现金，再 2 倍杠杆买入
      t.buy(100, 9900, 0); // 花 99 万
      const r = t.buy(100, 2000, 0, 2); // 需要市值 20 万，保证金 10 万 > 剩余现金
      expect(r.ok).assertFalse();
      expect(r.message).assertContain('保证金不足');
    });

    it('净资产应为现金加持仓市值减负债，归零即爆仓', 0, () => {
      const t = new TradingService();
      t.setRules(makeRules(0, 0, 0, false));
      t.borrow(AppConfig.MAX_LOAN);
      t.buy(100, 19000, 0, 1); // 现金 200 万，买 190 万
      expect(t.netAsset(100)).assertEqual(AppConfig.INIT_CASH + 1000000 - 1900000 + 1900000 - 1000000);
      // 价格跑到 40 时净资产为负
      expect(t.bankrupt(40)).assertTrue();
    });

    it('买卖应写入交易流水并计算已实现盈亏', 0, () => {
      const t = new TradingService();
      t.setRules(makeRules(0, 0, 0, false));
      t.newDay('2026-01-05');
      t.buy(100, 200, 0);          // 成本 20000
      expect(t.tradeCount).assertEqual(1);
      expect(t.tradeRecords[0].side).assertEqual('买');
      expect(t.tradeRecords[0].date).assertEqual('2026-01-05');
      expect(t.tradeRecords[0].realized).assertEqual(0);
      t.newDay('2026-01-06');
      t.sell(120, 100, 0);         // 卖 100 股 @120，相对均价 100 盈利 2000
      expect(t.tradeCount).assertEqual(2);
      expect(t.tradeRecords[1].side).assertEqual('卖');
      expect(t.tradeRecords[1].realized).assertEqual(2000);
    });

    it('胜率应按盈利卖出笔数统计', 0, () => {
      const t = new TradingService();
      t.setRules(makeRules(0, 0, 0, false));
      t.buy(100, 200, 0);
      t.sell(120, 100, 0);   // 盈利
      t.sell(90, 100, 0);    // 亏损
      expect(t.winRate).assertEqual(0.5);
    });

    it('应按净值峰值跟踪最大回撤', 0, () => {
      const t = new TradingService();
      t.setRules(makeRules(0, 0, 0, false));
      t.buy(100, 100, 0);
      t.updateNetTracking(100);   // 峰值 100 万
      expect(t.peakNet).assertEqual(AppConfig.INIT_CASH);
      expect(t.maxDrawdown).assertEqual(0);
      t.updateNetTracking(80);    // 净值 99.8 万，回撤 0.2%
      expect(t.maxDrawdown).assertEqual(0.002);
      t.updateNetTracking(100);   // 价格回来了，回撤保持峰值记录
      expect(t.maxDrawdown).assertEqual(0.002);
    });

    it('快照应带上流水与回撤，恢复后一致', 0, () => {
      const t = new TradingService();
      t.setRules(makeRules(0, 0, 0, false));
      t.newDay('2026-01-05');
      t.buy(100, 200, 0);
      t.updateNetTracking(90);
      const snap = t.snapshot();
      const t2 = new TradingService();
      t2.setRules(makeRules(0, 0, 0, false));
      t2.restore(snap);
      expect(t2.tradeCount).assertEqual(1);
      expect(t2.shares()).assertEqual(200);
      expect(t2.maxDrawdown).assertEqual(t.maxDrawdown);
    });

    it('重置后应清空流水与回撤', 0, () => {
      const t = new TradingService();
      t.setRules(makeRules(0, 0, 0, false));
      t.buy(100, 200, 0);
      t.updateNetTracking(50);
      t.reset();
      expect(t.tradeCount).assertEqual(0);
      expect(t.maxDrawdown).assertEqual(0);
      expect(t.cash).assertEqual(AppConfig.INIT_CASH);
    });

    it('应统计买卖笔数、最高杠杆与累计借款', 0, () => {
      const t = new TradingService();
      t.setRules(makeRules(0, 0, 0, false));
      expect(t.buyCount).assertEqual(0);
      expect(t.maxLeverageUsed).assertEqual(1);
      t.buy(100, 100, 0, 10);
      t.sell(110, 100, 0);
      expect(t.buyCount).assertEqual(1);
      expect(t.sellCount).assertEqual(1);
      expect(t.maxLeverageUsed).assertEqual(10);
      // 更高杠杆应刷新记录
      t.buy(100, 100, 0, 50);
      expect(t.maxLeverageUsed).assertEqual(50);
      // 累计借款：还清后再借也累计
      t.borrow(200000);
      t.repay(200000);
      t.borrow(100000);
      expect(t.totalBorrowed).assertEqual(300000);
      // 重置后清零
      t.reset();
      expect(t.maxLeverageUsed).assertEqual(1);
      expect(t.totalBorrowed).assertEqual(0);
    });

    it('多标的：各股票独立记账，现金共用', 0, () => {
      const t = new TradingService();
      t.setRules(makeRules(0, 0, 0, true));
      t.enableMultiStock(['s1', 's2']);
      const r1 = t.buy(100, 100, 0, 1, 's1');
      const r2 = t.buy(50, 200, 0, 1, 's2');
      expect(r1.ok).assertTrue();
      expect(r2.ok).assertTrue();
      expect(t.shares('s1')).assertEqual(100);
      expect(t.shares('s2')).assertEqual(200);
      expect(t.cash).assertEqual(AppConfig.INIT_CASH - 10000 - 10000);
      expect(t.avgCost('s1')).assertEqual(100);
      expect(t.avgCost('s2')).assertEqual(50);
      t.sell(120, 100, 0, 's1');
      expect(t.shares('s1')).assertEqual(0);
      expect(t.shares('s2')).assertEqual(200);
      expect(t.tradeCount).assertEqual(3);
    });

    it('多标的：净资产合并计算多只股票市值', 0, () => {
      const t = new TradingService();
      t.setRules(makeRules(0, 0, 0, true));
      t.enableMultiStock(['a', 'b']);
      t.buy(100, 100, 0, 1, 'a');
      t.buy(40, 100, 0, 1, 'b');
      const prices: Record<string, number> = {};
      prices['a'] = 200;
      prices['b'] = 50;
      t.setValuationPrices(prices);
      expect(t.netAsset(0)).assertEqual(AppConfig.INIT_CASH - 10000 - 4000 + 20000 + 5000);
    });

    it('多标的：快照与恢复保留各股票持仓', 0, () => {
      const t = new TradingService();
      t.setRules(makeRules(0, 0, 0, true));
      t.enableMultiStock(['x', 'y']);
      t.buy(100, 100, 0, 1, 'x');
      t.buy(60, 300, 0, 1, 'y');
      const snap = t.snapshot();
      const t2 = new TradingService();
      t2.setRules(makeRules(0, 0, 0, true));
      t2.restore(snap);
      expect(t2.shares('x')).assertEqual(100);
      expect(t2.shares('y')).assertEqual(300);
      expect(t2.avgCost('x')).assertEqual(100);
      expect(t2.avgCost('y')).assertEqual(60);
      expect(t2.cash).assertEqual(t.cash);
    });

    it('多标的：T+1 按股票独立冻结', 0, () => {
      const t = new TradingService();
      t.setRules(makeRules(0.1, 1, 0, true));
      t.enableMultiStock(['m', 'n']);
      t.newDay('2026-01-05');
      t.buy(100, 100, 0, 1, 'm');
      expect(t.sellableShares('m')).assertEqual(0);
      expect(t.sellableShares('n')).assertEqual(0);
      t.newDay('2026-01-06');
      expect(t.sellableShares('m')).assertEqual(100);
    });

    // ===== 贷款机制：利息顺序 / 结算 / 额度约束 / 计息去重 =====

    it('还款应先冲利息再冲本金', 0, () => {
      const t = new TradingService();
      t.setRules(makeRules(0, 0, 0, false));
      t.borrow(200000);
      t.newDay('2026-01-05'); // 产生首日利息
      const interest: number = t.debtInterest;
      const principal: number = t.debtPrincipal;
      expect(interest > 0).assertTrue();
      const r = t.repay(interest);
      expect(r.ok).assertTrue();
      // 利息被清光，本金分文未动
      expect(t.debtInterest).assertEqual(0);
      expect(t.debtPrincipal).assertEqual(principal);
    });

    it('超额还款只按实际债务扣款', 0, () => {
      const t = new TradingService();
      t.setRules(makeRules(0, 0, 0, false));
      t.borrow(100000);
      const debt: number = t.debt;
      const cashBefore: number = t.cash;
      const r = t.repay(500000); // 输入远超债务
      expect(r.ok).assertTrue();
      expect(t.lastRepayAmount).assertEqual(debt);
      expect(t.cash).assertEqual(cashBefore - debt);
      expect(t.debt).assertEqual(0);
    });

    it('settleDebt 现金充足时应全额清偿', 0, () => {
      const t = new TradingService();
      t.setRules(makeRules(0, 0, 0, false));
      t.borrow(100000);
      const debt: number = t.debt;
      const paid: number = t.settleDebt();
      expect(paid).assertEqual(debt);
      expect(t.debt).assertEqual(0);
      expect(t.cash).assertEqual(AppConfig.INIT_CASH);
    });

    it('settleDebt 现金不足时应核销剩余债务', 0, () => {
      const t = new TradingService();
      t.setRules(makeRules(0, 0, 0, false));
      t.borrow(1000000);      // 现金 200 万，负债 100 万
      t.buy(100, 19900, 0);   // 现金剩 1 万
      t.forceClose(10);       // 平仓得 19.9 万，现金 20.9 万
      const paid: number = t.settleDebt();
      expect(Math.round(paid)).assertEqual(209000);
      expect(t.debt).assertEqual(0);
      expect(t.cash).assertEqual(0);
    });

    it('同一交易日与回退日期不应重复计息', 0, () => {
      const t = new TradingService();
      t.setRules(makeRules(0, 0, 0, false));
      t.borrow(100000);
      t.newDay('2026-01-05');
      const i1: number = t.debtInterest;
      expect(i1 > 0).assertTrue();
      t.newDay('2026-01-05'); // 同日重复推进
      expect(t.debtInterest).assertEqual(i1);
      t.newDay('2026-01-04'); // 日期回退
      expect(t.debtInterest).assertEqual(i1);
    });

    it('债务接近上限时借款额度应同步收窄', 0, () => {
      const t = new TradingService();
      t.setRules(makeRules(0, 0, 0, false));
      // 50 倍全仓：融资 4900 万，总债务上限只剩 100 万
      expect(t.buy(100, 500000, 0, 50).ok).assertTrue();
      expect(t.debt).assertEqual(49000000);
      expect(t.loanAvailable).assertEqual(AppConfig.MAX_DEBT - 49000000);
      expect(t.borrow(1000000).ok).assertTrue();
      expect(t.debt).assertEqual(AppConfig.MAX_DEBT);
      expect(t.loanAvailable).assertEqual(0);
      expect(t.borrow(1).ok).assertFalse();
    });

    it('强平清结算后净资产不应为负', 0, () => {
      const t = new TradingService();
      t.setRules(makeRules(0, 0, 0, false));
      t.borrow(1000000);
      t.buy(100, 19900, 0);
      t.forceClose(10); // 平仓后资不抵债
      t.settleDebt();
      expect(t.netAsset(10) >= 0).assertTrue();
      expect(t.debt).assertEqual(0);
      expect(t.shares()).assertEqual(0);
    });
  });
}