import { AppConfig } from '../config/AppConfig';
import { RatePoint, RateSeries, RateService } from '../services/RateService';
import { DifficultyService } from '../services/DifficultyService';
import { DifficultyConfig } from '../models/Difficulty';

/** 快捷区间 */
interface QuickRange {
  label: string;
  days: number;
}

const QUICK: QuickRange[] = [
  { label: '30天', days: 30 },
  { label: '90天', days: 90 },
  { label: '半年', days: 182 },
  { label: '一年', days: 365 }
];

/** 杠杆刻度（与股市页同一组，按本档上限裁剪） */
const LEVERAGE_TICKS: number[] = [1, 10, 20, 30, 40, 50];

/** 平仓比例快捷键：f 为占可平数量的比例，1 即全部 */
interface CloseTick {
  label: string;
  f: number;
}

const CLOSE_TICKS: CloseTick[] = [
  { label: '1/4', f: 0.25 },
  { label: '1/3', f: 1 / 3 },
  { label: '1/2', f: 0.5 },
  { label: '全部', f: 1 }
];

/**
 * 汇率走势页（历史回放 + 保证金交易）：
 * - 数据源：欧洲央行参考汇率（frankfurter 公开接口），真实数据、免 Key
 * - 回放：进页面停在区间第一天，点播放后**一个 tick 走一个交易日**，
 *   一次就是一天，不做日内插值 —— 图上的每个点都是真实收盘价
 * - 交易：面板与股市页同构（保证金 + 杠杆 + 平仓数量 + 手续费 + 融资计息），
 *   但汇率的持仓单位是外币，走独立的保证金账户，不与股市账户混算
 */
@Component
export struct RateView {
  /** 返回主界面 */
  onBack: () => void = () => {};

  @State base: string = 'USD';
  @State activeDays: number = 90;
  @State startText: string = '';
  @State endText: string = '';
  @State loading: boolean = false;
  @State errorText: string = '';

  // ===== 行情回放 =====
  /** 当前停在区间第几个点（0 起） */
  @State playIndex: number = 0;
  /** 区间总交易日数 */
  @State totalDays: number = 0;
  /** 是否正在自动推进 */
  @State playing: boolean = false;

  // ===== 盘口数值 =====
  @State rateText: string = '--';
  @State changeText: string = '';
  @State up: boolean = true;
  @State openText: string = '--';
  @State highText: string = '--';
  @State lowText: string = '--';
  @State volText: string = '--';
  @State countText: string = '';
  @State dateText: string = '--';

  // ===== 保证金账户 =====
  /** 可用现金（元）：保证金与手续费从里扣，平仓后回到这里 */
  @State tradeCash: number = AppConfig.INIT_CASH;
  /** 持仓数量（外币，正=多头 负=空头） */
  @State tradeShares: number = 0;
  /** 开仓均价 */
  @State tradeAvg: number = 0;
  /** 当前锁定的保证金（元） */
  @State tradeMargin: number = 0;
  /** 对应这笔持仓的融资额（元），按日计息 */
  @State tradeDebt: number = 0;
  /** 已累计支付的利息（元） */
  @State interestPaid: number = 0;
  @State interestText: string = '';

  // ===== 下单面板 =====
  @State orderExpanded: boolean = false;
  @State marginText: string = '50000';
  @State leverage: number = 1;
  @State closeQtyText: string = '';
  @State closeMaxQty: number = 0;
  @State positionDir: number = 0;
  @State notionalText: string = '0';
  @State feePreviewText: string = '0';
  @State riskText: string = '--';
  @State debtText: string = '';
  @State buyBtnText: string = '做多';
  @State sellBtnText: string = '做空';
  @State tradeTip: string = '';

  // 日期选择弹层
  @State pickerOpen: boolean = false;
  @State pickerIsStart: boolean = true;
  @State pickerDate: Date = new Date();
  @State pickTip: string = '';

  private startDate: Date = new Date();
  private endDate: Date = new Date();
  private points: RatePoint[] = [];
  /**
   * 加载序号：切货币对 / 切区间会连发多个网络请求，
   * 先发的可能后到。只认「最后一次发起」的那个结果，
   * 否则一次快速连点就会把旧标的的数据盖到新标的上。
   */
  private loadSeq: number = 0;
  private diff: DifficultyConfig = DifficultyService.get();
  private timer: number = -1;
  /** 打开日期弹层前是否在播：取消时不动，确认后数据回来再接着播 */
  private resumeAfterPicker: boolean = false;
  /** 上一次真正推进的时间戳：给 tick 做时间节流，防定时器补发连跳 */
  private lastTickAt: number = 0;
  private settings: RenderingContextSettings = new RenderingContextSettings(true);
  private ctx: CanvasRenderingContext2D = new CanvasRenderingContext2D(this.settings);

  aboutToAppear(): void {
    // 本金、杠杆上限、年化利率都跟着主页难度档走，与股市页同一档
    DifficultyService.load();
    this.diff = DifficultyService.get();
    this.tradeCash = DifficultyService.get().initCash;
    this.marginText = `${Math.round(this.tradeCash * 0.1)}`;
    this.setRange(90);
  }

  aboutToDisappear(): void {
    this.stopTimer();
  }

  /** 快捷区间：结束日取今天，回到起点重新播 */
  setRange(days: number): void {
    const end: Date = new Date();
    const start: Date = new Date(end.getTime() - days * 86400000);
    this.startDate = start;
    this.endDate = end;
    this.activeDays = days;
    this.startText = RateService.fmt(start);
    this.endText = RateService.fmt(end);
    this.load();
  }

  /** 切换货币对：持仓是外币计价，换标的必须先结算，否则数量会张冠李戴 */
  switchBase(code: string): void {
    if (this.base === code) {
      return;
    }
    // 先按「旧标的、旧价格」结算，再换 base ——
    // 顺序反了会让结算文案和持仓标签显示成新币种，看起来像算错
    if (this.tradeShares !== 0) {
      this.settleAll('切换标的，持仓已按原价结算');
    }
    this.base = code;
    this.load();
  }

  async load(): Promise<void> {
    this.stopTimer();
    this.playing = false;
    // 换区间 / 换标的都会让「当前价」跳变，旧持仓按旧价格先结掉
    if (this.tradeShares !== 0) {
      this.settleAll('切换区间或标的，持仓已按原价结算');
    }
    this.interestPaid = 0;
    this.loading = true;
    this.errorText = '';
    /*
     * 旧数据必须在 await 之前清掉。
     *
     * 不清的话，从 USD 切到 EUR、或从 90 天切到 30 天时，新数据回来之前
     * 页面还挂着上一组价格：曲线是旧区间、报价是旧标的，玩家能照着
     * 这个「已经作废的价」点下单，成交价和图上走势对不上。
     */
    this.points = [];
    this.playIndex = 0;
    this.totalDays = 0;
    this.rateText = '--';
    this.changeText = '';
    this.openText = '--';
    this.highText = '--';
    this.lowText = '--';
    this.volText = '--';
    this.dateText = '--';
    this.countText = '0 / 0 天';
    this.drawChart();
    this.updatePreview();
    // 只认最后一次请求：连点货币对时，先发的那个结果必须被丢弃
    this.loadSeq += 1;
    const seq: number = this.loadSeq;
    try {
      const s: RateSeries = await RateService.fetch(this.base, this.startDate, this.endDate);
      if (seq !== this.loadSeq) {
        return;
      }
      this.points = s.points;
      this.playIndex = 0;
      this.totalDays = s.points.length;
      this.computeStats();
      this.drawChart();
      this.updatePreview();
    } catch (err) {
      if (seq !== this.loadSeq) {
        return;
      }
      const e = err as Error;
      this.errorText = `数据加载失败：${e.message}`;
      this.points = [];
      this.totalDays = 0;
      this.rateText = '--';
      this.countText = '';
      this.dateText = '--';
    }
    // 过期的请求不能把 loading 关掉：此刻还有新请求在跑
    if (seq === this.loadSeq) {
      this.loading = false;
      // 日期弹层打开前行情是播着的，选完日期接着播（数据已就绪才能起定时器）
      if (this.resumeAfterPicker) {
        this.resumeAfterPicker = false;
        this.startPlay();
      }
    }
  }

  // ===== 回放控制 =====

  /** 已经播出来的那一段（不包含"未来"） */
  played(): RatePoint[] {
    return this.points.slice(0, this.playIndex + 1);
  }

  /** 当前成交价：已经播到的最后一天收盘价 */
  currentPrice(): number {
    const a: RatePoint[] = this.played();
    return a.length > 0 ? a[a.length - 1].value : 0;
  }

  /** 上一交易日价格（第一天没有前值） */
  prevPrice(): number {
    if (this.playIndex > 0) {
      return this.points[this.playIndex - 1].value;
    }
    return this.currentPrice();
  }

  startPlay(): void {
    if (this.points.length < 2) {
      return;
    }
    this.stopTimer();
    this.playing = true;
    this.tradeTip = '';
    this.timer = setInterval(() => {
      this.tick();
    }, AppConfig.FX_TICK_MS);
  }

  pausePlay(): void {
    this.playing = false;
    this.stopTimer();
  }

  stopTimer(): void {
    if (this.timer !== -1) {
      clearInterval(this.timer);
      this.timer = -1;
    }
  }

  /** 重播：持仓先结算，再回到区间第一天 */
  resetPlay(): void {
    this.pausePlay();
    if (this.tradeShares !== 0) {
      this.settleAll('已按当前价结算持仓，回到区间起点');
    }
    this.playIndex = 0;
    this.interestPaid = 0;
    this.computeStats();
    this.drawChart();
    this.updatePreview();
  }

  /** 推进一个交易日：扣利息 → 判强平 → 重算盘口 */
  tick(): void {
    if (this.points.length === 0) {
      this.pausePlay();
      return;
    }
    /*
     * 时间节流：setInterval 在切后台 / 主线程长任务 / 省电降频之后会被
     * 合并补发，一次回调连跑 N 次就等于跳过 N 天，视觉上是「忽然跳到区间末尾」。
     * 一个 tick 至少间隔 0.8 个周期，多出来的补发直接丢弃。
     */
    const now: number = Date.now();
    if (this.lastTickAt > 0 && now - this.lastTickAt < AppConfig.FX_TICK_MS * 0.8) {
      return;
    }
    this.lastTickAt = now;
    if (this.playIndex >= this.points.length - 1) {
      this.pausePlay();
      this.tradeTip = '区间已回放完毕，可点「重播」再看一遍';
      return;
    }
    this.playIndex += 1;
    this.accrueInterest();
    this.checkLiquidation();
    this.computeStats();
    this.drawChart();
    this.updatePreview();
  }

  /** 每日融资利息：年化 ÷ 250，从可用现金扣，现金不够就吃保证金 */
  accrueInterest(): void {
    if (this.tradeShares === 0 || this.tradeDebt <= 0.5) {
      return;
    }
    const interest: number = this.tradeDebt * (this.diff.annualRate / 250);
    this.interestPaid += interest;
    this.tradeCash -= interest;
    if (this.tradeCash < 0) {
      this.tradeMargin += this.tradeCash;
      this.tradeCash = 0;
    }
  }

  /**
   * 强制平仓：净资产跌破本档强平线。
   *
   * 不能用「本笔保证金亏光」当判据 —— 那样杠杆越高越安全（借得越多、
   * 保证金反而越少就越晚爆），跟难度面板写的「净资产跌破 X%」也对不上。
   * 与股市页同一口径：净资产 = 本局本金 × liquidateRatio。
   *
   * 只对有负债的持仓生效：1 倍自有资金不会被券商强平，
   * 拿同样的线去平它等于凭空制造爆仓。
   */
  checkLiquidation(): void {
    if (this.tradeShares === 0 || this.tradeDebt <= 0) {
      return;
    }
    const line: number = this.diff.initCash * this.diff.liquidateRatio;
    if (this.equity() <= line) {
      this.settleAll('净资产跌破强平线，已强制平仓');
    }
  }

  /**
   * 数值格式：统一 4 位小数。
   *
   * 汇率单日波动常在万分之几，只留 2 位会把 6.7046 → 6.6954 整段全显示成 6.70，
   * 看上去像「价格卡死不动」。ECB 报价惯例本身就是 4 位，日元等小于 1 的币种
   * 也仍能看出变化。
   */
  fmtRate(v: number): string {
    return v.toFixed(4);
  }

  /** 重算盘口：只统计已播出的部分，不提前泄露后面的走势 */
  computeStats(): void {
    const a: RatePoint[] = this.played();
    const n: number = a.length;
    if (n === 0) {
      this.rateText = '--';
      this.changeText = '';
      this.countText = `0 / ${this.totalDays} 天`;
      this.dateText = '--';
      return;
    }
    const last: number = a[n - 1].value;
    this.rateText = this.fmtRate(last);
    this.dateText = a[n - 1].date;
    this.countText = `${n} / ${this.totalDays} 天`;

    const prev: number = this.prevPrice();
    const chg: number = n > 1 && prev > 0 ? (last - prev) / prev : 0;
    this.up = chg >= 0;
    const sign: string = chg >= 0 ? '+' : '';
    this.changeText = `${sign}${(chg * 100).toFixed(2)}%`;
    this.openText = this.fmtRate(a[0].value);

    let hi: number = a[0].value;
    let lo: number = a[0].value;
    let hiDate: string = a[0].date;
    let loDate: string = a[0].date;
    for (const p of a) {
      if (p.value > hi) {
        hi = p.value;
        hiDate = p.date;
      }
      if (p.value < lo) {
        lo = p.value;
        loDate = p.date;
      }
    }
    this.highText = `${this.fmtRate(hi)}（${hiDate.substring(5)}）`;
    this.lowText = `${this.fmtRate(lo)}（${loDate.substring(5)}）`;

    // 年化波动率：已播部分的日对数收益标准差 × √250
    if (n >= 3) {
      const rets: number[] = [];
      for (let i = 1; i < n; i++) {
        rets.push(Math.log(a[i].value / a[i - 1].value));
      }
      let mean: number = 0;
      for (const r of rets) {
        mean += r;
      }
      mean = mean / rets.length;
      let sq: number = 0;
      for (const r of rets) {
        sq += (r - mean) * (r - mean);
      }
      const std: number = Math.sqrt(sq / rets.length);
      this.volText = `${(std * Math.sqrt(250) * 100).toFixed(2)}%`;
    } else {
      this.volText = '--';
    }
  }

  // ===== 保证金账户 =====

  /** 浮动盈亏：空头持仓为负，同一个公式自然取反 */
  pnlValue(): number {
    if (this.tradeShares === 0) {
      return 0;
    }
    return this.tradeShares * (this.currentPrice() - this.tradeAvg);
  }

  /** 净值 = 可用现金 + 锁定保证金 + 浮动盈亏 */
  equity(): number {
    return this.tradeCash + this.tradeMargin + this.pnlValue();
  }

  /** 金额千分位 */
  fmtMoney(v: number): string {
    const s: string = Math.abs(Math.round(v)).toString();
    let rest: string = s;
    let out: string = '';
    while (rest.length > 3) {
      out = `,${rest.substring(rest.length - 3)}${out}`;
      rest = rest.substring(0, rest.length - 3);
    }
    const body: string = rest + out;
    return v < 0 ? `-${body}` : body;
  }

  /** 外币数量：整数部分千分位 + 两位小数 */
  qtyLabel(v: number): string {
    const s: string = Math.abs(v).toFixed(2);
    const dot: number = s.indexOf('.');
    const head: string = s.substring(0, dot);
    const tail: string = s.substring(dot);
    return `${this.fmtMoney(parseFloat(head))}${tail}`;
  }

  /** 持仓描述 */
  sharesLabel(): string {
    if (this.tradeShares > 0) {
      return `多 ${this.qtyLabel(this.tradeShares)} ${this.base}`;
    }
    if (this.tradeShares < 0) {
      return `空 ${this.qtyLabel(this.tradeShares)} ${this.base}`;
    }
    return '空仓';
  }

  /** 盈亏描述 */
  pnlLabel(): string {
    const p: number = this.pnlValue();
    if (Math.abs(p) < 0.5) {
      return '0';
    }
    return `${p >= 0 ? '+' : '-'}${this.fmtMoney(Math.abs(p))}`;
  }

  /** 解析保证金输入 */
  parseMargin(): number {
    const v: number = parseFloat(this.marginText);
    if (!isFinite(v) || v <= 0) {
      return 0;
    }
    return v;
  }

  /** 可用现金能开出的最大保证金：还要留出手续费（保证金 × 杠杆 × 费率） */
  maxMargin(): number {
    const per: number = 1 + this.leverage * AppConfig.FX_FEE_RATE;
    const m: number = this.tradeCash / per;
    return m > 0 ? Math.floor(m) : 0;
  }

  /** 一键填满可用现金对应的保证金 */
  fillMarginMax(): void {
    this.marginText = `${this.maxMargin()}`;
    this.tradeTip = '';
    this.updatePreview();
  }

  setLeverage(v: number): void {
    const lv: number = Math.round(v);
    this.leverage = lv < 1 ? 1 : lv;
    this.updatePreview();
  }

  /** 平仓数量：留空即全部 */
  planCloseQty(): number {
    const held: number = Math.abs(this.tradeShares);
    if (held <= 0) {
      return 0;
    }
    const v: number = parseFloat(this.closeQtyText);
    if (!isFinite(v) || v <= 0) {
      return held;
    }
    return v > held ? held : v;
  }

  /** 刷新面板反馈：名义仓位 / 手续费 / 可承受反向波动 / 按钮文案 */
  updatePreview(): void {
    const m: number = this.parseMargin();
    const notional: number = m * this.leverage;
    const fee: number = notional * AppConfig.FX_FEE_RATE;
    this.notionalText = this.fmtMoney(notional);
    this.feePreviewText = this.fmtMoney(fee);
    this.closeMaxQty = Math.abs(this.tradeShares);
    this.positionDir = this.tradeShares > 0 ? 1 : (this.tradeShares < 0 ? -1 : 0);

    // 融资不是免费额度：借多少、每天多少利息，写在按钮前面
    const borrow: number = notional - m;
    if (m > 0 && this.leverage > 1 && borrow > 0.5) {
      const daily: number = borrow * (this.diff.annualRate / 250);
      this.debtText = `融资 ¥${this.fmtMoney(borrow)} · 日息 ¥${this.fmtMoney(daily)} · 年化 ${(this.diff.annualRate * 100).toFixed(0)}%`;
    } else {
      this.debtText = '';
    }

    // 可承受反向波动 =（保证金 − 手续费）÷ 名义仓位，即保证金亏光所需跌幅
    if (m > 0 && this.leverage > 1) {
      const risk: number = Math.max(0, (m - fee) / notional);
      this.riskText = `${(risk * 100).toFixed(2)}%`;
    } else if (m > 0) {
      this.riskText = '无杠杆';
    } else {
      this.riskText = '--';
    }

    if (this.tradeShares > 0) {
      this.buyBtnText = '加多';
      this.sellBtnText = '平多';
    } else if (this.tradeShares < 0) {
      this.buyBtnText = '平空';
      this.sellBtnText = '加空';
    } else {
      this.buyBtnText = '做多';
      this.sellBtnText = '做空';
    }

    this.interestText = this.interestPaid > 0.5
      ? `累计利息 ¥${this.fmtMoney(this.interestPaid)}`
      : '';
  }

  /** 开仓 / 同向加仓：dir > 0 做多，dir < 0 做空 */
  doOpen(dir: number): void {
    // 加载中价格已被清空 / 即将被替换，此时下单等于拿旧价成交
    if (this.loading) {
      this.tradeTip = '正在加载新区间，稍等一下再下单';
      return;
    }
    const p: number = this.currentPrice();
    if (p <= 0) {
      this.tradeTip = '汇率数据尚未就绪';
      return;
    }
    const m: number = this.parseMargin();
    if (m <= 0) {
      this.tradeTip = '请输入有效的保证金';
      return;
    }
    if (m > this.maxMargin() + 0.5) {
      this.tradeTip = `可用现金不足，最多 ¥${this.fmtMoney(this.maxMargin())}`;
      return;
    }
    const notional: number = m * this.leverage;
    const fee: number = notional * AppConfig.FX_FEE_RATE;
    /*
     * 总债务上限（与股市页同口径）。
     * 不设上限时，困难档 50 倍杠杆能把单笔融资顶到上千万，
     * 而汇率的日内波动只有千分之几、强平又来得慢，
     * 这笔钱几乎是无风险套利 —— 难度档写得再狠也白写。
     */
    const borrow: number = notional - m;
    const maxDebt: number = this.diff.initCash * this.diff.maxDebtMultiple;
    if (this.tradeDebt + borrow > maxDebt) {
      this.tradeTip = `融资后总负债将超过上限 ¥${this.fmtMoney(maxDebt)}，请降低杠杆或保证金`;
      return;
    }
    // 净资产已跌破强平线时不再放行融资：下一 tick 就会被强平，
    // 除了多付一笔手续费什么也得不到。自有资金（1 倍）仍然可以开仓。
    const line: number = this.diff.initCash * this.diff.liquidateRatio;
    if (borrow > 0 && this.equity() - fee <= line) {
      this.tradeTip = `净资产已低于强平线 ¥${this.fmtMoney(line)}，只能使用自有资金交易`;
      return;
    }
    const q: number = notional / p;
    const signed: number = dir > 0 ? q : -q;
    const old: number = this.tradeShares;
    this.tradeCash -= m + fee;
    if (old === 0) {
      this.tradeAvg = p;
    } else {
      const absOld: number = Math.abs(old);
      this.tradeAvg = (absOld * this.tradeAvg + q * p) / (absOld + q);
    }
    this.tradeShares = old + signed;
    this.tradeMargin += m;
    this.tradeDebt += notional - m;
    this.tradeTip = '';
    this.closeQtyText = '';
    this.updatePreview();
    this.showTip(dir > 0 ? `做多 ${this.qtyLabel(q)} ${this.base}` : `做空 ${this.qtyLabel(q)} ${this.base}`);
  }

  /** 平仓：按数量结，保证金与融资额按比例释放 */
  doClose(qty: number): void {
    const held: number = Math.abs(this.tradeShares);
    if (held <= 0) {
      this.tradeTip = '当前没有持仓';
      return;
    }
    const p: number = this.currentPrice();
    const cut: number = qty < held ? qty : held;
    if (cut <= 0) {
      this.tradeTip = '请输入有效的平仓数量';
      return;
    }
    const ratio: number = cut / held;
    const sign: number = this.tradeShares > 0 ? 1 : -1;
    const marginRel: number = this.tradeMargin * ratio;
    const debtRel: number = this.tradeDebt * ratio;
    const fee: number = cut * p * AppConfig.FX_FEE_RATE;
    const realized: number = sign * cut * (p - this.tradeAvg);
    this.tradeCash += marginRel + realized - fee;
    this.tradeMargin -= marginRel;
    this.tradeDebt -= debtRel;
    const left: number = held - cut;
    if (left < 1e-6) {
      this.tradeShares = 0;
      this.tradeAvg = 0;
      this.tradeMargin = 0;
      this.tradeDebt = 0;
    } else {
      this.tradeShares = sign * left;
    }
    this.closeQtyText = '';
    this.tradeTip = '';
    this.updatePreview();
    const net: number = realized - fee;
    this.showTip(`已平仓，本笔${net >= 0 ? '盈利' : '亏损'} ${this.fmtMoney(Math.abs(net))} 元`);
  }

  /** 一键平仓：按当前价全部结掉 */
  closeAll(): void {
    if (this.tradeShares === 0) {
      this.tradeTip = '当前没有持仓';
      return;
    }
    this.doClose(Math.abs(this.tradeShares));
  }

  /** 强制结算（切标的 / 重播 / 爆仓）：不清零盈亏，只把仓位归零 */
  settleAll(msg: string): void {
    if (this.tradeShares === 0) {
      return;
    }
    const p: number = this.currentPrice();
    const qty: number = Math.abs(this.tradeShares);
    const sign: number = this.tradeShares > 0 ? 1 : -1;
    const fee: number = qty * p * AppConfig.FX_FEE_RATE;
    const realized: number = sign * qty * (p - this.tradeAvg);
    this.tradeCash += this.tradeMargin + realized - fee;
    if (this.tradeCash < 0) {
      this.tradeCash = 0;
    }
    this.tradeShares = 0;
    this.tradeAvg = 0;
    this.tradeMargin = 0;
    this.tradeDebt = 0;
    this.closeQtyText = '';
    this.orderExpanded = false;
    this.updatePreview();
    this.showTip(msg);
  }

  /** 买入键：持空先平空，否则开多 / 加多 */
  onBuy(): void {
    if (this.tradeShares < 0) {
      this.doClose(this.planCloseQty());
      return;
    }
    this.doOpen(1);
  }

  /** 卖出键：持多先平多，否则开空 / 加空 */
  onSell(): void {
    if (this.tradeShares > 0) {
      this.doClose(this.planCloseQty());
      return;
    }
    this.doOpen(-1);
  }

  setCloseQty(v: string): void {
    this.closeQtyText = v;
  }

  setCloseRatio(f: number): void {
    const held: number = Math.abs(this.tradeShares);
    if (held <= 0) {
      return;
    }
    const q: number = held * f;
    this.closeQtyText = `${Math.round(q * 100) / 100}`;
  }

  /** 轻提示 */
  showTip(msg: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message: msg, duration: 1400 });
    } catch (err) {
      const e = err as Error;
      console.info(`[StockLab] toast 失败: ${e.message}`);
    }
  }

  /** 打开日期选择 */
  openPicker(isStart: boolean): void {
    this.pickerIsStart = isStart;
    this.pickerDate = isStart ? this.startDate : this.endDate;
    this.pickTip = '';
    // 日期弹层铺满全屏、行情还在下面跳：先暂停，
    // 否则玩家选日期的十几秒里可能已经被强平了。
    // 记住原来是否在播，取消后恢复原状态。
    this.resumeAfterPicker = this.playing;
    this.pausePlay();
    this.pickerOpen = true;
  }

  confirmPicker(): void {
    const s: Date = this.pickerIsStart ? this.pickerDate : this.startDate;
    const e: Date = this.pickerIsStart ? this.endDate : this.pickerDate;
    const days: number = RateService.dayDiff(s, e);
    if (days <= 0) {
      this.pickTip = '结束日期需要晚于开始日期';
      return;
    }
    if (days < RateService.MIN_DAYS || days > RateService.MAX_DAYS) {
      this.pickTip = `跨度需要在 ${RateService.MIN_DAYS}~${RateService.MAX_DAYS} 天之间，当前 ${days} 天`;
      return;
    }
    this.startDate = s;
    this.endDate = e;
    this.startText = RateService.fmt(s);
    this.endText = RateService.fmt(e);
    this.activeDays = 0;
    this.pickerOpen = false;
    this.load();
  }

  /**
   * 关闭日期弹层（点「取消」）。
   * 打开弹层时主动暂停了行情，取消就必须恢复；
   * 否则玩家选完日期点取消，行情会莫名其妙停在暂停态。
   */
  closePicker(): void {
    this.pickerOpen = false;
    if (this.resumeAfterPicker) {
      this.resumeAfterPicker = false;
      this.startPlay();
    }
  }

  /** 绘制已播出的那一段曲线 */
  drawChart(): void {
    const c = this.ctx;
    const w: number = c.width;
    const h: number = c.height;
    if (w <= 0 || h <= 0) {
      return;
    }
    c.clearRect(0, 0, w, h);
    const padL: number = 8;
    const padR: number = 8;
    const padT: number = 12;
    const padB: number = 12;
    const plotW: number = w - padL - padR;
    const plotH: number = h - padT - padB;

    c.strokeStyle = AppConfig.LINE;
    c.lineWidth = 1;
    for (let i = 0; i <= 3; i++) {
      const gy: number = padT + (plotH * i) / 3;
      c.beginPath();
      c.moveTo(padL, gy);
      c.lineTo(padL + plotW, gy);
      c.stroke();
    }

    const arr: RatePoint[] = this.played();
    const n: number = arr.length;
    if (n === 0) {
      return;
    }
    // 只有第一天：还没有曲线，画一根基准线 + 端点
    if (n === 1) {
      const y: number = padT + plotH / 2;
      c.beginPath();
      c.moveTo(padL, y);
      c.lineTo(padL + plotW, y);
      c.strokeStyle = AppConfig.COLOR_SUB;
      c.lineWidth = 1.2;
      c.stroke();
      c.beginPath();
      c.arc(padL + plotW, y, 3.2, 0, Math.PI * 2);
      c.fillStyle = AppConfig.COLOR_SUB;
      c.fill();
      return;
    }

    let minP: number = arr[0].value;
    let maxP: number = arr[0].value;
    for (const p of arr) {
      if (p.value < minP) {
        minP = p.value;
      }
      if (p.value > maxP) {
        maxP = p.value;
      }
    }
    let range: number = maxP - minP;
    if (range < maxP * 0.0005) {
      range = Math.max(0.0001, maxP * 0.0005);
    }
    minP -= range * 0.12;
    maxP += range * 0.12;
    const span: number = maxP - minP;
    const stepX: number = plotW / (n - 1);
    const rising: boolean = arr[n - 1].value >= arr[0].value;
    const lineColor: string = rising ? AppConfig.COLOR_UP : AppConfig.COLOR_DOWN;
    const topColor: string = rising ? 'rgba(230,69,69,0.18)' : 'rgba(46,158,91,0.18)';
    const bottomColor: string = rising ? 'rgba(230,69,69,0.01)' : 'rgba(46,158,91,0.01)';

    // 面积
    c.beginPath();
    for (let i = 0; i < n; i++) {
      const x: number = padL + i * stepX;
      const y: number = padT + ((maxP - arr[i].value) / span) * plotH;
      if (i === 0) {
        c.moveTo(x, y);
      } else {
        c.lineTo(x, y);
      }
    }
    c.lineTo(padL + plotW, padT + plotH);
    c.lineTo(padL, padT + plotH);
    c.closePath();
    const grad: CanvasGradient = c.createLinearGradient(0, padT, 0, padT + plotH);
    grad.addColorStop(0, topColor);
    grad.addColorStop(1, bottomColor);
    c.fillStyle = grad;
    c.fill();

    // 折线
    c.beginPath();
    for (let i = 0; i < n; i++) {
      const x: number = padL + i * stepX;
      const y: number = padT + ((maxP - arr[i].value) / span) * plotH;
      if (i === 0) {
        c.moveTo(x, y);
      } else {
        c.lineTo(x, y);
      }
    }
    c.strokeStyle = lineColor;
    c.lineWidth = 1.8;
    c.stroke();

    // 期初基准线：一眼看出现在是赚是亏
    const baseY: number = padT + ((maxP - arr[0].value) / span) * plotH;
    c.beginPath();
    c.moveTo(padL, baseY);
    c.lineTo(padL + plotW, baseY);
    c.strokeStyle = 'rgba(122,128,139,0.55)';
    c.lineWidth = 1;
    c.stroke();

    // 端点
    const lx: number = padL + plotW;
    const ly: number = padT + ((maxP - arr[n - 1].value) / span) * plotH;
    c.beginPath();
    c.arc(lx, ly, 3.2, 0, Math.PI * 2);
    c.fillStyle = lineColor;
    c.fill();
  }

  build() {
    Stack() {
      Scroll() {
        Column() {
          // 顶栏
          Row() {
            Text('‹')
              .fontSize(AppConfig.FS_DISPLAY)
              .fontColor(AppConfig.COLOR_SUB)
              .width(26)
              .textAlign(TextAlign.Center)
              .onClick(() => {
                this.onBack();
              })
            Text('汇率走势')
              .fontSize(AppConfig.FS_NUM)
              .fontWeight(FontWeight.Bold)
              .fontColor(AppConfig.COLOR_TEXT)
              .margin({ left: 4 })
            Blank()
            Text('欧洲央行数据')
              .fontSize(AppConfig.FS_CAPTION)
              .fontColor(AppConfig.COLOR_SUB)
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: 14 })

          // 货币对
          Scroll() {
            Row({ space: 8 }) {
              ForEach(RateService.BASES, (code: string) => {
                Column() {
                  Text(code)
                    .fontSize(AppConfig.FS_BODY)
                    .fontWeight(this.base === code ? FontWeight.Bold : FontWeight.Normal)
                    .fontColor(this.base === code ? AppConfig.COLOR_TEXT : AppConfig.GRAY_SECONDARY)
                  Text('CNY')
                    .fontSize(AppConfig.FS_CAPTION)
                    .fontColor(this.base === code ? AppConfig.COLOR_TEXT : AppConfig.GRAY_TERTIARY)
                    .margin({ top: 1 })
                }
                .padding({ left: 14, right: 14, top: 7, bottom: 7 })
                .backgroundColor(this.base === code ? AppConfig.COLOR_ACCENT : AppConfig.LINE)
                .borderRadius(AppConfig.RADIUS_MD)
                .stateStyles({
                  pressed: {
                    .backgroundColor(AppConfig.PRESS_FILL_FLAT)
                    .borderRadius(AppConfig.RADIUS_MD)
                  }
                })
                .clickEffect({ level: ClickEffectLevel.LIGHT, scale: AppConfig.PRESS_SCALE_CHIP })
                .onClick(() => {
                  this.switchBase(code);
                })
              }, (code: string) => code)
            }
            .padding({ left: 16, right: 16 })
          }
          .scrollable(ScrollDirection.Horizontal)
          .scrollBar(BarState.Off)
          .width('100%')
          .margin({ top: 12 })

          // 快捷区间
          Row({ space: 8 }) {
            ForEach(QUICK, (q: QuickRange) => {
              Text(q.label)
                .fontSize(AppConfig.FS_CAPTION)
                .fontColor(this.activeDays === q.days ? AppConfig.COLOR_TEXT : AppConfig.GRAY_SECONDARY)
                .backgroundColor(this.activeDays === q.days ? AppConfig.LIGHT_ACCENT : AppConfig.LIGHT_CARD)
                .borderRadius(AppConfig.RADIUS_SM)
                .padding({ left: 12, right: 12, top: 6, bottom: 6 })
                .stateStyles({
                  pressed: {
                    .backgroundColor(AppConfig.PRESS_FILL_FLAT)
                    .borderRadius(AppConfig.RADIUS_SM)
                  }
                })
                .clickEffect({ level: ClickEffectLevel.LIGHT, scale: AppConfig.PRESS_SCALE_CHIP })
                .onClick(() => {
                  this.setRange(q.days);
                })
            }, (q: QuickRange) => q.label)
          }
          .width('100%')
          .justifyContent(FlexAlign.Start)
          .padding({ left: 16, right: 16 })
          .margin({ top: 10 })

          // 自选起止日
          Row() {
            Text(this.startText)
              .fontSize(AppConfig.FS_CAPTION)
              .fontColor(AppConfig.COLOR_TEXT)
              .padding({ left: 10, right: 10, top: 7, bottom: 7 })
              .backgroundColor(AppConfig.LIGHT_CARD)
              .borderRadius(AppConfig.RADIUS_SM)
              .stateStyles({
                pressed: {
                  .backgroundColor(AppConfig.PRESS_FILL_FLAT)
                  .borderRadius(AppConfig.RADIUS_SM)
                }
              })
              .clickEffect({ level: ClickEffectLevel.LIGHT, scale: AppConfig.PRESS_SCALE_CHIP })
              .onClick(() => {
                this.openPicker(true);
              })
            Text('→')
              .fontSize(AppConfig.FS_CAPTION)
              .fontColor(AppConfig.GRAY_TERTIARY)
              .margin({ left: 8, right: 8 })
            Text(this.endText)
              .fontSize(AppConfig.FS_CAPTION)
              .fontColor(AppConfig.COLOR_TEXT)
              .padding({ left: 10, right: 10, top: 7, bottom: 7 })
              .backgroundColor(AppConfig.LIGHT_CARD)
              .borderRadius(AppConfig.RADIUS_SM)
              .stateStyles({
                pressed: {
                  .backgroundColor(AppConfig.PRESS_FILL_FLAT)
                  .borderRadius(AppConfig.RADIUS_SM)
                }
              })
              .clickEffect({ level: ClickEffectLevel.LIGHT, scale: AppConfig.PRESS_SCALE_CHIP })
              .onClick(() => {
                this.openPicker(false);
              })
            Blank()
            Text(this.countText)
              .fontSize(AppConfig.FS_CAPTION)
              .fontColor(AppConfig.GRAY_TERTIARY)
          }
          .width('100%')
          .padding({ left: 16, right: 16 })
          .margin({ top: 10 })

          // 回放控制
          Row() {
            Column() {
              Text(this.playing ? '回放中' : (this.playIndex > 0 ? '已暂停' : '待播放'))
                .fontSize(AppConfig.FS_CAPTION)
                .fontColor(this.playing ? AppConfig.LIGHT_ACCENT : AppConfig.GRAY_TERTIARY)
              Text(this.dateText)
                .fontSize(AppConfig.FS_BODY)
                .fontColor(AppConfig.COLOR_TEXT)
                .margin({ top: 2 })
            }
            .alignItems(HorizontalAlign.Start)

            Blank()

            Text('重播')
              .fontSize(AppConfig.FS_CAPTION)
              .fontColor(AppConfig.LIGHT_ACCENT)
              .padding({ left: 10, right: 10, top: 8, bottom: 8 })
              .stateStyles({
                pressed: {
                  .backgroundColor(AppConfig.PRESS_FILL_FLAT)
                  .borderRadius(AppConfig.RADIUS_SM)
                }
              })
              .clickEffect({ level: ClickEffectLevel.LIGHT, scale: AppConfig.PRESS_SCALE_CHIP })
              .onClick(() => {
                this.resetPlay();
              })

            Button(this.playing ? '暂停'
              : (this.totalDays > 1 && this.playIndex >= this.totalDays - 1 ? '重新播放' : '播放'))
              .height(34)
              .fontSize(AppConfig.FS_BODY)
              .padding({ left: 18, right: 18 })
              .backgroundColor(AppConfig.COLOR_ACCENT)
              .fontColor(AppConfig.COLOR_TEXT)
              .borderRadius(AppConfig.RADIUS_MD)
              .margin({ left: 4 })
              .onClick(() => {
                if (this.playing) {
                  this.pausePlay();
                } else if (this.totalDays > 1 && this.playIndex >= this.totalDays - 1) {
                  this.resetPlay();
                  this.startPlay();
                } else {
                  this.startPlay();
                }
              })
          }
          .width('100%')
          .padding({ left: 16, right: 16 })
          .margin({ top: 12 })
          .alignItems(VerticalAlign.Center)

          // 价格区
          Row() {
            Column() {
              Text(this.rateText)
                .fontSize(AppConfig.FS_DISPLAY)
                .fontWeight(FontWeight.Bold)
                .fontColor(this.up ? AppConfig.COLOR_UP : AppConfig.COLOR_DOWN)
              Row() {
                Text(`${this.base} / CNY`)
                  .fontSize(AppConfig.FS_BODY)
                  .fontColor(AppConfig.GRAY_SECONDARY)
                Text(this.changeText)
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(this.up ? AppConfig.COLOR_UP : AppConfig.COLOR_DOWN)
                  .backgroundColor(this.up ? AppConfig.UP_BG : AppConfig.DOWN_BG)
                  .borderRadius(AppConfig.RADIUS_SM)
                  .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                  .margin({ left: 6 })
              }
              .margin({ top: 3 })
            }
            .alignItems(HorizontalAlign.Start)

            Blank()

            Column() {
              Text(`波动率 ${this.volText}`)
                .fontSize(AppConfig.FS_CAPTION)
                .fontColor(AppConfig.COLOR_SUB)
              Text('一天一跳 · 收盘价')
                .fontSize(AppConfig.FS_CAPTION)
                .fontColor(AppConfig.GRAY_SECONDARY)
                .margin({ top: 4 })
            }
            .alignItems(HorizontalAlign.End)
          }
          .width('100%')
          .padding({ left: 20, right: 20, top: 12 })

          // 图表
          Stack() {
            Canvas(this.ctx)
              .width('100%')
              .height(200)
              .backgroundColor(AppConfig.LIGHT_CARD)
              .borderRadius(AppConfig.RADIUS_MD)
              .border({ width: 1, color: AppConfig.LINE })
              .onReady(() => {
                this.drawChart();
              })

            if (this.loading) {
              Column() {
                LoadingProgress()
                  .width(24)
                  .height(24)
                  .color(AppConfig.LIGHT_GOLD_LINE)
                Text('正在拉取真实汇率…')
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(AppConfig.COLOR_SUB)
                  .margin({ top: 8 })
              }
              .width('100%')
              .height('100%')
              .justifyContent(FlexAlign.Center)
              .backgroundColor('rgba(21,24,33,0.86)')
              .borderRadius(AppConfig.RADIUS_MD)
            }

            if (!this.loading && this.errorText !== '') {
              Column() {
                Text(this.errorText)
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(AppConfig.COLOR_UP)
                  .textAlign(TextAlign.Center)
                  .padding({ left: 20, right: 20 })
                Button('重试')
                  .height(32)
                  .fontSize(AppConfig.FS_BODY)
                  .margin({ top: 10 })
                  .backgroundColor(AppConfig.BTN_NEUTRAL)
                  .fontColor(AppConfig.LIGHT_ACCENT)
                  .onClick(() => {
                    this.load();
                  })
              }
              .width('100%')
              .height('100%')
              .justifyContent(FlexAlign.Center)
              .backgroundColor('rgba(21,24,33,0.92)')
              .borderRadius(AppConfig.RADIUS_MD)
            }
          }
          .width('100%')
          .height(200)
          .margin({ left: 16, right: 16, top: 12 })

          // 统计（只统计已播出的部分）
          Row() {
            Column() {
              Text('期初')
                .fontSize(AppConfig.FS_CAPTION)
                .fontColor(AppConfig.COLOR_SUB)
              Text(this.openText)
                .fontSize(AppConfig.FS_BODY)
                .fontColor(AppConfig.COLOR_TEXT)
                .margin({ top: 4 })
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)

            Column() {
              Text('区间最高')
                .fontSize(AppConfig.FS_CAPTION)
                .fontColor(AppConfig.COLOR_SUB)
              Text(this.highText)
                .fontSize(AppConfig.FS_BODY)
                .fontColor(AppConfig.COLOR_TEXT)
                .margin({ top: 4 })
            }
            .alignItems(HorizontalAlign.Center)
            .layoutWeight(1)

            Column() {
              Text('区间最低')
                .fontSize(AppConfig.FS_CAPTION)
                .fontColor(AppConfig.COLOR_SUB)
              Text(this.lowText)
                .fontSize(AppConfig.FS_BODY)
                .fontColor(AppConfig.COLOR_TEXT)
                .margin({ top: 4 })
            }
            .alignItems(HorizontalAlign.End)
            .layoutWeight(1)
          }
          .width('100%')
          .padding({ left: 20, right: 20, top: 14 })

          // 账户摘要
          Column() {
            Row() {
              Text('模拟账户')
                .fontSize(AppConfig.FS_BODY)
                .fontWeight(FontWeight.Medium)
                .fontColor(AppConfig.COLOR_TEXT)
              Text('独立保证金账户 · 与股市账户不互通')
                .fontSize(AppConfig.FS_CAPTION)
                .fontColor(AppConfig.GRAY_TERTIARY)
                .margin({ left: 8 })
              Blank()
              Text(`净值 ${this.fmtMoney(this.equity())}`)
                .fontSize(AppConfig.FS_BODY)
                .fontWeight(FontWeight.Medium)
                .fontColor(AppConfig.COLOR_TEXT)
            }
            .width('100%')

            Row() {
              Text(`可用 ${this.fmtMoney(this.tradeCash)}`)
                .fontSize(AppConfig.FS_CAPTION)
                .fontColor(AppConfig.GRAY_TERTIARY)
              Blank()
              Text(this.sharesLabel())
                .fontSize(AppConfig.FS_CAPTION)
                .fontColor(this.tradeShares > 0 ? AppConfig.COLOR_UP
                  : (this.tradeShares < 0 ? AppConfig.COLOR_DOWN : AppConfig.GRAY_TERTIARY))
              Blank()
              Text(`浮盈 ${this.pnlLabel()}`)
                .fontSize(AppConfig.FS_CAPTION)
                .fontColor(this.pnlValue() >= 0 ? AppConfig.COLOR_UP : AppConfig.COLOR_DOWN)
            }
            .width('100%')
            .margin({ top: 8 })

            if (this.tradeShares !== 0) {
              Row() {
                Text(`保证金 ${this.fmtMoney(this.tradeMargin)}`)
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(AppConfig.GRAY_TERTIARY)
                Blank()
                Text(this.tradeDebt > 0.5 ? `融资 ${this.fmtMoney(this.tradeDebt)}` : '无融资')
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(AppConfig.WARN)
                Blank()
                Text(this.interestText === '' ? '利息 ¥0' : this.interestText)
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(AppConfig.GRAY_TERTIARY)
              }
              .width('100%')
              .margin({ top: 6 })
            }
          }
          .width('100%')
          .padding(12)
          .margin({ left: 16, right: 16, top: 12 })
          .backgroundColor(AppConfig.LIGHT_CARD)
          .borderRadius(AppConfig.RADIUS_LG)
          .border({ width: 1, color: AppConfig.LINE })
          .alignItems(HorizontalAlign.Start)

          // ===== 下单面板（与股市页同构：默认收起，只留摘要行）=====
          if (this.orderExpanded) {
            Column() {
              Row() {
                Text('开一笔交易')
                  .fontSize(AppConfig.FS_BODY)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(AppConfig.COLOR_TEXT)
                Blank()
                Text('收起 ⌄')
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(AppConfig.LIGHT_ACCENT)
                  .padding({ left: 8, right: 2, top: 4, bottom: 4 })
                  .stateStyles({
                    pressed: {
                      .backgroundColor(AppConfig.PRESS_FILL_FLAT)
                      .borderRadius(AppConfig.RADIUS_SM)
                    }
                  })
                  .clickEffect({ level: ClickEffectLevel.LIGHT, scale: AppConfig.PRESS_SCALE_CHIP })
                  .onClick(() => {
                    this.orderExpanded = false;
                  })
              }
              .width('100%')

              Row() {
                Text('交易标的')
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(AppConfig.COLOR_SUB)
                Blank()
                Text(`${this.base} / CNY`)
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(AppConfig.COLOR_TEXT)
              }
              .width('100%')
              .margin({ top: 6 })

              Row() {
                Column() {
                  Row() {
                    Text('投入保证金')
                      .fontSize(AppConfig.FS_CAPTION)
                      .fontColor(AppConfig.COLOR_SUB)
                    Blank()
                    Text('CNY')
                      .fontSize(AppConfig.FS_CAPTION)
                      .fontColor(AppConfig.GRAY_TERTIARY)
                  }
                  .width('100%')

                  Row() {
                    Text('¥')
                      .fontSize(AppConfig.FS_BODY)
                      .fontColor(AppConfig.GRAY_SECONDARY)
                      .margin({ left: 8 })
                    TextInput({ text: this.marginText })
                      .type(InputType.Number)
                      .layoutWeight(1)
                      .height(36)
                      .padding({ left: 4, right: 4 })
                      .fontSize(AppConfig.FS_TITLE)
                      .fontColor(AppConfig.COLOR_TEXT)
                      .backgroundColor(Color.Transparent)
                      .onChange((v: string) => {
                        this.marginText = v;
                        this.tradeTip = '';
                        this.updatePreview();
                      })
                    Text('MAX')
                      .fontSize(AppConfig.FS_CAPTION)
                      .fontColor(AppConfig.COLOR_DOWN)
                      .backgroundColor(AppConfig.DOWN_BG)
                      .borderRadius(AppConfig.RADIUS_SM)
                      .padding({ left: 8, right: 8, top: 5, bottom: 5 })
                      .margin({ right: 4 })
                      .stateStyles({
                        pressed: {
                          .backgroundColor(AppConfig.PRESS_FILL_FLAT)
                          .borderRadius(AppConfig.RADIUS_SM)
                        }
                      })
                      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: AppConfig.PRESS_SCALE_CHIP })
                      .onClick(() => {
                        this.fillMarginMax();
                      })
                  }
                  .width('100%')
                  .height(38)
                  .margin({ top: 6 })
                  .backgroundColor(AppConfig.FILL)
                  .borderRadius(AppConfig.RADIUS_MD)
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)

                Column() {
                  Row() {
                    Text('杠杆倍数')
                      .fontSize(AppConfig.FS_CAPTION)
                      .fontColor(AppConfig.COLOR_SUB)
                    Blank()
                    Text(`${this.leverage}×`)
                      .fontSize(AppConfig.FS_BODY)
                      .fontWeight(FontWeight.Bold)
                      .fontColor(AppConfig.LIGHT_ACCENT)
                  }
                  .width('100%')

                  Slider({
                    value: this.leverage,
                    min: 1,
                    max: this.diff.maxLeverage,
                    step: 1,
                    style: SliderStyle.OutSet
                  })
                    .width('100%')
                    .height(28)
                    .blockColor(AppConfig.LIGHT_CARD)
                    .trackColor(AppConfig.LINE)
                    .selectedColor(AppConfig.LIGHT_ACCENT)
                    .margin({ top: 6 })
                    .onChange((v: number) => {
                      this.setLeverage(v);
                    })

                  // 刻度按真实比例摆放，只画到本档上限
                  Stack({ alignContent: Alignment.Start }) {
                    ForEach(LEVERAGE_TICKS, (v: number) => {
                      if (v <= this.diff.maxLeverage) {
                        Text(`${v}×`)
                          .fontSize(AppConfig.FS_CAPTION)
                          .fontColor(AppConfig.GRAY_TERTIARY)
                          .width(24)
                          .textAlign(TextAlign.Center)
                          .offset({ x: `${((v - 1) / (this.diff.maxLeverage - 1)) * 100}%` })
                      }
                    }, (v: number) => `${v}`)
                  }
                  .width('100%')
                  .height(16)
                  .margin({ top: 2 })
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
                .margin({ left: 16 })
              }
              .width('100%')
              .margin({ top: 10 })
              .alignItems(VerticalAlign.Top)

              // 有持仓才出现：平多按「外币数量」卖，平空按数量买回
              if (this.closeMaxQty > 0) {
                Row() {
                  Text(this.positionDir > 0 ? '平仓数量' : '买回数量')
                    .fontSize(AppConfig.FS_CAPTION)
                    .fontColor(AppConfig.COLOR_SUB)
                  Blank()
                  Text(`可平 ${this.qtyLabel(this.closeMaxQty)} ${this.base}`)
                    .fontSize(AppConfig.FS_CAPTION)
                    .fontColor(AppConfig.GRAY_TERTIARY)
                }
                .width('100%')
                .margin({ top: 12 })

                Row() {
                  TextInput({ text: this.closeQtyText })
                    .type(InputType.Number)
                    .layoutWeight(1)
                    .height(36)
                    .padding({ left: 8, right: 8 })
                    .fontSize(AppConfig.FS_BODY)
                    .fontColor(AppConfig.COLOR_TEXT)
                    .placeholderColor(AppConfig.GRAY_TERTIARY)
                    .backgroundColor(Color.Transparent)
                    .onChange((v: string) => {
                      this.setCloseQty(v);
                    })
                  Text(this.base)
                    .fontSize(AppConfig.FS_CAPTION)
                    .fontColor(AppConfig.GRAY_SECONDARY)
                    .margin({ right: 6 })
                  ForEach(CLOSE_TICKS, (tk: CloseTick) => {
                    Text(tk.label)
                      .fontSize(AppConfig.FS_CAPTION)
                      .fontColor(AppConfig.LIGHT_ACCENT)
                      .padding({ left: 6, right: 6, top: 4, bottom: 4 })
                      .backgroundColor(AppConfig.FILL_SOFT)
                      .borderRadius(AppConfig.RADIUS_SM)
                      .margin({ left: 4 })
                      .stateStyles({
                        pressed: {
                          .backgroundColor(AppConfig.PRESS_FILL_FLAT)
                          .borderRadius(AppConfig.RADIUS_SM)
                        }
                      })
                      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: AppConfig.PRESS_SCALE_CHIP })
                      .onClick(() => {
                        this.setCloseRatio(tk.f);
                      })
                  }, (tk: CloseTick) => tk.label)
                }
                .width('100%')
                .height(38)
                .margin({ top: 6 })
                .padding({ left: 4 })
                .backgroundColor(AppConfig.FILL)
                .borderRadius(AppConfig.RADIUS_MD)
              }

              Row({ space: 8 }) {
                Column() {
                  Text('名义仓位')
                    .fontSize(AppConfig.FS_CAPTION)
                    .fontColor(AppConfig.GRAY_TERTIARY)
                  Text(this.notionalText)
                    .fontSize(AppConfig.FS_BODY)
                    .fontColor(AppConfig.COLOR_TEXT)
                    .margin({ top: 3 })
                }
                .layoutWeight(1)
                .padding({ top: 8, bottom: 8 })
                .backgroundColor(AppConfig.FILL_SOFT)
                .borderRadius(AppConfig.RADIUS_MD)
                .alignItems(HorizontalAlign.Center)

                Column() {
                  Text('开仓手续费')
                    .fontSize(AppConfig.FS_CAPTION)
                    .fontColor(AppConfig.GRAY_TERTIARY)
                  Text(this.feePreviewText)
                    .fontSize(AppConfig.FS_BODY)
                    .fontColor(AppConfig.COLOR_TEXT)
                    .margin({ top: 3 })
                }
                .layoutWeight(1)
                .padding({ top: 8, bottom: 8 })
                .backgroundColor(AppConfig.FILL_SOFT)
                .borderRadius(AppConfig.RADIUS_MD)
                .alignItems(HorizontalAlign.Center)

                Column() {
                  Text('可承受反向波动')
                    .fontSize(AppConfig.FS_CAPTION)
                    .fontColor(AppConfig.GRAY_TERTIARY)
                  Text(this.riskText)
                    .fontSize(AppConfig.FS_BODY)
                    .fontColor(AppConfig.LIGHT_ACCENT)
                    .margin({ top: 3 })
                }
                .layoutWeight(1)
                .padding({ top: 8, bottom: 8 })
                .backgroundColor(AppConfig.FILL_SOFT)
                .borderRadius(AppConfig.RADIUS_MD)
                .alignItems(HorizontalAlign.Center)
              }
              .width('100%')
              .margin({ top: 10 })

              // 融资额与日息必须写在按钮前面：点下去之前就知道自己在借钱
              if (this.debtText !== '') {
                Row() {
                  Text('融资')
                    .fontSize(AppConfig.FS_CAPTION)
                    .fontColor(AppConfig.WARN)
                    .fontWeight(FontWeight.Medium)
                  Text(this.debtText)
                    .fontSize(AppConfig.FS_CAPTION)
                    .fontColor(AppConfig.GRAY_SECONDARY)
                    .margin({ left: 6 })
                    .layoutWeight(1)
                }
                .width('100%')
                .padding({ left: 10, right: 10, top: 6, bottom: 6 })
                .margin({ top: 8 })
                .borderRadius(AppConfig.RADIUS_SM)
                .backgroundColor(AppConfig.FILL_SOFT)
                .alignItems(VerticalAlign.Center)
              }

              if (this.tradeTip !== '') {
                Text(this.tradeTip)
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(AppConfig.COLOR_UP)
                  .margin({ top: 6 })
              }

              Row() {
                Blank()
                Text('一键平仓')
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(this.tradeShares === 0 ? AppConfig.GRAY_TERTIARY : AppConfig.LIGHT_ACCENT)
                  .padding({ top: 6, bottom: 2, left: 8 })
                  .stateStyles({
                    pressed: {
                      .backgroundColor(AppConfig.PRESS_FILL_FLAT)
                      .borderRadius(AppConfig.RADIUS_SM)
                    }
                  })
                  .clickEffect({ level: ClickEffectLevel.LIGHT, scale: AppConfig.PRESS_SCALE_CHIP })
                  .onClick(() => {
                    this.closeAll();
                  })
              }
              .width('100%')
              .margin({ top: 4 })

              Row({ space: 10 }) {
                Button(`▲ ${this.buyBtnText}`)
                  .layoutWeight(1)
                  .height(48)
                  .fontSize(AppConfig.FS_TITLE)
                  .backgroundColor(AppConfig.UP_SOFT)
                  .fontColor(AppConfig.UP_TEXT)
                  .borderRadius(AppConfig.RADIUS_MD)
                  .onClick(() => {
                    this.onBuy();
                  })
                Button(`▼ ${this.sellBtnText}`)
                  .layoutWeight(1)
                  .height(48)
                  .fontSize(AppConfig.FS_TITLE)
                  .backgroundColor(AppConfig.DOWN_SOFT)
                  .fontColor(AppConfig.DOWN_TEXT)
                  .borderRadius(AppConfig.RADIUS_MD)
                  .onClick(() => {
                    this.onSell();
                  })
              }
              .width('100%')
              .margin({ top: 10 })
            }
            .width('100%')
            .padding({ left: AppConfig.SPACE_MD, right: AppConfig.SPACE_MD, top: AppConfig.SPACE_SM, bottom: AppConfig.SPACE_MD })
            .margin({ left: 16, right: 16, top: 10 })
            .backgroundColor(AppConfig.LIGHT_CARD)
            .borderRadius(AppConfig.RADIUS_LG)
            .border({ width: 1, color: AppConfig.LIGHT_LINE })
            .alignItems(HorizontalAlign.Start)
          } else {
            // 收起态：保证金 + 杠杆摘要，右侧直接给买卖
            Row() {
              Column() {
                Text('保证金')
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(AppConfig.COLOR_SUB)
                Row() {
                  Text(this.marginText)
                    .fontSize(AppConfig.FS_BODY)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(AppConfig.COLOR_TEXT)
                  Text(`${this.leverage}×`)
                    .fontSize(AppConfig.FS_CAPTION)
                    .fontColor(AppConfig.LIGHT_ACCENT)
                    .margin({ left: 6 })
                }
                .alignItems(VerticalAlign.Bottom)
                .margin({ top: 2 })
              }
              .alignItems(HorizontalAlign.Start)

              Blank()

              Text('设置 ⌃')
                .fontSize(AppConfig.FS_CAPTION)
                .fontColor(AppConfig.LIGHT_ACCENT)
                .padding({ left: 8, right: 8, top: 6, bottom: 6 })
                .stateStyles({
                  pressed: {
                    .backgroundColor(AppConfig.PRESS_FILL_FLAT)
                    .borderRadius(AppConfig.RADIUS_SM)
                  }
                })
                .clickEffect({ level: ClickEffectLevel.LIGHT, scale: AppConfig.PRESS_SCALE_CHIP })
                .onClick(() => {
                  this.orderExpanded = true;
                })
              Button(this.buyBtnText)
                .height(36)
                .fontSize(AppConfig.FS_BODY)
                .padding({ left: 14, right: 14 })
                .backgroundColor(AppConfig.UP_SOFT)
                .fontColor(AppConfig.UP_TEXT)
                .borderRadius(AppConfig.RADIUS_MD)
                .margin({ left: 2 })
                .onClick(() => {
                  this.onBuy();
                })
              Button(this.sellBtnText)
                .height(36)
                .fontSize(AppConfig.FS_BODY)
                .padding({ left: 14, right: 14 })
                .backgroundColor(AppConfig.DOWN_SOFT)
                .fontColor(AppConfig.DOWN_TEXT)
                .borderRadius(AppConfig.RADIUS_MD)
                .margin({ left: 8 })
                .onClick(() => {
                  this.onSell();
                })
            }
            .width('100%')
            .padding({ left: AppConfig.SPACE_MD, right: AppConfig.SPACE_MD, top: AppConfig.SPACE_XS, bottom: AppConfig.SPACE_SM })
            .margin({ left: 16, right: 16, top: 10 })
            .backgroundColor(AppConfig.LIGHT_CARD)
            .borderRadius(AppConfig.RADIUS_LG)
            .border({ width: 1, color: AppConfig.LIGHT_LINE })
          }

          Text('数据来自欧洲央行每日参考汇率，周末与节假日无数据。回放一个 tick 走一个交易日，成交价取当日收盘价。')
            .fontSize(AppConfig.FS_CAPTION)
            .fontColor(AppConfig.GRAY_SECONDARY)
            .width('100%')
            .textAlign(TextAlign.Center)
            .padding({ left: 24, right: 24, top: 12, bottom: 20 })
        }
        .width('100%')
        .padding({ bottom: 12 })
      }
      .width('100%')
      .height('100%')
      .scrollBar(BarState.Auto)
      .edgeEffect(EdgeEffect.Spring)

      // 日期选择弹层
      if (this.pickerOpen) {
        Column() {
          Column() {
            Row() {
              Text('取消')
                .fontSize(AppConfig.FS_BODY)
                .fontColor(AppConfig.COLOR_SUB)
                .padding(8)
                .onClick(() => {
                  this.closePicker();
                })
              Blank()
              Text(this.pickerIsStart ? '选择开始日期' : '选择结束日期')
                .fontSize(AppConfig.FS_BODY)
                .fontWeight(FontWeight.Medium)
                .fontColor(AppConfig.COLOR_TEXT)
              Blank()
              Text('确定')
                .fontSize(AppConfig.FS_BODY)
                .fontColor(AppConfig.LIGHT_ACCENT)
                .padding(8)
                .onClick(() => {
                  this.confirmPicker();
                })
            }
            .width('100%')

            if (this.pickTip !== '') {
              Text(this.pickTip)
                .fontSize(AppConfig.FS_CAPTION)
                .fontColor(AppConfig.COLOR_UP)
                .width('100%')
                .margin({ top: 4 })
            }

            DatePicker({
              start: new Date(2015, 0, 1),
              end: new Date(),
              selected: this.pickerDate
            })
              .width('100%')
              .onDateChange((value: Date) => {
                this.pickerDate = value;
              })
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: 10, bottom: 16 })
          .backgroundColor(AppConfig.LIGHT_CARD)
          .borderRadius({ topLeft: AppConfig.RADIUS_LG, topRight: AppConfig.RADIUS_LG })
          .alignItems(HorizontalAlign.Start)
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.End)
        .backgroundColor('rgba(20,24,30,0.32)')
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(AppConfig.COLOR_BG)
  }
}
