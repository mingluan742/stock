import { AppConfig } from '../config/AppConfig';
import { Result } from '../core/Result';
import { Account } from '../models/Account';
import { DifficultyConfig } from '../models/Difficulty';
import { MarketRuleConfig } from '../models/Scenario';
import { TradeRecord } from '../models/TradeRecord';
import { DifficultyService } from './DifficultyService';

/** 单只股票的持仓（多标的模式） */
interface Position {
  shares: number;
  cost: number;
  /** T+1：当日买入股数 */
  todayBought: number;
}

/** 账户快照（持久化 / 恢复用） */
export interface AccountSnapshot {
  cash: number;
  shares: number;
  cost: number;
  /**
   * 单标的模式「当日买入股数」（T+1 冻结用）。
   * 旧存档没有这个字段，按 0 恢复。
   */
  todayBought?: number;
  /**
   * 最近一个已计息的交易日。
   *
   * 必须随存档一起存：恢复后若把它清空，下一次 newDay() 会认为
   * 「日期前进了」，既重复计一次利息，又把 todayBought 清零 ——
   * 存档等于帮玩家解了 T+1 的冻。
   */
  lastDate?: string;
  loanPrincipal: number;
  leveragePrincipal: number;
  loanInterest: number;
  feeTotal: number;
  /** 交易流水（旧存档可能缺失） */
  records?: TradeRecord[];
  /** 净值峰值（旧存档可能缺失） */
  peak?: number;
  /** 最大回撤（旧存档可能缺失） */
  maxDrawdown?: number;
  /** 多标的：每只股票的持仓（旧存档缺失） */
  positions?: Record<string, Position>;
  /** 本局累计外部注资（旧存档缺失） */
  injected?: number;
}

/** 涨跌停判定容差：达到限制的 95% 视为封板 */
const LIMIT_TOLERANCE: number = 0.95;

/**
 * 交易服务（门面）：校验 + 记账
 * 按剧本规则生效：
 * - feeRate：买卖双边收取手续费
 * - tPlus：T+1 时当日买入不可卖出
 * - priceLimit：涨停买不进、跌停卖不出
 * - shortSell：允许先卖后买（负持仓）
 * 持仓成本统一记"总成本"，空头成本为负数，卖出/买入平仓时按均价结转
 */
export class TradingService {
  // 初始账户只是占位：真正本金在 setRules / reset 时按难度重建
  private account: Account = new Account(AppConfig.INIT_CASH);
  /** 本局难度参数（初始本金、利息、杠杆与借款上限都从这里取） */
  private diff: DifficultyConfig = DifficultyService.get();
  /**
   * 本局实际本金。
   *
   * 为什么不能直接用 diff.initCash：剧本点位差得远（1929 道指 381 点、
   * 2020 疫情 29551 点），一手成本从 3.8 万到 295 万，固定本金必然
   * 出现「一手都买不起」。真实本金 = 起点价 × 100 股 × 本档手数，
   * 在 setRules 时算好，强平线 / 债务上限 / 借款额度 / 收益率分母
   * 全部改成以它为准。
   */
  private runCash: number = 0;
  private rules: MarketRuleConfig = { priceLimit: 0, tPlus: 0, feeRate: 0, shortSell: false };
  /** 单标的模式的当日买入股数（T+1 用） */
  private todayBought: number = 0;
  private lastDate: string = '';
  private feeTotalValue: number = 0;
  /** 贷款本金（普通借款） */
  private loanPrincipal: number = 0;
  /** 杠杆融资本本 */
  private leveragePrincipal: number = 0;
  /** 累计未还利息 */
  private loanInterest: number = 0;
  /** 最近一次还款实际扣款金额（界面提示用，与扣款保持一致） */
  private lastRepayValue: number = 0;
  /** 交易流水 */
  private records: TradeRecord[] = [];
  /** 净值峰值（计算最大回撤） */
  private peakNetValue: number = 0;
  /** 最大回撤（0~1） */
  private maxDrawdownValue: number = 0;
  /** 本局用过的最高杠杆倍数（成就判定用） */
  private maxLeverageValue: number = 1;
  /** 本局累计借款金额（成就判定用） */
  private totalBorrowedValue: number = 0;
  /** 多标的：按股票 id 独立持仓；空 = 单标的模式 */
  private positions: Map<string, Position> | null = null;

  /** 多标的模式：启用按股票独立记账 */
  enableMultiStock(ids: string[]): void {
    this.positions = new Map<string, Position>();
    for (const id of ids) {
      this.positions.set(id, { shares: 0, cost: 0, todayBought: 0 });
    }
  }

  /** 当前股票的持仓（单标的模式返回主账户） */
  private pos(stockId: string | null): Position {
    if (this.positions !== null && stockId !== null) {
      const p: Position | undefined = this.positions.get(stockId);
      if (p !== undefined) {
        return p;
      }
    }
    // 单标的：借用主账户的仓位（用包装对象避免改 Account）
    if (this.singlePos === null) {
      this.singlePos = { shares: this.account.shares, cost: this.account.cost, todayBought: this.todayBought };
    }
    return this.singlePos;
  }

  private singlePos: Position | null = null;

  /**
   * 交易闸门：本局结束（手动/剧本播完/爆仓）后必须关掉。
   *
   * 为什么放在服务层而不是只在界面上 disable 按钮：
   * 对局结束后行情停在最后一根 K 线，净资产已经定格并写进战绩。
   * 此时只要还能下单一笔，玩家就能拿「已知的终局价格」稳赚，
   * 战绩与排行榜都会被污染。界面是三道口子（展开态、收起态、一键平仓），
   * 任何一处漏写 disable 都会失守 —— 服务层兜底才关得住。
   */
  private closed: boolean = false;

  /** 关闭本局交易（结束时调用） */
  closeTrading(): void {
    this.closed = true;
  }

  /** 重新开闸（开新一局时调用，不动账户数据） */
  openTrading(): void {
    this.closed = false;
  }

  /** 本局是否已关闭交易 */
  isClosed(): boolean {
    return this.closed;
  }

  /** 下单前的统一校验：返回 null 表示放行 */
  private guardClosed(): string | null {
    return this.closed ? '本局已结束，不能再交易' : null;
  }

  /** 把孥位写回主账户（单标的模式专用） */
  private syncSingle(): void {
    if (this.positions === null && this.singlePos !== null) {
      this.account.shares = this.singlePos.shares;
      this.account.cost = this.singlePos.cost;
      this.todayBought = this.singlePos.todayBought;
    }
  }

  /** 切换剧本规则并重置账户 */
  /**
   * 设定本局规则并重建账户。
   *
   * @param startPrice 剧本起点价；给了就按「价格 × 100 股 × lots」算本局本金
   * @param lots       本档给几手；0 表示拿不到行情，回落到 diff.initCash
   */
  setRules(rules: MarketRuleConfig, startPrice: number = 0, lots: number = 0): void {
    this.rules = rules;
    if (startPrice > 0 && lots > 0) {
      this.runCash = startPrice * 100 * lots;
    } else {
      this.runCash = this.diff.initCash;
    }
    this.reset();
  }

  /** 按存档里的本金恢复：老存档没有这个字段时保持 setRules 算出的值 */
  setRunCash(v: number): void {
    if (v > 0) {
      this.runCash = v;
    }
  }

  /**
   * 切换本局难度：同步刷新本金 / 利息 / 杠杆与借款上限。
   *
   * 顺序约定：**必须在 load 剧本、reset 账户之前调用**。
   * DifficultyService 是全局单例，这里做一次本地缓存，避免每日计息时
   * 反复跨模块取值（计息跑在每几百毫秒一次的主循环里，能省则省）。
   */
  setDifficulty(index: number): void {
    DifficultyService.setIndex(index);
    this.diff = DifficultyService.get();
  }

  /** 行情推进到新交易日：重置 T+1 计数，并对贷款计息（复利） */
  newDay(date: string): void {
    // 仅当日期真正前进时才计息：日期格式统一为 yyyy-MM-dd，字典序即时间序，
    // 可避免同一交易日重复推进、或异常回退导致的重复计息
    if (date > this.lastDate) {
      this.lastDate = date;
      this.todayBought = 0;
      if (this.singlePos !== null) {
        this.singlePos.todayBought = 0;
      }
      if (this.positions !== null) {
        for (const id of this.positions.keys()) {
          const p: Position = this.positions.get(id) as Position;
          p.todayBought = 0;
        }
      }
      const principalAndInterest: number = this.loanPrincipal + this.leveragePrincipal + this.loanInterest;
      if (principalAndInterest > 0) {
        this.loanInterest += principalAndInterest * this.dailyRate;
      }
    }
  }

  /** 借入资金（计入债务，现金立即到账） */
  borrow(amount: number): Result<Account> {
    // 局终闸门必须排在最前：否则剧本播完后还能借一笔现金，
    // 净资产凭空多出一笔「不用还的」钱（借了就有现金、债务却进了已定格的对局）
    const closedMsg: string | null = this.guardClosed();
    if (closedMsg !== null) {
      return Result.fail<Account>(closedMsg);
    }
    if (amount <= 0) {
      return Result.fail<Account>('借款金额必须大于 0');
    }
    // 困难档整档关闭借款通道：这里必须挡在金额校验之前，
    // 否则界面即便误传了金额也会被「超出可借额度（剩余 0）」这种含混提示糊过去
    if (!this.diff.loanAllowed) {
      return Result.fail<Account>(`${this.diff.name}难度不开放借款`);
    }
    if (amount > this.loanAvailable) {
      return Result.fail<Account>(`超出可借额度（剩余 ${Math.round(this.loanAvailable)}）`);
    }
    // 与杠杆融资共用同一总债务上限，避免两套额度叠加出超额负债
    if (this.debt + amount > this.initCash * this.diff.maxDebtMultiple) {
      return Result.fail<Account>('借款后总债务超出上限');
    }
    this.account.cash += amount;
    this.loanPrincipal += amount;
    this.totalBorrowedValue += amount;
    return Result.success(this.account);
  }

  /**
   * 外部注资：玩家自己从口袋掏钱追加保证金。
   *
   * 与 borrow 的关键区别：**不计入债务、不产生利息**。
   * 这笔钱是玩家追加的本金，净资产会真正上升（现金 +N，债务不变）。
   *
   * 为什么不能用「用可用余额还债」代替：现金和债务同时 -N，
   * 净资产纹丝不动，等于白折腾。只有外部注入新资金才救得了。
   */
  injectCash(amount: number): Result<Account> {
    if (amount <= 0) {
      return Result.fail<Account>('注资金额必须大于 0');
    }
    if (this.closed) {
      return Result.fail<Account>('本局已结束，不能再交易');
    }
    this.account.cash += amount;
    this.injectedTotalValue += amount;
    return Result.success(this.account);
  }

  /** 本局累计外部注资（收益率基数计算用） */
  private injectedTotalValue: number = 0;

  get injectedTotal(): number {
    return this.injectedTotalValue;
  }

  /**
   * 还款：现金扣减，按「先息后本」顺序冲抵：利息 → 杠杆融资 → 普通借款
   * 返回成功后可用 lastRepayAmount 读取实际扣款额（可能小于输入值）
   */
  repay(amount: number): Result<Account> {
    // 与借入、买入一致：局终之后资金面不能再动
    const closedMsg: string | null = this.guardClosed();
    if (closedMsg !== null) {
      return Result.fail<Account>(closedMsg);
    }
    if (amount <= 0) {
      return Result.fail<Account>('还款金额必须大于 0');
    }
    if (this.debt <= 0) {
      return Result.fail<Account>('当前没有贷款');
    }
    // 先按「实际可还额」校验现金，避免用户输入超额时提示金额与实扣不一致
    const actual: number = Math.min(amount, this.debt);
    if (actual > this.account.cash) {
      return Result.fail<Account>(`现金不足，最多可还 ${Math.round(this.account.cash)}`);
    }
    this.account.cash -= actual;
    let remain: number = actual;
    // 先结清利息，防止利息长期滚存还不到
    const payInt: number = Math.min(remain, this.loanInterest);
    this.loanInterest -= payInt;
    remain -= payInt;
    const payLev: number = Math.min(remain, this.leveragePrincipal);
    this.leveragePrincipal -= payLev;
    remain -= payLev;
    const payLoan: number = Math.min(remain, this.loanPrincipal);
    this.loanPrincipal -= payLoan;
    remain -= payLoan;
    if (this.loanInterest < 0) {
      this.loanInterest = 0;
    }
    this.lastRepayValue = actual;
    return Result.success(this.account);
  }

  /**
   * 买入：涨停封板不可买
   *
   * leverage > 1 走融资买入：自有现金只出保证金，缺口由系统融资。
   * 这笔钱**是真实负债** —— 计入负债栏、按年化利率每日计息、可提前还款，
   * 与现实券商融资完全同口径。界面必须先弹窗告知借多少、日息多少，
   * 玩家确认后才调用本方法（见 TradeView.confirmBuy）。
   *
   * stockId：多标的模式指定目标股票，单标的传 null
   */
  buy(price: number, qty: number, dayRatio: number, leverage: number = 1, stockId: string | null = null): Result<Account> {
    const closedMsg: string | null = this.guardClosed();
    if (closedMsg !== null) {
      return Result.fail<Account>(closedMsg);
    }
    if (price <= 0) {
      return Result.fail<Account>('行情未就绪');
    }
    if (qty <= 0) {
      return Result.fail<Account>('数量必须大于 0');
    }
    if (this.rules.priceLimit > 0 && dayRatio >= this.rules.priceLimit * LIMIT_TOLERANCE) {
      return Result.fail<Account>('涨停封板，买不进');
    }
    const amount: number = price * qty;
    const fee: number = amount * this.rules.feeRate;

    if (leverage <= 1) {
      if (this.account.cash < amount + fee) {
        return Result.fail<Account>('现金不足（含手续费）');
      }
    } else {
      // 杠杆 = 融资买入（与现实券商一致）：
      // 自有资金只出保证金，缺口由系统替你融资，计入负债、按年化利率每日计息，
      // 可随时在贷款面板提前还款；平仓所得优先抵扣这笔负债。
      const lev: number = Math.min(leverage, this.diff.maxLeverage);
      // 与下单确认弹窗共用同一公式，避免「弹窗说借 90 万、实际记 90.3 万」
      const borrowAmt: number = this.plannedBorrow(price, qty, leverage);
      const margin: number = amount - borrowAmt;
      if (this.account.cash < margin + fee) {
        return Result.fail<Account>(`保证金不足，需保证金 ${Math.round(margin)} + 手续费 ${Math.round(fee)}`);
      }
      // 总债务上限的基数只能算「杠杆融资」那部分：
      // 用 this.debt（含普通借款与利息）会把已借的周转资金重复计入，
      // 还款时又会出现「还了钱却还是不给融资」的错位
      if (this.leveragePrincipal + borrowAmt > this.initCash * this.diff.maxDebtMultiple) {
        return Result.fail<Account>('融资金额超出总债务上限');
      }
      // 净资产已在强平线之下时禁止再加杠杆。
      // 强平后剩下的现金本来就低于这条线，此时若放行融资买入，
      // 下一根 K 线会立刻二次强平 —— 玩家反复亏手续费却什么都做不了（绞肉机）。
      // 自有资金（leverage <= 1）仍然放行：不给杠杆不等于不给翻本机会。
      if (this.netAsset(price) - fee <= this.liquidateLine) {
        return Result.fail<Account>(`净资产已低于强平线 ¥${Math.round(this.liquidateLine)}，只能使用自有资金交易`);
      }
      // 上面三道校验全过之后才记「用过的最高杠杆」。
      // 之前先记账再校验，一笔被拒的融资单也会留下记录，
      // 成就「用过 XX 倍杠杆」与结算页的最高杠杆会双双虚高。
      if (lev > this.maxLeverageValue) {
        this.maxLeverageValue = lev;
      }
      this.account.cash += borrowAmt;
      this.leveragePrincipal += borrowAmt;
    }

    const p: Position = this.pos(stockId);
    // 若当前是空头，先按均价平空，剩余部分转为多头
    const closeQty: number = Math.min(qty, Math.max(0, -p.shares));
    const openQty: number = qty - closeQty;
    const shortAvg: number = p.shares === 0 ? 0 : p.cost / p.shares;
    if (closeQty > 0) {
      p.cost += shortAvg * closeQty;
    }
    if (openQty > 0) {
      p.cost += price * openQty;
    }
    this.account.cash -= amount + fee;
    p.shares += qty;
    if (p.shares === 0) {
      p.cost = 0;
    }

    // T+1：只有开多方向计入今日买入
    if (this.rules.tPlus === 1 && openQty > 0) {
      p.todayBought += openQty;
    }
    this.feeTotalValue += fee;
    // 平空部分已实现盈亏
    const realized: number = closeQty > 0 ? (shortAvg - price) * closeQty : 0;
    this.records.push({
      date: this.lastDate,
      side: '买',
      price: price,
      qty: qty,
      fee: fee,
      amount: amount,
      realized: realized,
      stockId: stockId === null ? '' : stockId
    });
    this.syncSingle();
    return Result.success(this.account);
  }

  /** 卖出：跌停封板不可卖，持仓/T+1/做空规则校验 */
  sell(price: number, qty: number, dayRatio: number, stockId: string | null = null): Result<Account> {
    const closedMsg: string | null = this.guardClosed();
    if (closedMsg !== null) {
      return Result.fail<Account>(closedMsg);
    }
    if (price <= 0) {
      return Result.fail<Account>('行情未就绪');
    }
    if (qty <= 0) {
      return Result.fail<Account>('数量必须大于 0');
    }
    if (this.rules.priceLimit > 0 && dayRatio <= -this.rules.priceLimit * LIMIT_TOLERANCE) {
      return Result.fail<Account>('跌停封板，卖不出');
    }

    const p: Position = this.pos(stockId);
    if (!this.rules.shortSell) {
      // 不可做空：只能卖已有持仓，且 T+1 下当日买入部分冻结
      let sellable: number = p.shares;
      if (this.rules.tPlus === 1) {
        sellable = sellable - p.todayBought;
      }
      if (qty > Math.max(0, sellable)) {
        if (this.rules.tPlus === 1 && p.todayBought > 0 && p.shares >= qty) {
          return Result.fail<Account>('T+1：今日买入的仓位不可卖出');
        }
        return Result.fail<Account>('持仓不足');
      }
    }

    const amount: number = price * qty;
    const fee: number = amount * this.rules.feeRate;
    // 多头部分按均价结转成本，超出部分转为空头按卖出价记成本
    const closeQty: number = Math.min(qty, Math.max(0, p.shares));
    const openQty: number = qty - closeQty;
    // 新开空头的敞口上限：做空市值 ≤ 净资产 × 最大杠杆（多标的按选中股票的现价折算）
    if (openQty > 0) {
      const cap: number = this.netAsset(price) * this.diff.maxLeverage;
      if (openQty * price > cap) {
        return Result.fail<Account>(`做空规模超出净资产 ${this.diff.maxLeverage} 倍上限`);
      }
    }
    const longAvg: number = p.shares === 0 ? 0 : p.cost / p.shares;
    if (closeQty > 0) {
      p.cost -= longAvg * closeQty;
    }
    if (openQty > 0) {
      p.cost -= price * openQty;
    }
    this.account.cash += amount - fee;
    p.shares -= qty;
    if (p.shares === 0) {
      p.cost = 0;
    }
    this.feeTotalValue += fee;
    // 平多部分已实现盈亏（相对持仓均价）
    const realized: number = closeQty > 0 ? (price - longAvg) * closeQty : 0;
    this.records.push({
      date: this.lastDate,
      side: '卖',
      price: price,
      qty: qty,
      fee: fee,
      amount: amount,
      realized: realized,
      stockId: stockId === null ? '' : stockId
    });
    this.syncSingle();
    return Result.success(this.account);
  }

  get cash(): number {
    return this.account.cash;
  }

  /** 选中股票的持仓股数（多标的传 stockId） */
  shares(stockId: string | null = null): number {
    return this.pos(stockId).shares;
  }

  /** 选中股票的持仓均价（空头时为卖出均价） */
  avgCost(stockId: string | null = null): number {
    const p: Position = this.pos(stockId);
    if (p.shares === 0) {
      return 0;
    }
    return p.cost / p.shares;
  }

  /** 选中股票的浮动盈亏 */
  pnl(price: number, stockId: string | null = null): number {
    const p: Position = this.pos(stockId);
    const avg: number = p.shares === 0 ? 0 : p.cost / p.shares;
    return (price - avg) * p.shares;
  }

  /** 选中股票的可卖数量（受 T+1 限制） */
  sellableShares(stockId: string | null = null): number {
    const p: Position = this.pos(stockId);
    let s: number = p.shares;
    if (this.rules.tPlus === 1) {
      s = s - p.todayBought;
    }
    return Math.max(0, s);
  }

  /** 当前现金最多可买股数（按整手 100 股，含手续费；leverage 为杠杆倍数） */
  maxBuyable(price: number, leverage: number = 1): number {
    if (price <= 0) {
      return 0;
    }
    let lev: number = leverage;
    if (lev < 1) {
      lev = 1;
    }
    if (lev > this.diff.maxLeverage) {
      lev = this.diff.maxLeverage;
    }
    const budget: number = this.account.cash * lev;
    const perShare: number = price * (1 + this.rules.feeRate);
    const qty: number = Math.floor(budget / perShare / 100) * 100;
    return qty > 0 ? qty : 0;
  }

  /**
   * 本次买入将由系统融资的金额（纯计算，不改任何状态）。
   *
   * 界面在下单前拿它显示「本次将借入 X 元、日息 Y 元」，
   * 玩家确认后才真正下单 —— 这就是「贷款只能手动」的落地方式：
   * 没经过确认的融资不会发生。
   */
  plannedBorrow(price: number, qty: number, leverage: number): number {
    if (price <= 0 || qty <= 0) {
      return 0;
    }
    let lev: number = leverage;
    if (lev < 1) {
      lev = 1;
    }
    if (lev > this.diff.maxLeverage) {
      lev = this.diff.maxLeverage;
    }
    if (lev <= 1) {
      return 0;
    }
    const amount: number = price * qty;
    return amount - amount / lev;
  }

  /** 本次融资的每日利息（按当前难度年化 / 250 个交易日） */
  plannedDailyInterest(borrow: number): number {
    return borrow * this.dailyRate;
  }

  /** 累计手续费 */
  get feeTotal(): number {
    return this.feeTotalValue;
  }

  /** 交易流水 */
  get tradeRecords(): TradeRecord[] {
    return this.records;
  }

  /** 成交笔数 */
  get tradeCount(): number {
    return this.records.length;
  }

  /** 买入成交笔数 */
  get buyCount(): number {
    let n: number = 0;
    for (const r of this.records) {
      if (r.side === '买') {
        n += 1;
      }
    }
    return n;
  }

  /** 卖出成交笔数 */
  get sellCount(): number {
    let n: number = 0;
    for (const r of this.records) {
      if (r.side === '卖') {
        n += 1;
      }
    }
    return n;
  }

  /** 本局用过的最高杠杆倍数 */
  get maxLeverageUsed(): number {
    return this.maxLeverageValue;
  }

  /** 本局累计借款金额 */
  get totalBorrowed(): number {
    return this.totalBorrowedValue;
  }

  /**
   * 胜率：盈利的平仓笔数 / 平仓笔数。
   *
   * 不能按 `side === '卖'` 统计 —— 平空（买回）也是平仓，
   * 只数卖单会把做空那一半的盈亏整段漏掉，纯做空的局胜率恒为 0。
   * 开仓笔的 realized 恒为 0，只有平仓笔（含强平）才有值，
   * 所以按 realized 区分「这一笔是否结转了盈亏」最稳。
   */
  get winRate(): number {
    const closes: number = this.closedCount;
    if (closes === 0) {
      return 0;
    }
    let wins: number = 0;
    for (const r of this.records) {
      if (r.realized > 0) {
        wins += 1;
      }
    }
    return wins / closes;
  }

  /** 平仓笔数（含平多、平空与强平），胜率的分母 */
  get closedCount(): number {
    let n: number = 0;
    for (const r of this.records) {
      if (r.realized !== 0) {
        n += 1;
      }
    }
    return n;
  }

  /**
   * 实时更新净值峰值与最大回撤（每个交易日调用）。
   *
   * 回撤封顶 100%：净资产为负时 (peak - net) / peak 会超过 1，
   * 结算页就会显示「最大回撤 137%」——回撤的定义是「从峰值跌到归零」，
   * 亏掉的钱再多也只能亏完本金。
   */
  updateNetTracking(price: number): void {
    const net: number = this.netAsset(price);
    if (this.peakNetValue === 0 || net > this.peakNetValue) {
      this.peakNetValue = net;
    }
    if (this.peakNetValue > 0) {
      const dd: number = Math.min(1, (this.peakNetValue - net) / this.peakNetValue);
      if (dd > this.maxDrawdownValue) {
        this.maxDrawdownValue = dd;
      }
    }
  }

  /** 最大回撤（0~1） */
  get maxDrawdown(): number {
    return this.maxDrawdownValue;
  }

  /** 净值峰值 */
  get peakNet(): number {
    return this.peakNetValue;
  }

  /** 恢复流水与回撤统计（继续上一局用） */
  restoreStats(list: TradeRecord[], peak: number, dd: number): void {
    this.records = list;
    this.peakNetValue = peak;
    this.maxDrawdownValue = dd;
  }

  /** 当前债务总额（本金 + 利息，含杠杆融资） */
  get debt(): number {
    return this.loanPrincipal + this.leveragePrincipal + this.loanInterest;
  }

  /** 未还本金（普通借款 + 杠杆融资） */
  get debtPrincipal(): number {
    return this.loanPrincipal + this.leveragePrincipal;
  }

  /** 杠杆融资本金 */
  get leverageDebt(): number {
    return this.leveragePrincipal;
  }

  /** 累计利息 */
  get debtInterest(): number {
    return this.loanInterest;
  }

  /** 每个交易日将新增的利息（按当前本息合计估算） */
  get dailyInterest(): number {
    return this.debt * this.dailyRate;
  }

  /** 当前难度的日利率（年化 / 250 个交易日） */
  get dailyRate(): number {
    return this.diff.annualRate / 250;
  }

  /** 本局实际本金 —— 收益率、预警线、强平线、债务上限都以它为基数 */
  get initCash(): number {
    return this.runCash > 0 ? this.runCash : this.diff.initCash;
  }

  /** 当前难度的杠杆上限 */
  get maxLeverage(): number {
    return this.diff.maxLeverage;
  }

  /** 当前难度的爆仓预警线（金额） */
  get warnLine(): number {
    return this.initCash * this.diff.warnRatio;
  }

  /** 当前难度的强制平仓线（金额） */
  get liquidateLine(): number {
    return this.initCash * this.diff.liquidateRatio;
  }

  /** 最近一次还款实际扣款金额（界面提示用） */
  get lastRepayAmount(): number {
    return this.lastRepayValue;
  }

  /** 剩余可借额度：同时受「普通借款上限」与「总债务上限」约束，两者随难度变化 */
  /** 当前难度是否开放借款（关闭时可用额度恒为 0） */
  get loanEnabled(): boolean {
    return this.diff.loanAllowed;
  }

  get loanAvailable(): number {
    // 困难档直接封额度：不给 0.8 倍这种「小额借款」的模糊空间，
    // 界面上一眼看到 0 比看到一个可借小数更清楚
    if (!this.diff.loanAllowed) {
      return 0;
    }
    const byLoanQuota: number = this.initCash * this.diff.maxLoanMultiple - this.loanPrincipal;
    const byDebtCap: number = this.initCash * this.diff.maxDebtMultiple - this.debt;
    const left: number = Math.min(byLoanQuota, byDebtCap);
    return left > 0 ? left : 0;
  }

  /** 净资产 = 现金 + 持仓市值 - 债务（多标的：传每只股票的「股数×现价」数组） */
  netAsset(price: number, stockId: string | null = null): number {
    let marketValue: number = 0;
    if (this.positions !== null) {
      // 多标的：调用方先 setValuationPrices 或直接传入各股票行情
      for (const id of this.positions.keys()) {
        const p: Position = this.positions.get(id) as Position;
        const px: number | undefined = this.valuationPrices.get(id);
        marketValue += p.shares * (px === undefined ? price : px);
      }
    } else {
      marketValue = this.pos(null).shares * price;
    }
    return this.account.cash + marketValue - this.debt;
  }

  /**
   * 维持担保比例 =（现金 + 持仓市值）/ 负债，与现实券商的维保比例同义。
   * 没有负债时返回 -1（表示「无穷大」，界面显示为「—」）。
   * 券商的追保线通常是 130%，这里只作为参考指标展示，
   * 实际强平仍按各档的 liquidateRatio 执行（难度调参依赖它，不轻易改口径）。
   */
  maintenanceRatio(price: number, stockId: string | null = null): number {
    const debt: number = this.debt;
    if (debt <= 0) {
      return -1;
    }
    let marketValue: number = 0;
    if (this.positions !== null) {
      for (const id of this.positions.keys()) {
        const p: Position = this.positions.get(id) as Position;
        const px: number | undefined = this.valuationPrices.get(id);
        marketValue += p.shares * (px === undefined ? price : px);
      }
    } else {
      marketValue = this.pos(stockId).shares * price;
    }
    return (this.account.cash + marketValue) / debt;
  }

  /** 多标的：更新每只股票的估值价（每个交易日推进时调用） */
  setValuationPrices(prices: Record<string, number>): void {
    this.valuationPrices = new Map<string, number>();
    const keys: string[] = Object.keys(prices);
    for (const k of keys) {
      this.valuationPrices.set(k, prices[k]);
    }
  }

  private valuationPrices: Map<string, number> = new Map<string, number>();

  /** 估值用：某股票当前价（多标的未设置时返回 fallback） */
  valuationPriceOf(stockId: string, fallback: number): number {
    const px: number | undefined = this.valuationPrices.get(stockId);
    return px === undefined ? fallback : px;
  }

  /** 是否已爆仓（净资产 <= 0） */
  bankrupt(price: number): boolean {
    return this.netAsset(price) <= 0;
  }

  /**
   * 强制平仓（维护保证金强平）：无视涨跌停、T+1 与可卖限制，按现价全部结清
   * @param price 现价
   * @param stockId 目标股票（单标的传 null）
   * @returns 是否发生了平仓
   */
  forceClose(price: number, stockId: string | null = null): boolean {
    if (price <= 0) {
      return false;
    }
    const p: Position = this.pos(stockId);
    if (p.shares === 0) {
      return false;
    }
    if (p.shares > 0) {
      const qty: number = p.shares;
      const amount: number = price * qty;
      const fee: number = amount * this.rules.feeRate;
      const longAvg: number = p.cost / p.shares;
      this.account.cash += amount - fee;
      this.feeTotalValue += fee;
      this.records.push({
        date: this.lastDate,
        side: '卖',
        price: price,
        qty: qty,
        fee: fee,
        amount: amount,
        realized: (price - longAvg) * qty,
        stockId: stockId === null ? '' : stockId
      });
    } else {
      const qty: number = -p.shares;
      const amount: number = price * qty;
      const fee: number = amount * this.rules.feeRate;
      const shortAvg: number = p.cost / p.shares;
      this.account.cash -= amount + fee;
      this.feeTotalValue += fee;
      this.records.push({
        date: this.lastDate,
        side: '买',
        price: price,
        qty: qty,
        fee: fee,
        amount: amount,
        realized: (shortAvg - price) * qty,
        stockId: stockId === null ? '' : stockId
      });
    }
    p.shares = 0;
    p.cost = 0;
    p.todayBought = 0;
    this.syncSingle();
    return true;
  }

  /**
   * 强制平仓后的债务清结算：应在持仓全部清零后调用。
   * 用现有现金一次性偿还全部债务（利息 → 杠杆融资 → 普通借款）；
   * 现金不足以覆盖时全额抵偿，剩余债务作坏账核销（避免残留负债继续计息）。
   * @returns 实际以现金偿还的金额
   */
  settleDebt(): number {
    const total: number = this.debt;
    if (total <= 0) {
      return 0;
    }
    // 现金可能因做空亏损为负，此时按 0 计，不反向增加现金
    const cash: number = Math.max(0, this.account.cash);
    const paid: number = Math.min(cash, total);
    this.account.cash -= paid;
    this.loanInterest = 0;
    this.leveragePrincipal = 0;
    this.loanPrincipal = 0;
    return paid;
  }

  /** 重开剧本时重置账户（本金 = 本局按起点价算出的 runCash） */
  reset(): void {
    // 新一局必须把交易闸门重新打开，否则重开会一直下不了单
    this.closed = false;
    this.account = new Account(this.initCash);
    this.todayBought = 0;
    this.lastDate = '';
    this.feeTotalValue = 0;
    this.loanPrincipal = 0;
    this.leveragePrincipal = 0;
    this.loanInterest = 0;
    this.lastRepayValue = 0;
    this.records = [];
    this.peakNetValue = 0;
    this.maxDrawdownValue = 0;
    this.maxLeverageValue = 1;
    this.totalBorrowedValue = 0;
    this.injectedTotalValue = 0;
    this.positions = null;
    this.singlePos = null;
    this.valuationPrices = new Map<string, number>();
  }

  /** 导出账户快照（持久化用） */
  snapshot(): AccountSnapshot {
    const main: Position = this.pos(null);
    const snap: AccountSnapshot = {
      cash: this.account.cash,
      shares: main.shares,
      cost: main.cost,
      // todayBought / lastDate 必须一起存：存档恢复后若把它们清掉，
      // 下一次 newDay() 会当成「换了新的一天」，把 T+1 冻结直接解掉
      todayBought: this.positions === null ? this.todayBought : 0,
      lastDate: this.lastDate,
      loanPrincipal: this.loanPrincipal,
      leveragePrincipal: this.leveragePrincipal,
      loanInterest: this.loanInterest,
      feeTotal: this.feeTotalValue,
      records: this.records,
      peak: this.peakNetValue,
      maxDrawdown: this.maxDrawdownValue,
      injected: this.injectedTotalValue
    };
    if (this.positions !== null) {
      const map: Record<string, Position> = {};
      for (const id of this.positions.keys()) {
        const p: Position = this.positions.get(id) as Position;
        map[id] = { shares: p.shares, cost: p.cost, todayBought: p.todayBought };
      }
      snap.positions = map;
    }
    return snap;
  }

  /** 从快照恢复账户（继续上一局用，兼容不含流水字段的旧存档） */
  restore(s: AccountSnapshot): void {
    this.reset();
    this.account.cash = s.cash;
    this.loanPrincipal = s.loanPrincipal;
    this.leveragePrincipal = s.leveragePrincipal === undefined ? 0 : s.leveragePrincipal;
    this.loanInterest = s.loanInterest;
    this.feeTotalValue = s.feeTotal;
    this.records = s.records === undefined ? [] : s.records;
    this.peakNetValue = s.peak === undefined ? 0 : s.peak;
    this.maxDrawdownValue = s.maxDrawdown === undefined ? 0 : s.maxDrawdown;
    // 注资总额必须跟着存档走：读档后 saveRecord 还要用它算收益率基数，
    // 否则重开 App 继续玩会让「已追加的保证金」凭空消失、收益率被虚高。
    this.injectedTotalValue = s.injected === undefined ? 0 : s.injected;
    // T+1 冻结与最近交易日一起恢复（旧存档缺字段时按「无冻结」处理）
    this.todayBought = s.todayBought === undefined ? 0 : s.todayBought;
    if (s.positions !== undefined) {
      const ids: string[] = Object.keys(s.positions);
      this.positions = new Map<string, Position>();
      for (const id of ids) {
        const p = s.positions[id];
        // 旧存档的仓位上没有 todayBought，读到 undefined 时按 0 处理
        const tb: number = p.todayBought > 0 ? p.todayBought : 0;
        this.positions.set(id, { shares: p.shares, cost: p.cost, todayBought: tb });
      }
    } else {
      // 单标的旧存档：恢复到主仓位
      this.singlePos = { shares: s.shares, cost: s.cost, todayBought: this.todayBought };
      this.syncSingle();
    }
    this.lastDate = s.lastDate === undefined ? '' : s.lastDate;
  }
}