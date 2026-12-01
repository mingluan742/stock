import { describe, expect, it } from '@ohos/hypium';
import { AppConfig } from '../main/ets/config/AppConfig';
import { DIFF_EASY, DIFF_HARD, DIFFICULTIES, difficultyAt } from '../main/ets/models/Difficulty';
import { MarketRuleConfig } from '../main/ets/models/Scenario';
import { TradingService } from '../main/ets/services/TradingService';
import { DifficultyService } from '../main/ets/services/DifficultyService';

/**
 * 测试基准：**休闲档**。
 *
 * **不要写 AppConfig.INIT_CASH**：那个常量是 100 万，只在「没有难度概念」的
 * 早期版本成立。v3.2 引入三档难度后，TradingService 构造时按难度取本金，
 * 标准档只有 50 万；测试却还拿 100 万当基准，导致 v3.2 起 18 个用例静默失败
 * （见报告 3.3 问题 P3）。这里改为直接读难度表，难度数值调整时测试自动跟随。
 */
const StartingCash: number = difficultyAt(DIFF_EASY).initCash;

/**
 * 每个用例开始前把难度固定到**休闲档**。
 *
 * 原因：下面绝大多数用例的期望值（借满 100 万、净资产跌破 40 元即爆仓）
 * 是按「本金 100 万 + 可借 3 倍本金」写的，正好对应休闲档。
 * DifficultyService 是全局单例，前一个用例的档位会带过来，
 * 所以必须每个用例开头重置一次，不能只在 describe 外面设一次。
 */
function newTrading(): TradingService {
  return newTradingAt(DIFF_EASY);
}

/**
 * 指定档位建服务。
 *
 * **必须按用例用途分档**，不能一刀切：
 * TradingService.buy() 里杠杆是按难度上限**静默截断**的
 * （`Math.min(leverage, diff.maxLeverage)`），传 50 倍在休闲档会被压成 10 倍，
 * 于是「50 倍杠杆按保证金买入」这类用例的断言全部落空 —— 不是代码坏了，
 * 是用例的前提（50 倍可用）在该档不成立。
 * 涉及 50 倍杠杆 / 5000 万债务的用例一律走困难档。
 */
function newTradingAt(index: number): TradingService {
  DifficultyService.setIndex(index);
  const svc = new TradingService();
  svc.setDifficulty(index);
  return svc;
}

/** 困难档本金：给 50 倍杠杆类用例当基准 */
const HardCash: number = difficultyAt(DIFF_HARD).initCash;
/** 困难档总债务上限：本金 × maxDebtMultiple */
const HardDebtCap: number = HardCash * DIFFICULTIES[DIFF_HARD].maxDebtMultiple;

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
      const t = newTrading();
      t.setRules(makeRules(0, 0, 0.001, false));
      const r = t.buy(100, 100, 0);
      expect(r.ok).assertTrue();
      // 100 * 100 = 10000 元，手续费 10 元
      expect(t.cash).assertEqual(StartingCash - 10010);
      expect(t.shares()).assertEqual(100);
      expect(t.feeTotal).assertEqual(10);
    });

    it('现金不足应拒绝', 0, () => {
      const t = newTrading();
      t.setRules(makeRules(0, 0, 0.001, false));
      const r = t.buy(1000, 2000, 0); // 需要 200 万 + 手续费
      expect(r.ok).assertFalse();
      expect(r.message).assertContain('现金不足');
    });

    it('卖出应按均价结转并计算盈亏', 0, () => {
      const t = newTrading();
      t.setRules(makeRules(0, 0, 0, false));
      t.buy(100, 100, 0);   // 成本 10000
      t.buy(200, 100, 0);   // 成本 20000，均价 150
      expect(t.avgCost()).assertEqual(150);
      const r = t.sell(200, 100, 0);
      expect(r.ok).assertTrue();
      expect(t.shares()).assertEqual(100);
      expect(t.cash).assertEqual(StartingCash - 10000); // 卖出 100 股 @200 = 20000，成本扣 15000
    });

    it('T+1 下当日买入不可卖出', 0, () => {
      const t = newTrading();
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
      const t = newTrading();
      t.setRules(makeRules(0, 1, 0.001, true));
      t.newDay('2026-01-05');
      t.buy(100, 100, 0);
      // 当日买入被 T+1 冻结，但强平必须允许全部卖出
      expect(t.forceClose(100)).assertTrue();
      expect(t.shares()).assertEqual(0);
      expect(t.sellableShares()).assertEqual(0);
    });

    it('空头强平应按现价买回并结算', 0, () => {
      const t = newTrading();
      t.setRules(makeRules(0, 0, 0, true));
      t.newDay('2026-01-05');
      t.sell(100, 100, 0); // 开空 100 股 @100，现金 +10000
      const before: number = t.cash;
      expect(t.forceClose(120)).assertTrue(); // 价格涨到 120，亏 2000
      expect(t.shares()).assertEqual(0);
      expect(t.cash).assertEqual(before - 12000);
    });

    it('无持仓时强平应返回 false', 0, () => {
      const t = newTrading();
      t.setRules(makeRules(0, 0, 0, false));
      expect(t.forceClose(100)).assertFalse();
    });

    it('涨停封板不可买入', 0, () => {
      const t = newTrading();
      t.setRules(makeRules(0.1, 0, 0, false));
      const r = t.buy(100, 100, 0.1); // 当日 +10%
      expect(r.ok).assertFalse();
      expect(r.message).assertContain('涨停');
    });

    it('跌停封板不可卖出', 0, () => {
      const t = newTrading();
      t.setRules(makeRules(0.1, 0, 0, false));
      t.buy(100, 100, 0);
      const r = t.sell(100, 100, -0.1); // 当日 -10%
      expect(r.ok).assertFalse();
      expect(r.message).assertContain('跌停');
    });

    it('不可做空的市场卖出超过持仓应拒绝', 0, () => {
      const t = newTrading();
      t.setRules(makeRules(0, 0, 0, false));
      t.buy(100, 100, 0);
      const r = t.sell(100, 200, 0);
      expect(r.ok).assertFalse();
      expect(r.message).assertContain('持仓不足');
    });

    it('可做空市场允许负持仓并按卖价记成本', 0, () => {
      const t = newTrading();
      t.setRules(makeRules(0, 0, 0, true));
      const r = t.sell(100, 100, 0); // 开空 100 股
      expect(r.ok).assertTrue();
      expect(t.shares()).assertEqual(-100);
      expect(t.avgCost()).assertEqual(100);
      // 价格跌到 80 时买入平仓，应盈利 2000
      const r2 = t.buy(80, 100, 0);
      expect(r2.ok).assertTrue();
      expect(t.shares()).assertEqual(0);
      expect(t.cash - StartingCash).assertEqual(2000);
    });

    it('做空规模超出净资产 50 倍应拒绝', 0, () => {
      // 做空规模上限 = 净资产 × 本档杠杆上限，50 倍上限只有困难档才有
      const t = newTradingAt(DIFF_HARD);
      t.setRules(makeRules(0, 0, 0, true));
      // 净资产 20 万，敞口上限 = 1000 万市值；@100 元最多 10 万股
      const r = t.sell(100, 120000, 0);
      expect(r.ok).assertFalse();
      expect(r.message).assertContain('做空规模');
      const r2 = t.sell(100, 100000, 0);
      expect(r2.ok).assertTrue();
      expect(t.shares()).assertEqual(-100000);
    });

    it('借款应增加现金与负债，还款应冲减', 0, () => {
      const t = newTrading();
      t.setRules(makeRules(0, 0, 0, false));
      const r1 = t.borrow(200000);
      expect(r1.ok).assertTrue();
      expect(t.cash).assertEqual(StartingCash + 200000);
      expect(t.debt).assertEqual(200000);
      const r2 = t.repay(50000);
      expect(r2.ok).assertTrue();
      expect(t.debt).assertEqual(150000);
      // 超出可借额度应拒绝：休闲档可借 3 倍本金 = 300 万，已借 15 万，
      // 再借 1000 万必然越界
      const r3 = t.borrow(10000000);
      expect(r3.ok).assertFalse();
    });

    it('贷款按交易日复利计息', 0, () => {
      const t = newTrading();
      t.setRules(makeRules(0, 0, 0, false));
      t.borrow(100000);
      t.newDay('2026-01-05');
      const interest1 = t.debtInterest;
      expect(interest1 > 0).assertTrue();
      t.newDay('2026-01-06');
      expect(t.debtInterest > interest1).assertTrue();
    });

    it('日利息应随负债变化，还清后归零', 0, () => {
      const t = newTrading();
      t.setRules(makeRules(0, 0, 0, false));
      expect(t.dailyInterest).assertEqual(0);
      t.borrow(100000);
      // 休闲档年化 4% → 每日 4% / 250 = 0.016%，10 万约 16 元/交易日。
      // 不能用 32 元：32 元是标准档 8% 年化的数，档位一分化就不能再共用。
      const expected: number = 100000 * difficultyAt(DIFF_EASY).annualRate / 250;
      expect(Math.round(t.dailyInterest)).assertEqual(Math.round(expected));
      t.repay(100000);
      expect(t.debt).assertEqual(0);
      expect(t.dailyInterest).assertEqual(0);
    });

    it('杠杆买入应按保证金检查并自动融资', 0, () => {
      const t = newTrading();
      t.setRules(makeRules(0, 0, 0, false));
      // 5 倍杠杆买 1000 股 @100：市值 10 万，保证金 2 万
      const r = t.buy(100, 1000, 0, 5);
      expect(r.ok).assertTrue();
      expect(t.shares()).assertEqual(1000);
      // 现金：100 万 - 保证金 2 万 = 98 万（融资 8 万计入负债）
      expect(t.cash).assertEqual(StartingCash - 20000);
      expect(t.debt).assertEqual(80000);
    });

    it('50 倍杠杆按保证金买入', 0, () => {
      // 50 倍只有困难档开放；休闲档传 50 会被静默截断成 10 倍
      const t = newTradingAt(DIFF_HARD);
      t.setRules(makeRules(0, 0, 0, false));
      // 50x 买 1000 股 @100：市值 10 万，保证金 2000，融资 9.8 万
      const r = t.buy(100, 1000, 0, 50);
      expect(r.ok).assertTrue();
      expect(t.cash).assertEqual(HardCash - 2000);
      expect(t.debt).assertEqual(98000);
    });

    it('杠杆配资不占用普通借款额度', 0, () => {
      // 用休闲档验证：休闲档同时开放普通借款与杠杆，才能证明两者额度互不挤占。
      // （困难档没有普通借款，无法用于本用例的语义。）
      const t = newTrading();
      t.setRules(makeRules(0, 0, 0, false));
      const r = t.buy(100, 10000, 0, 10); // 10x 满档：市值 100 万，融资 90 万
      expect(r.ok).assertTrue();
      // 普通借款额度只受 maxLoanMultiple 约束，不被杠杆融资啃掉
      expect(t.loanAvailable).assertEqual(StartingCash * DIFFICULTIES[DIFF_EASY].maxLoanMultiple);
      const r2 = t.borrow(StartingCash * DIFFICULTIES[DIFF_EASY].maxLoanMultiple);
      expect(r2.ok).assertTrue();
    });

    it('50 倍全仓后超出总债务上限应拒绝', 0, () => {
      const t = newTradingAt(DIFF_HARD);
      t.setRules(makeRules(0, 0, 0, false));
      // 困难档本金 20 万、总债务上限 5 倍 = 100 万。
      // 50x 全仓：市值 1000 万，融资 980 万 > 上限 → 首笔就被拒。
      const r = t.buy(100, 100000, 0, 50);
      expect(r.ok).assertFalse();
      expect(r.message).assertContain('总债务上限');
      // 退一步：融资刚好卡在上限内的仓位可以成交
      // 市值 X，融资 = X × 49/50 ≤ 100 万 → X ≤ 102.04 万，取 1 万股 = 100 万
      const r2 = t.buy(100, 10000, 0, 50);
      expect(r2.ok).assertTrue();
      expect(t.debt <= HardDebtCap).assertTrue();
    });

    it('杠杆保证金不足应拒绝', 0, () => {
      const t = newTrading();
      t.setRules(makeRules(0, 0, 0, false));
      // 先花光大部分现金，再 2 倍杠杆买入
      t.buy(100, 9900, 0); // 花 99 万
      const r = t.buy(100, 2000, 0, 2); // 需要市值 20 万，保证金 10 万 > 剩余现金
      expect(r.ok).assertFalse();
      expect(r.message).assertContain('保证金不足');
    });

    it('净资产应为现金加持仓市值减负债，归零即爆仓', 0, () => {
      const t = newTrading();
      t.setRules(makeRules(0, 0, 0, false));
      t.borrow(AppConfig.MAX_LOAN);
      t.buy(100, 19000, 0, 1); // 现金 200 万，买 190 万
      expect(t.netAsset(100)).assertEqual(StartingCash + 1000000 - 1900000 + 1900000 - 1000000);
      // 价格跑到 40 时净资产为负
      expect(t.bankrupt(40)).assertTrue();
    });

    it('买卖应写入交易流水并计算已实现盈亏', 0, () => {
      const t = newTrading();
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

    it('胜率应按已结转盈亏的笔数统计', 0, () => {
      const t = newTrading();
      t.setRules(makeRules(0, 0, 0, false));
      t.buy(100, 200, 0);
      t.sell(120, 100, 0);   // 盈利
      t.sell(90, 100, 0);    // 亏损
      expect(t.winRate).assertEqual(0.5);
    });

    /*
     * 做空局的胜率：开空（卖）不算一笔「已结转盈亏」，
     * 平空（买回）才算。旧统计只数 side === '卖'，
     * 于是纯做空的局分母永远为 0、胜率恒显示 0%，
     * 而「6 笔开空 + 1 笔平仓」又会被算成 100%。
     */
    it('平空应计入胜率分母，开空不应计入', 0, () => {
      const t = newTrading();
      t.setRules(makeRules(0, 0, 0, true));
      t.sell(200, 100, 0);   // 开空：realized = 0
      expect(t.closedCount).assertEqual(0);
      expect(t.winRate).assertEqual(0);
      t.buy(150, 100, 0);    // 平空（买回），盈利 5000
      expect(t.closedCount).assertEqual(1);
      expect(t.winRate).assertEqual(1);
    });

    /*
     * 净资产已跌破强平线时不允许再用杠杆开新仓：
     * 强平后剩下的现金本来就低于这条线，放行融资会让下一根 K 线
     * 立刻二次强平，玩家反复亏手续费却什么都做不了（绞肉机）。
     * 自有资金（1 倍）仍要放行 —— 不给杠杆不等于不给翻本机会。
     */
    it('净资产低于强平线应禁止融资开仓，自有资金仍可买入', 0, () => {
      const t = newTrading();
      t.setRules(makeRules(0, 0, 0, false));
      t.buy(100, 9900, 0, 1);                 // 99 万建仓，剩 1 万现金
      expect(t.netAsset(4)).assertEqual(49600); // 休闲档强平线 5 万
      const lev = t.buy(4, 100, 0, 2);
      expect(lev.ok).assertFalse();
      expect(lev.message).assertContain('强平线');
      const cashBuy = t.buy(4, 100, 0, 1);
      expect(cashBuy.ok).assertTrue();
    });

    it('应按净值峰值跟踪最大回撤', 0, () => {
      const t = newTrading();
      t.setRules(makeRules(0, 0, 0, false));
      t.buy(100, 100, 0);
      t.updateNetTracking(100);   // 峰值 100 万
      expect(t.peakNet).assertEqual(StartingCash);
      expect(t.maxDrawdown).assertEqual(0);
      t.updateNetTracking(80);    // 净值 99.8 万，回撤 0.2%
      expect(t.maxDrawdown).assertEqual(0.002);
      t.updateNetTracking(100);   // 价格回来了，回撤保持峰值记录
      expect(t.maxDrawdown).assertEqual(0.002);
    });

    it('快照应带上流水与回撤，恢复后一致', 0, () => {
      const t = newTrading();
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
      const t = newTrading();
      t.setRules(makeRules(0, 0, 0, false));
      t.buy(100, 200, 0);
      t.updateNetTracking(50);
      t.reset();
      expect(t.tradeCount).assertEqual(0);
      expect(t.maxDrawdown).assertEqual(0);
      expect(t.cash).assertEqual(StartingCash);
    });

    it('应统计买卖笔数、最高杠杆与累计借款', 0, () => {
      // 要记录到 50 倍，只能在开放 50 倍的困难档跑（其他档会截断成上限值）
      const t = newTradingAt(DIFF_HARD);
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
      // 累计借款：困难档禁止借款，改用仍开放借款的休闲档单独验证这段
      const t2 = newTrading();
      t2.setRules(makeRules(0, 0, 0, false));
      t2.borrow(200000);
      t2.repay(200000);
      t2.borrow(100000);
      expect(t2.totalBorrowed).assertEqual(300000);
      // 重置后清零
      t2.reset();
      expect(t2.maxLeverageUsed).assertEqual(1);
      expect(t2.totalBorrowed).assertEqual(0);
    });

    it('多标的：各股票独立记账，现金共用', 0, () => {
      const t = newTrading();
      t.setRules(makeRules(0, 0, 0, true));
      t.enableMultiStock(['s1', 's2']);
      const r1 = t.buy(100, 100, 0, 1, 's1');
      const r2 = t.buy(50, 200, 0, 1, 's2');
      expect(r1.ok).assertTrue();
      expect(r2.ok).assertTrue();
      expect(t.shares('s1')).assertEqual(100);
      expect(t.shares('s2')).assertEqual(200);
      expect(t.cash).assertEqual(StartingCash - 10000 - 10000);
      expect(t.avgCost('s1')).assertEqual(100);
      expect(t.avgCost('s2')).assertEqual(50);
      t.sell(120, 100, 0, 's1');
      expect(t.shares('s1')).assertEqual(0);
      expect(t.shares('s2')).assertEqual(200);
      expect(t.tradeCount).assertEqual(3);
    });

    it('多标的：净资产合并计算多只股票市值', 0, () => {
      const t = newTrading();
      t.setRules(makeRules(0, 0, 0, true));
      t.enableMultiStock(['a', 'b']);
      t.buy(100, 100, 0, 1, 'a');
      t.buy(40, 100, 0, 1, 'b');
      const prices: Record<string, number> = {};
      prices['a'] = 200;
      prices['b'] = 50;
      t.setValuationPrices(prices);
      expect(t.netAsset(0)).assertEqual(StartingCash - 10000 - 4000 + 20000 + 5000);
    });

    it('多标的：快照与恢复保留各股票持仓', 0, () => {
      const t = newTrading();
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
      const t = newTrading();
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
      const t = newTrading();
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
      const t = newTrading();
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
      const t = newTrading();
      t.setRules(makeRules(0, 0, 0, false));
      t.borrow(100000);
      const debt: number = t.debt;
      const paid: number = t.settleDebt();
      expect(paid).assertEqual(debt);
      expect(t.debt).assertEqual(0);
      expect(t.cash).assertEqual(StartingCash);
    });

    it('settleDebt 现金不足时应核销剩余债务', 0, () => {
      const t = newTrading();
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
      const t = newTrading();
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
      // 休闲档：本金 100 万，普通借款上限 3 倍 = 300 万，总债务上限 15 倍 = 1500 万。
      // 两条约束里「可借 3 倍本金」永远比「留 1500 万债务空间」更紧，
      // 所以只靠普通借款没法把债务顶到上限附近 —— 必须叠加杠杆融资。
      const t = newTrading();
      t.setRules(makeRules(0, 0, 0, false));
      const debtCap: number = StartingCash * DIFFICULTIES[DIFF_EASY].maxDebtMultiple;
      const loanQuota: number = StartingCash * DIFFICULTIES[DIFF_EASY].maxLoanMultiple;

      // 先把普通借款额度用满（300 万），此时债务 300 万
      expect(t.borrow(loanQuota).ok).assertTrue();
      expect(t.loanAvailable).assertEqual(0);

      // 再用 10 倍杠杆建仓，让融资把总债务推向 1500 万上限：
      // 可用现金 400 万作保证金，10 倍可撑市值 4000 万，融资 3600 万远超上限，
      // 因此能成交的最大市值受「融资 ≤ 1200 万」约束 → 市值 ≈ 1333 万
      const r = t.buy(100, 12000, 0, 10); // 市值 1200 万，融资 1080 万
      expect(r.ok).assertTrue();
      // 债务 = 300 万借款 + 1080 万融资 = 1380 万，距上限只剩 120 万
      expect(t.debt <= debtCap).assertTrue();
      // 普通借款额度本来就是 0（已借满），再借必然被拒
      expect(t.borrow(1).ok).assertFalse();
      // 还掉一部分借款后，额度重新出现，但仍受总债务上限压制
      t.repay(loanQuota);
      const left: number = t.loanAvailable;
      expect(left >= 0).assertTrue();
      expect(left <= debtCap - t.debt).assertTrue();
    });

    it('强平清结算后净资产不应为负', 0, () => {
      const t = newTrading();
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