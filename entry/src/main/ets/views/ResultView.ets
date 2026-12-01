import { AppConfig } from '../config/AppConfig';
import { AppContext } from '../core/AppContext';
import { AchievementItem } from '../models/Achievement';
import { KLine } from '../models/KLine';
import { RoundRecord } from '../models/Record';
import { StockSpec } from '../models/Scenario';
import { TradeRecord } from '../models/TradeRecord';
import { AiService, ReviewInput } from '../services/AiService';
import { LocalReview } from '../services/LocalReview';

/** 复盘页流水展示项（把数值格式化成文本，避免模板里做运算） */
interface FlowItem {
  date: string;
  side: string;
  priceText: string;
  qtyText: string;
  realizedText: string;
  up: boolean;
}

/** 图上最多标注的买卖点数量，避免密集重叠 */
const MARK_LIMIT: number = 80;

/**
 * 结算复盘页：
 * - 汇总收益率、最大回撤、交易笔数、胜率、手续费
 * - 用整段行情曲线标注买卖点，直观看到"每次操作落在什么位置"
 * - 逐笔列出交易流水
 * 数据直接取自 AppContext 中的行情与交易服务，无需路由传参
 */
@Component
export struct ResultView {
  /** 进入模式：history / random */
  @Prop mode: string = 'history';
  @Prop scenarioId: string = AppConfig.DEFAULT_SCENARIO;
  /*
   * 本页不再接收 difficulty 入参。
   *
   * 收益率基数取 trading.initCash（本局按起点价算出来的真实本金），
   * 与难度档无关；而之前为了「保证基数一致」在这里回调
   * trading.setDifficulty()，副作用是把全局难度和持久化一起改了 ——
   * 结算页不该有这种写权限，入参也就没有存在的必要了。
   */
  /** 返回上一级 */
  onBack: () => void = () => {};
  /** 重播本局 */
  onReplay: () => void = () => {};
  /** 去模型设置 */
  onGoSettings: () => void = () => {};

  @State scenarioName: string = '';
  @State eraText: string = '';
  @State returnText: string = '0.00%';
  @State returnUp: boolean = true;
  @State netText: string = '--';
  @State initText: string = '--';
  /** 本金卡片的标题：有追加保证金时改成「本金+追加」 */
  @State initLabel: string = '初始资金';
  @State drawdownText: string = '0.00%';
  @State tradeCountText: string = '0';
  @State winRateText: string = '--';
  @State feeText: string = '0';
  @State debtText: string = '0';
  @State interestText: string = '0';
  @State benchText: string = '';
  @State verdictText: string = '';
  @State flows: FlowItem[] = [];
  /** 本局新解锁的成就 */
  @State newItems: AchievementItem[] = [];
  // AI 复盘
  @State aiText: string = '';
  /** true 表示这段文字来自离线规则，用于在卡片上标出来源 */
  @State aiLocal: boolean = false;
  @State aiLoading: boolean = false;
  @State aiError: string = '';
  @State hasKey: boolean = false;

  private retValue: number = 0;
  private benchValue: number = 0;
  private isBankrupt: boolean = false;

  private prices: number[] = [];
  private dateIndex: Map<string, number> = new Map<string, number>();
  private records: TradeRecord[] = [];
  /** 曲线上打点用的是哪只股票（多标的复盘只标这一只的成交） */
  private chartStockId: string = '';
  private settings: RenderingContextSettings = new RenderingContextSettings(true);
  private ctx: CanvasRenderingContext2D = new CanvasRenderingContext2D(this.settings);

  aboutToAppear(): void {
    this.loadData();
  }

  /** 从行情/交易服务汇总本局结果 */
  loadData(): void {
    const market = AppContext.getMarket();
    const trading = AppContext.getTrading();
    /*
     * 这里**不能**再调 trading.setDifficulty(...)。
     *
     * 那个方法除了改 TradingService，还会写 DifficultyService 并落到
     * PersistentStorage —— 结算页只是「看结果」，却会顺手把主页的难度选择
     * 改成本局的档位，玩家回主页看到档位变了，下一局也跟着变了。
     * 本局的本金早就在 setRules 时算好并存在 trading.initCash 里，
     * 收益率基数直接用那份值即可，不需要动全局难度。
     */
    const meta = market.meta;
    if (meta !== null) {
      this.scenarioName = meta.name;
      this.eraText = meta.era;
    }
    this.records = trading.tradeRecords;
    /*
     * 曲线画哪一只：
     * - 历史剧本只有一只，就是它；
     * - 随机盘优先画「成交最多」的那只。之前取的是「最后选中」的股票，
     *   玩家在结算前随手切一下标，复盘曲线和「同期标的」就换了一只，
     *   同一局的结论每次打开都可能不同。
     */
    const activeStock: StockSpec | null = market.activeStock;
    let pick: string = activeStock === null ? '' : activeStock.id;
    if (market.stocks.length > 1) {
      const counts: Record<string, number> = {};
      for (const r of this.records) {
        const id: string = r.stockId === undefined ? '' : r.stockId;
        if (id !== '') {
          counts[id] = (counts[id] === undefined ? 0 : counts[id]) + 1;
        }
      }
      let best: number = 0;
      for (const st of market.stocks) {
        const c: number = counts[st.id] === undefined ? 0 : counts[st.id];
        if (c > best) {
          best = c;
          pick = st.id;
        }
      }
      // prices / dates 取的是「当前选中」标的，必须先切换再读
      market.selectStock(pick);
    }
    this.chartStockId = pick;
    this.prices = market.historyPrices();
    const dates: string[] = market.historyDates();
    this.dateIndex = new Map<string, number>();
    for (let i = 0; i < dates.length; i++) {
      this.dateIndex.set(dates[i], i);
    }

    const lastPrice: number = this.prices.length > 0 ? this.prices[this.prices.length - 1] : 0;
    // 多标的：按各股票最新价设置估值（合并净资产才准确）
    if (market.stocks.length > 0) {
      const map: Record<string, number> = {};
      for (const st of market.stocks) {
        const tl: KLine[] = st.timeline;
        if (tl.length > 0) {
          map[st.id] = tl[tl.length - 1].price;
        }
      }
      trading.setValuationPrices(map);
    }
    const net: number = trading.netAsset(lastPrice);
    /*
     * 收益率分母 = 本局本金 + 本局追加的保证金。
     *
     * 与 TradeView.saveRecord 必须是同一个口径：玩家自掏腰包补过保证金的话，
     * 只拿 initCash 当分母，收益率会被系统性抬高（补得越多抬得越狠），
     * 同一条战绩在「结算页」和「战绩列表」里还会显示成两个数。
     */
    const initCash: number = trading.initCash;
    const rateBase: number = initCash + trading.injectedTotal;
    const ret: number = rateBase > 0 ? (net - rateBase) / rateBase : 0;
    this.returnUp = ret >= 0;
    this.retValue = ret;
    this.isBankrupt = net <= 0;
    this.returnText = `${ret >= 0 ? '+' : ''}${(ret * 100).toFixed(2)}%`;
    this.netText = `${net < 0 ? '-' : ''}${this.formatMoney(Math.abs(net))}`;
    this.initText = trading.injectedTotal > 0
      // 收益率的分母是「本金 + 追加」，这里只写本金就会出现
      // 「初始 20 万、净 24 万，收益率却只有 8%」的对不上
      ? `${this.formatMoney(initCash)} + 追加 ${this.formatMoney(trading.injectedTotal)}`
      : this.formatMoney(initCash);
    this.initLabel = trading.injectedTotal > 0 ? '本金 + 追加保证金' : '初始资金';
    this.drawdownText = `${(trading.maxDrawdown * 100).toFixed(2)}%`;
    this.tradeCountText = `${trading.tradeCount} 笔`;
    // 胜率分母是平仓笔数（含平空），不是成交笔数：没平过仓就没有胜率可言
    this.winRateText = trading.closedCount === 0 ? '--' : `${(trading.winRate * 100).toFixed(0)}%`;
    this.feeText = this.formatMoney(trading.feeTotal);
    this.debtText = this.formatMoney(trading.debt);
    this.interestText = this.formatMoney(trading.debtInterest);
    // 同期标的涨跌：对照"什么都不做"的结果
    let bench: number = 0;
    if (this.prices.length >= 2 && this.prices[0] > 0) {
      bench = (this.prices[this.prices.length - 1] - this.prices[0]) / this.prices[0];
      const sign: string = bench >= 0 ? '+' : '';
      this.benchText = `同期标的 ${sign}${(bench * 100).toFixed(2)}%，${ret >= bench ? '跑赢' : '跑输'} ${Math.abs((ret - bench) * 100).toFixed(2)} 个百分点`;
    } else {
      this.benchText = '';
    }
    this.benchValue = bench;

    if (trading.tradeCount === 0) {
      this.verdictText = '一局下来没有出手。在市场里，"不做"也是一种选择。';
    } else if (ret < -0.5) {
      this.verdictText = '亏损超过一半。杠杆和重仓在极端行情里会放大伤害，先学会控制仓位。';
    } else if (ret < 0) {
      this.verdictText = '小亏收场。多数人输在频繁交易与追涨杀跌上，手续费也是一种成本。';
    } else if (ret > 0.3) {
      this.verdictText = '收益不错。但请把这一局的运气与判断分开看，下一次未必一样。';
    } else {
      this.verdictText = '略有盈利。稳定比暴利更难。';
    }

    this.buildFlows();
    this.newItems = AppContext.getAchievements().sessionUnlocked();
    // 战绩在 TradeView.finishRound 里已经写好一条了，这里把结算页才有的
    // 结构化评价回填进去（战绩列表要显示它，不依赖玩家有没有生成 AI 点评）
    this.syncRecordVerdict();
    this.hasKey = AiService.hasKey;
    this.drawEquity();
  }

  /**
   * 找到本局刚写入的那条战绩并回填评价。
   * 判定方式：取「最近一条同场景、同难度、且还没来得及写评价」的记录。
   * 不用传 id 是为了避免在 App 页多开一个路由参数；
   * 刚结束的这一局必然是 finishedAt 最大的一条。
   */
  private currentRecordId(): string {
    const list: RoundRecord[] = AppContext.getRecords().list();
    for (const r of list) {
      if (r.pinned) {
        continue;
      }
      if (r.scenarioId !== this.scenarioId || r.mode !== this.mode) {
        continue;
      }
      return r.id;
    }
    return '';
  }

  syncRecordVerdict(): void {
    if (this.verdictText === '') {
      return;
    }
    const id: string = this.currentRecordId();
    if (id !== '') {
      AppContext.getRecords().updateVerdict(id, this.verdictText);
    }
  }

  /** AI 点评生成完立刻回写战绩，战绩页才能看到这段评价 */
  syncRecordAi(text: string): void {
    const id: string = this.currentRecordId();
    if (id !== '') {
      AppContext.getRecords().updateAiComment(id, text);
    }
  }

  buildFlows(): void {
    const list: FlowItem[] = [];
    // 最新一笔在最上面
    for (let i = this.records.length - 1; i >= 0; i--) {
      const r: TradeRecord = this.records[i];
      list.push({
        date: r.date,
        side: r.side,
        priceText: r.price.toFixed(2),
        qtyText: `${r.qty} 股`,
        realizedText: r.realized === 0 ? '—' : `${r.realized > 0 ? '+' : '-'}${this.formatMoney(Math.abs(r.realized))}`,
        up: r.side === '买'
      });
    }
    this.flows = list;
  }

  /** 把最近 20 笔交易整理成给模型看的摘要 */
  buildFlowText(): string {
    const list: TradeRecord[] = this.records;
    const start: number = Math.max(0, list.length - 20);
    let out: string = '';
    for (let i = start; i < list.length; i++) {
      const r: TradeRecord = list[i];
      if (out !== '') {
        out += '\n';
      }
      let pnl: string = '开仓';
      if (r.realized !== 0) {
        pnl = r.realized > 0 ? `+${Math.round(r.realized)}` : `${Math.round(r.realized)}`;
      }
      out += `${r.date} ${r.side} ${r.price.toFixed(2)} ${r.qty}股 ${pnl}`;
    }
    return out;
  }

  /** 组装修盘输入：模型与离线规则共用一份，保证两条路径看的是同一组数字 */
  buildReviewInput(): ReviewInput {
    const t = AppContext.getTrading();
    return {
      scenarioName: this.scenarioName,
      era: this.eraText,
      mode: this.mode,
      returnPct: this.retValue,
      benchPct: this.benchValue,
      maxDrawdown: t.maxDrawdown,
      tradeCount: t.tradeCount,
      winRate: t.winRate,
      feeTotal: t.feeTotal,
      maxLeverage: t.maxLeverageUsed,
      debt: t.debt,
      bankrupt: this.isBankrupt,
      flowText: this.buildFlowText()
    };
  }

  /** 用离线规则生成点评，并从战绩记录里留一份 */
  applyLocalReview(input: ReviewInput, warn: string): void {
    const text: string = LocalReview.build(input);
    this.aiText = text;
    this.aiLocal = true;
    this.aiError = warn;
    // 战绩里也要留下这段点评，否则退出结算页就再也看不到了
    this.syncRecordAi(text);
  }

  /**
   * 请求复盘点评。
   *
   * 三条路径：
   * 1. 没配 Key → 直接走离线规则，不报错（这是默认能用的那条）；
   * 2. 配了 Key 且请求成功 → 用模型文本；
   * 3. 配了 Key 但请求失败 → 退回离线规则，并把失败原因显示出来，不留白。
   */
  async requestAi(): Promise<void> {
    const input: ReviewInput = this.buildReviewInput();
    if (!AiService.hasKey) {
      this.applyLocalReview(input, '');
      return;
    }
    this.aiLoading = true;
    this.aiError = '';
    try {
      const text: string = await AiService.review(input);
      this.aiText = text;
      this.aiLocal = false;
      this.syncRecordAi(text);
    } catch (err) {
      const e = err as Error;
      this.applyLocalReview(input, `模型调用失败（${e.message}），已改用离线点评`);
    }
    this.aiLoading = false;
  }

  formatMoney(v: number): string {
    const s: string = Math.abs(Math.round(v)).toString();
    let rest: string = s;
    let out: string = '';
    while (rest.length > 3) {
      out = `,${rest.substring(rest.length - 3)}${out}`;
      rest = rest.substring(0, rest.length - 3);
    }
    return rest + out;
  }

  /** 绘制完整行情曲线并标注买卖点 */
  drawEquity(): void {
    const c = this.ctx;
    const w: number = c.width;
    const h: number = c.height;
    if (w <= 0 || h <= 0) {
      return;
    }
    c.clearRect(0, 0, w, h);
    const padL: number = 8;
    const padR: number = 8;
    const padT: number = 14;
    const padB: number = 14;
    const plotW: number = w - padL - padR;
    const plotH: number = h - padT - padB;

    // 横向网格
    c.strokeStyle = AppConfig.LINE;
    c.lineWidth = 1;
    for (let i = 0; i <= 3; i++) {
      const gy: number = padT + (plotH * i) / 3;
      c.beginPath();
      c.moveTo(padL, gy);
      c.lineTo(padL + plotW, gy);
      c.stroke();
    }

    const n: number = this.prices.length;
    if (n < 2) {
      return;
    }
    let minP: number = this.prices[0];
    let maxP: number = this.prices[0];
    for (const p of this.prices) {
      if (p < minP) {
        minP = p;
      }
      if (p > maxP) {
        maxP = p;
      }
    }
    let range: number = maxP - minP;
    if (range < maxP * 0.001) {
      range = Math.max(0.01, maxP * 0.001);
    }
    minP -= range * 0.12;
    maxP += range * 0.12;
    const span: number = maxP - minP;
    const stepX: number = plotW / (n - 1);
    const up: boolean = this.prices[n - 1] >= this.prices[0];
    const lineColor: string = up ? AppConfig.COLOR_UP : AppConfig.COLOR_DOWN;
    const topColor: string = up ? 'rgba(230,69,69,0.18)' : 'rgba(46,158,91,0.18)';
    const bottomColor: string = up ? 'rgba(230,69,69,0.01)' : 'rgba(46,158,91,0.01)';

    const xOf = (i: number): number => padL + i * stepX;
    const yOf = (p: number): number => padT + ((maxP - p) / span) * plotH;

    // 面积
    c.beginPath();
    for (let i = 0; i < n; i++) {
      const x: number = xOf(i);
      const y: number = yOf(this.prices[i]);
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
      const x: number = xOf(i);
      const y: number = yOf(this.prices[i]);
      if (i === 0) {
        c.moveTo(x, y);
      } else {
        c.lineTo(x, y);
      }
    }
    c.strokeStyle = lineColor;
    c.lineWidth = 1.6;
    c.stroke();

    // 买卖点（只标注最近 MARK_LIMIT 笔）
    const start: number = Math.max(0, this.records.length - MARK_LIMIT);
    for (let i = start; i < this.records.length; i++) {
      const r: TradeRecord = this.records[i];
      // 只标「这条曲线所属标的」的成交：随机盘里 B 股的买卖点
      // 按日期找得到位置（两只票共用一条时间轴），但价格对不上，
      // 画出来就是一堆悬在曲线外的三角
      // 旧存档的流水没有 stockId（'' 表示升级前写入），一律画在当前曲线上；
      // 只有「明确属于别的标的」才跳过
      const sid: string = r.stockId === undefined ? '' : r.stockId;
      if (sid !== '' && sid !== this.chartStockId) {
        continue;
      }
      const idx: number | undefined = this.dateIndex.get(r.date);
      if (idx === undefined || idx < 0 || idx >= n) {
        continue;
      }
      const x: number = xOf(idx);
      const y: number = yOf(this.prices[idx]);
      if (r.side === '买') {
        // 买点：红三角，标在价格点下方
        c.beginPath();
        c.moveTo(x, y + 3);
        c.lineTo(x - 3.6, y + 10);
        c.lineTo(x + 3.6, y + 10);
        c.closePath();
        c.fillStyle = AppConfig.COLOR_UP;
        c.fill();
      } else {
        // 卖点：绿三角，标在价格点上方
        c.beginPath();
        c.moveTo(x, y - 3);
        c.lineTo(x - 3.6, y - 10);
        c.lineTo(x + 3.6, y - 10);
        c.closePath();
        c.fillStyle = AppConfig.COLOR_DOWN;
        c.fill();
      }
    }
  }

  build() {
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
        Text('结算复盘')
          .fontSize(AppConfig.FS_NUM)
          .fontWeight(FontWeight.Bold)
          .fontColor(AppConfig.COLOR_TEXT)
          .margin({ left: 4 })
        Blank()
        Text(this.scenarioName)
          .fontSize(AppConfig.FS_BODY)
          .fontColor(AppConfig.LIGHT_ACCENT)
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 14, bottom: 6 })

      Scroll() {
        Column() {
          // 收益卡
          Column() {
            Text(this.eraText)
              .fontSize(AppConfig.FS_CAPTION)
              .fontColor(AppConfig.COLOR_SUB)
            Text(this.returnText)
              .fontSize(AppConfig.FS_DISPLAY)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.returnUp ? AppConfig.COLOR_UP : AppConfig.COLOR_DOWN)
              .margin({ top: 6 })
            Text('本局收益率')
              .fontSize(AppConfig.FS_CAPTION)
              .fontColor(AppConfig.COLOR_SUB)
              .margin({ top: 2 })
            Row() {
              Column() {
                Text(this.initLabel)
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(AppConfig.COLOR_SUB)
                Text(this.initText)
                  .fontSize(AppConfig.FS_BODY)
                  .fontColor(AppConfig.COLOR_TEXT)
                  .margin({ top: 3 })
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)

              Column() {
                Text('最终净资产')
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(AppConfig.COLOR_SUB)
                Text(this.netText)
                  .fontSize(AppConfig.FS_BODY)
                  .fontColor(AppConfig.COLOR_TEXT)
                  .margin({ top: 3 })
              }
              .alignItems(HorizontalAlign.End)
              .layoutWeight(1)
            }
            .width('100%')
            .margin({ top: 14 })
          }
          .width('100%')
          .padding(18)
          .backgroundColor(AppConfig.COLOR_CARD)
          .borderRadius(AppConfig.RADIUS_MD)
          .alignItems(HorizontalAlign.Start)

          // 四宫格指标
          Row({ space: 10 }) {
            this.metricCard('最大回撤', this.drawdownText)
            this.metricCard('交易笔数', this.tradeCountText)
          }
          .width('100%')
          .margin({ top: 10 })

          Row({ space: 10 }) {
            this.metricCard('胜率', this.winRateText)
            this.metricCard('手续费', this.feeText)
          }
          .width('100%')
          .margin({ top: 10 })

          Row({ space: 10 }) {
            this.metricCard('累计利息', this.interestText)
            this.metricCard('期末负债', this.debtText)
          }
          .width('100%')
          .margin({ top: 10 })

          // 对照说明
          if (this.benchText !== '') {
            Text(this.benchText)
              .fontSize(AppConfig.FS_CAPTION)
              .fontColor(AppConfig.GRAY_TERTIARY)
              .width('100%')
              .margin({ top: 10, left: 2 })
          }

          // 本局新解锁成就
          if (this.newItems.length > 0) {
            Column() {
              Row() {
                Text('本局解锁')
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(AppConfig.LIGHT_ACCENT)
                Blank()
                Text(`${this.newItems.length} 个成就`)
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(AppConfig.COLOR_SUB)
              }
              .width('100%')

              ForEach(this.newItems, (item: AchievementItem) => {
                Row() {
                  Text(item.icon)
                    .fontSize(AppConfig.FS_BODY)
                    .fontColor(AppConfig.LIGHT_ACCENT)
                    .width(20)
                  Text(item.name)
                    .fontSize(AppConfig.FS_BODY)
                    .fontColor(AppConfig.COLOR_TEXT)
                    .layoutWeight(1)
                  Text(item.tier === 2 ? '传说' : (item.tier === 1 ? '稀有' : ''))
                    .fontSize(AppConfig.FS_CAPTION)
                    .fontColor(AppConfig.DEBT)
                }
                .width('100%')
                .padding({ top: 6, bottom: 6 })
              }, (item: AchievementItem) => item.id)
            }
            .width('100%')
            .padding(14)
            .margin({ top: 10 })
            .backgroundColor(AppConfig.COLOR_CARD)
            .borderRadius(AppConfig.RADIUS_MD)
            .alignItems(HorizontalAlign.Start)
          }

          Text(this.verdictText)
            .fontSize(AppConfig.FS_BODY)
            .fontColor(AppConfig.GRAY_TERTIARY)
            .lineHeight(19)
            .width('100%')
            .padding(12)
            .margin({ top: 10 })
            .backgroundColor(AppConfig.LIGHT_CARD)
            .borderRadius(AppConfig.RADIUS_MD)

          // AI 复盘点评
          Column() {
            Row() {
              Text('AI 复盘教练')
                .fontSize(AppConfig.FS_CAPTION)
                .fontColor(AppConfig.LIGHT_ACCENT)
              Blank()
              if (this.aiText !== '' && !this.aiLoading) {
                Text('重新生成')
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(AppConfig.COLOR_SUB)
                  .padding(4)
                  .onClick(() => {
                    this.requestAi();
                  })
              }
            }
            .width('100%')

            if (this.aiLoading) {
              Row({ space: 8 }) {
                LoadingProgress()
                  .width(16)
                  .height(16)
                  .color(AppConfig.LIGHT_GOLD_LINE)
                Text('正在读这一局的操作…')
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(AppConfig.COLOR_SUB)
              }
              .width('100%')
              .margin({ top: 10 })
            } else if (this.aiText !== '') {
              if (this.aiLocal) {
                Text('离线规则点评 · 未调用模型')
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(AppConfig.COLOR_SUB)
                  .margin({ top: 8 })
              }
              Text(this.aiText)
                .fontSize(AppConfig.FS_BODY)
                .fontColor(AppConfig.GRAY_TERTIARY)
                .lineHeight(20)
                .width('100%')
                .margin({ top: 6 })
            } else {
              Text('按本局的收益、回撤、胜率和流水生成一段点评。未配置 Key 时用离线规则计算，配置后改由模型来写。')
                .fontSize(AppConfig.FS_CAPTION)
                .fontColor(AppConfig.GRAY_SECONDARY)
                .lineHeight(18)
                .width('100%')
                .margin({ top: 8 })
              if (this.hasKey) {
                Button('生成 AI 点评')
                  .height(36)
                  .fontSize(AppConfig.FS_BODY)
                  .margin({ top: 10 })
                  .backgroundColor(AppConfig.BTN_NEUTRAL)
                  .fontColor(AppConfig.LIGHT_ACCENT)
                  .onClick(() => {
                    this.requestAi();
                  })
              } else {
                Button('生成离线点评')
                  .height(36)
                  .fontSize(AppConfig.FS_BODY)
                  .margin({ top: 10 })
                  .backgroundColor(AppConfig.BTN_NEUTRAL)
                  .fontColor(AppConfig.LIGHT_ACCENT)
                  .onClick(() => {
                    this.requestAi();
                  })
                Text('配置 API Key 后改由模型生成 ›')
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(AppConfig.COLOR_SUB)
                  .padding({ top: 8, bottom: 2 })
                  .onClick(() => {
                    this.onGoSettings();
                  })
              }
            }

            if (this.aiError !== '') {
              Text(this.aiError)
                .fontSize(AppConfig.FS_CAPTION)
                .fontColor(AppConfig.COLOR_UP)
                .lineHeight(16)
                .margin({ top: 8 })
                .width('100%')
            }
          }
          .width('100%')
          .padding(14)
          .margin({ top: 10 })
          .backgroundColor(AppConfig.COLOR_CARD)
          .borderRadius(AppConfig.RADIUS_MD)
          .alignItems(HorizontalAlign.Start)

          // 行情曲线 + 买卖点
          Column() {
            Row() {
              Text('全程行情与买卖点')
                .fontSize(AppConfig.FS_CAPTION)
                .fontColor(AppConfig.LIGHT_ACCENT)
              Blank()
              Text('▲ 买入　▼ 卖出')
                .fontSize(AppConfig.FS_CAPTION)
                .fontColor(AppConfig.COLOR_SUB)
            }
            .width('100%')
            .padding({ left: 12, right: 12, top: 10, bottom: 6 })

            Canvas(this.ctx)
              .width('100%')
              .height(170)
              .backgroundColor(AppConfig.LIGHT_CARD)
              .borderRadius(AppConfig.RADIUS_MD)
              .border({ width: 1, color: AppConfig.LINE })
              .onReady(() => {
                this.drawEquity();
              })
          }
          .width('100%')
          .padding({ left: 6, right: 6, bottom: 6 })
          .margin({ top: 12 })
          .backgroundColor(AppConfig.COLOR_CARD)
          .borderRadius(AppConfig.RADIUS_MD)

          // 交易流水
          Column() {
            Row() {
              Text('交易流水')
                .fontSize(AppConfig.FS_CAPTION)
                .fontColor(AppConfig.LIGHT_ACCENT)
              Blank()
              Text(`${this.flows.length} 笔 · 负债 ${this.debtText}`)
                .fontSize(AppConfig.FS_CAPTION)
                .fontColor(AppConfig.COLOR_SUB)
            }
            .width('100%')
            .margin({ bottom: 6 })

            if (this.flows.length === 0) {
              Text('本局没有成交记录')
                .fontSize(AppConfig.FS_CAPTION)
                .fontColor(AppConfig.GRAY_TERTIARY)
                .width('100%')
                .padding({ top: 10, bottom: 10 })
            } else {
              ForEach(this.flows, (item: FlowItem) => {
                Row() {
                  Text(item.date)
                    .fontSize(AppConfig.FS_CAPTION)
                    .fontColor(AppConfig.GRAY_SECONDARY)
                    .width(80)
                  Text(item.side)
                    .fontSize(AppConfig.FS_CAPTION)
                    .fontColor(item.up ? AppConfig.COLOR_UP : AppConfig.COLOR_DOWN)
                    .width(24)
                  Text(item.priceText)
                    .fontSize(AppConfig.FS_CAPTION)
                    .fontColor(AppConfig.COLOR_TEXT)
                    .layoutWeight(1)
                  Text(item.qtyText)
                    .fontSize(AppConfig.FS_CAPTION)
                    .fontColor(AppConfig.COLOR_SUB)
                    .width(58)
                    .textAlign(TextAlign.End)
                  Text(item.realizedText)
                    .fontSize(AppConfig.FS_CAPTION)
                    .fontColor(AppConfig.GRAY_TERTIARY)
                    .width(84)
                    .textAlign(TextAlign.End)
                }
                .width('100%')
                .padding({ top: 7, bottom: 7 })
              }, (item: FlowItem, index: number) => `${index}-${item.date}-${item.side}-${item.priceText}`)
            }
          }
          .width('100%')
          .padding(12)
          .margin({ top: 12 })
          .backgroundColor(AppConfig.COLOR_CARD)
          .borderRadius(AppConfig.RADIUS_MD)
          .alignItems(HorizontalAlign.Start)

          Text('数据为教学演示用行情，节点间为插值结果，非精确历史成交价。')
            .fontSize(AppConfig.FS_CAPTION)
            .fontColor(AppConfig.GRAY_TERTIARY)
            .width('100%')
            .margin({ top: 12, bottom: 4 })
        }
        .width('100%')
        .padding({ left: 16, right: 16, bottom: 16 })
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)

      // 底部操作
      Row({ space: 10 }) {
        Button('重播本局')
          .layoutWeight(1)
          .height(46)
          .fontSize(AppConfig.FS_TITLE)
          .backgroundColor(AppConfig.BTN_NEUTRAL)
          .fontColor(AppConfig.LIGHT_ACCENT)
          .onClick(() => {
            this.onReplay();
          })
        Button('返回')
          .layoutWeight(1)
          .height(46)
          .fontSize(AppConfig.FS_TITLE)
          .backgroundColor(AppConfig.COLOR_ACCENT)
          .fontColor(AppConfig.COLOR_TEXT)
          .onClick(() => {
            this.onBack();
          })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 8, bottom: 24 })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(AppConfig.COLOR_BG)
  }

  /** 指标小卡 */
  @Builder
  metricCard(label: string, value: string) {
    Column() {
      Text(label)
        .fontSize(AppConfig.FS_CAPTION)
        .fontColor(AppConfig.COLOR_SUB)
      Text(value)
        .fontSize(AppConfig.FS_BODY)
        .fontWeight(FontWeight.Medium)
        .fontColor(AppConfig.COLOR_TEXT)
        .margin({ top: 5 })
    }
    .layoutWeight(1)
    .alignItems(HorizontalAlign.Start)
    .padding(14)
    .backgroundColor(AppConfig.COLOR_CARD)
    .borderRadius(AppConfig.RADIUS_MD)
  }
}