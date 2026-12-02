import { AppConfig } from '../config/AppConfig';
import { AppContext } from '../core/AppContext';
import { Result } from '../core/Result';
import { SaveService, SaveSnapshot } from '../core/SaveService';
import { PriceChart } from '../components/PriceChart';
import { SimpleChart } from '../components/SimpleChart';
import { LiveRandomMarket } from '../services/RandomScenarioService';
import { Account } from '../models/Account';
import { AchievementContext, AchievementDef } from '../models/Achievement';
import { KLine } from '../models/KLine';
import { RoundRecord } from '../models/Record';
import { ScenarioData, StockSpec } from '../models/Scenario';
import { ScenarioEvent } from '../models/ScenarioEvent';
import { DIFF_NORMAL, DifficultyConfig, difficultyAt, lotsForScenario } from '../models/Difficulty';
import { DifficultyService } from '../services/DifficultyService';

/** 杠杆刻度标签（必须在 1~MAX_LEVERAGE 之间，用于按真实比例排布） */
const LEVERAGE_TICKS: number[] = [1, 10, 20, 30, 40, 50];

/**
 * 追缴保证金触发倍数：净资产跌到「强平线 × 1.30」就提醒。
 * 原值 1.15 在困难档太窄：困难档 tickMs 仅 490 毫秒/天、强平线 40%（本金 8 万），
 * 15% 的缓冲只有 1.2 万，一根大阴线就能从触发点直接砸到强平线，弹窗形同虚设。
 * 1.30 把缓冲拉到 2.4 万，留出真正能操作的补仓时间。
 */
const MARGIN_CALL_RATIO: number = 1.30;

/**
 * 补仓目标倍数：补到「强平线 × 1.35」，比触发线高 5%。
 * 若与触发线同为 1.30，补完净资产恰好等于判定阈值，下一 tick 会立刻二次弹窗。
 */
const MARGIN_CALL_TARGET: number = 1.35;

/**
 * 自动填保证金时给「一手成本」留的余量。
 *
 * 若按一手成本原值填，价格只要涨 1 元，previewQty 就从 100 股掉到 99 股（0 手），
 * 又触发一次「不足一手」——输入框会天天跳。留 5% 缓冲后，
 * 要涨 5% 以上才会重新触发，频率降到可接受。
 */
const MARGIN_LOT_BUFFER: number = 1.05;

/** 随机盘保留的历史消息条数上限（活市场永不落幕，不设上限会一直涨） */
const RANDOM_EVENT_KEEP: number = 60;

/** 平仓比例快捷键：f 为占可平股数的比例，1 即全部 */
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

/** 持仓总览行数据（随机盘多标的） */
interface HoldingRow {
  id: string;
  name: string;
  code: string;
  priceText: string;
  /** 当日涨跌幅文案，如 +1.25% */
  changeText: string;
  /** 当日上涨 */
  changeUp: boolean;
  sharesText: string;
  pnlText: string;
  /** 盈亏颜色：true = 红（赚） */
  up: boolean;
  /** 持仓方向：1 多 / -1 空 / 0 空仓 */
  direction: number;
}

/**
 * 实时盯盘页：
 * - 定时器每 400ms 推进一个交易日，Canvas 分时曲线持续向右生长
 * - 买卖按钮常驻，随时可操作，账户现金/持仓/浮盈实时刷新
 * - 走到历史事件日自动暂停，弹出"历史现场"，关闭后继续
 */
@Component
export struct TradeView {
  /** 进入模式：history / random */
  @Prop mode: string = 'history';
  /** 历史剧本 id */
  @Prop scenarioId: string = AppConfig.DEFAULT_SCENARIO;
  /** 是否从存档继续 */
  @Prop resume: boolean = false;
  /**
   * 本局难度（0 休闲 / 1 标准 / 2 困难）。
   * 只用来知道「上级希望我是哪一档」，真正落地以 DifficultyService 为准：
   * 除了「继续存档」要按存档还原，其余入口一律用全局难度，
   * 避免 @Prop 迟一拍把玩家刚在主页改的档位顶回去。
   */
  @Prop difficulty: number = DIFF_NORMAL;
  /**
   * 应用前后台状态（EntryAbility.onForeground/onBackground 写入）。
   *
   * 为什么必须盯着这个：切后台／锁屏**不会**触发 aboutToDisappear，
   * 组件还在、setInterval 还在跑，玩家出去几十秒回来行情已经走完一大段。
   * 这里一旦检测到转后台就立刻暂停 + 存档，回来时停在原地等他点继续。
   */
  @StorageLink('app_foreground') @Watch('onForegroundChange') foreground: boolean = true;
  /** 是否因切后台而被自动暂停（用于回前台时给一句提示） */
  @State pausedByBackground: boolean = false;
  /**
   * 返回键存档信号（App.onBackPress 写入当前时间戳）。
   * 值用 number 而不是 boolean：同一次 tick 里「置 false 再置 true」会被
   * 状态管理合并成没变化，@Watch 不触发。时间戳保证每次值都不同。
   */
  @StorageLink('return_pending') @Watch('onReturnPending') returnPending: number = 0;
  /** 返回上一级（由 App 页注入） */
  onBack: () => void = () => {};
  /** 查看结算复盘（由 App 页注入） */
  onFinish: () => void = () => {};
  @State scenarioName: string = '加载中…';
  /** 本局难度参数（节奏 / 杠杆上限 / 强平线都从这里读） */
  @State diff: DifficultyConfig = difficultyAt(DIFF_NORMAL);
  /** 多标的：股票清单与选中 id（随机盘） */
  @State stockTabs: StockSpec[] = [];
  @State activeStockId: string = '';
  /** 持仓总览行数据（随机盘） */
  @State holdingRows: HoldingRow[] = [];
  /** 有持仓的股票行（持仓卡专用） */
  @State positionRows: HoldingRow[] = [];
  @State eraText: string = '';
  @State priceText: string = '--';
  @State changeText: string = '';
  @State changeUp: boolean = true;
  @State progressText: string = '';
  @State paused: boolean = false;
  @State finished: boolean = false;

  @State cashText: string = '--';
  @State sharesText: string = '0 股';
  @State avgCostText: string = '成本 --';
  @State pnlText: string = '0';
  @State pnlUp: boolean = true;
  @State chartMode: number = 0; // 0 = 分时线，1 = K线蜡烛

  // 账户衍生信息
  @State netText: string = '--';
  @State debtText: string = '0';
  @State feeText: string = '0';
  @State loanAvailText: string = '0';
  /**
   * 当前是否有负债（含杠杆融资），每次 syncAccount 重算。
   *
   * debtText 是格式化后的字符串，拿 `'0.00'` 判断不可靠，所以单独存一个布尔。
   * 困难档关闭的是「周转借款」，不是杠杆融资：用杠杆买入同样会记下
   * leveragePrincipal 并按日计息，那笔钱必须留出口还掉，
   * 否则玩家只能等平仓或被强平，利息白白吃掉净资产。
   */
  @State hasDebt: boolean = false;
  @State sellableText: string = '0 股';
  @State bankrupt: boolean = false;
  /** 已触发爆仓预警（净资产跌破预警线，自动暂停） */
  @State warned: boolean = false;
  /**
   * 当前净资产是否仍在追缴线之下（每次 syncAccount 重算）。
   *
   * 不能拿 `warned` 当这个判据：它只在强平那一刻置 true，
   * 结果「净资产已低于追缴线」这行提示被塞在 liquidated 的三元里，
   * 玩家永远只能看到强平那一句。
   */
  @State nearCall: boolean = false;
  /** 已触发维护保证金强平 */
  @State liquidated: boolean = false;

  // 下单面板（常驻，不再用弹层）
  @State marginText: string = '100000';
  /**
   * 上一次由程序自动写入的保证金金额（-1 = 没有自动填过）。
   *
   * 用途只有一个：判断输入框里那个数还是不是「系统给的」。
   * 价格天天在涨，一手成本跟着涨，写死的保证金会突然买不到一手；
   * 但玩家自己手输的数字不能被系统悄悄改掉 —— 所以只在
   * 「仍是自动值 且 已买不到一手」时兜底重填。
   */
  private autoMarginValue: number = -1;
  @State notionalText: string = '0';
  @State feePreviewText: string = '0';
  @State riskText: string = '--';
  @State buyBtnText: string = '做多';
  @State sellBtnText: string = '做空';
  @State tradeTip: string = '';
  /** 参数不成立时的常驻提示（保证金不够一手等），与点击后的 tradeTip 分开 */
  @State lotHint: string = '';
  /** 平仓/买回股数输入框：留空 = 全部可平 */
  @State closeQtyText: string = '';
  /** 当前最多能平多少股（0 = 无持仓，整块平仓输入不显示） */
  @State closeMaxQty: number = 0;
  /** 当前持仓方向：1 多 / -1 空 / 0 空仓（决定平仓区的措辞） */
  @State positionDir: number = 0;
  /** 杠杆倍数 */
  @State leverage: number = 1;

  // 贷款面板
  @State showLoan: boolean = false;
  /** 下单面板是否展开（默认收起为摘要行） */
  @State orderExpanded: boolean = false;
  @State loanAmountText: string = '100000';
  @State loanTip: string = '';
  // 利息明细
  @State debtPrincipalText: string = '0';
  @State debtInterestText: string = '0';
  @State dailyInterestText: string = '0';
  @State loanPreviewText: string = '';

  @State eventList: ScenarioEvent[] = [];
  /** 快讯条文案（随机盘，最新一条，5 秒后回到等待态） */
  @State newsText: string = '等待市场消息…';
  /** 标的下拉选择是否展开 */
  @State showStockPicker: boolean = false;
  @State introText: string = '';

  // ===== 平仓结果弹窗 =====
  /** 是否展示平仓结果（一键平仓后弹一次，代替干巴巴的 toast） */
  @State showCloseResult: boolean = false;
  /** 本次平仓的已实现盈亏（正=赚 负=亏），决定弹窗是恭喜还是安慰 */
  @State closePnl: number = 0;
  /** 弹窗副标题：说明平的是什么仓 */
  @State closeDesc: string = '';
  /** 本次平仓股数 */
  @State closeQty: number = 0;
  /** 是否为「平仓结果弹窗」引起的暂停（弹窗关掉后要自动继续） */
  @State pausedByResult: boolean = false;

  // ===== 追缴保证金弹窗 =====
  /** 是否展示追缴保证金提醒 */
  @State showMarginCall: boolean = false;
  /** 本次需要补足的金额（已按可用余额与差额算好） */
  @State marginCallNeed: number = 0;
  /** 当前净资产（弹窗展示用） */
  @State marginCallNet: number = 0;
  /** 当前强平线（弹窗展示用） */
  @State marginCallLine: number = 0;
  /** 可用余额不够时的提示（空串表示余额够） */
  @State marginCallShortage: string = '';
  /**
   * 本局已追加的保证金总额。
   *
   * 只给界面展示用；计算收益率基数请取 TradingService.injectedTotal ——
   * 那份数据会随存档一起持久化，重开 App 继续玩也不会丢。
   */
  @State injectedCash: number = 0;
  /** 上次同步时的注入总额，避免 onTick 里每帧重赋值触发无谓刷新 */
  private injectedSynced: number = -1;
  /** 本次跌破触发线是否已提醒过（防止同一次触发反复弹窗） */
  private marginCallShown: boolean = false;
  /**
   * 提醒开关：只在「弹窗正开着」时为 false，防止 onTick 重复打开同一个弹窗。
   *
   * 玩家点「放弃」后立刻重新打开 —— 规则是「每局只要到达这条线就提醒」，
   * 不限次数。若放弃后就永久闭嘴，行情再往下砸两次玩家都没机会补，
   * 直接被动强平，体验很差。同一段下跌不重复弹靠的是「重开行情后
   * 至少要再走一根 K 线才可能再次触发」，不会出现连弹。
   */
  private marginCallArmed: boolean = true;

  // ===== 融资确认弹窗（杠杆下单前必须过这一关）=====
  /**
   * 杠杆不是「参数」，是**借款**。所以点买入时不能直接成交，
   * 必须先告诉玩家这次要借多少、每天利息多少、借完总负债到多少，
   * 玩家确认后才真正下单 —— 这就是「贷款只能手动」的落地方式。
   */
  @State showBorrowConfirm: boolean = false;
  /** 本次将融资的金额 */
  @State borrowConfirmAmount: number = 0;
  /** 本次融资的每日利息 */
  @State borrowConfirmDaily: number = 0;
  /** 本次融资的年化利率 */
  @State borrowConfirmRate: number = 0;
  /** 成交后的总负债 */
  @State borrowConfirmTotalDebt: number = 0;
  /** 成交后的维持担保比例（0 表示无负债） */
  @State borrowConfirmRatio: number = 0;
  /** 待确认的买入股数 */
  private pendingBuyQty: number = 0;
  /** 下单面板里的融资提示（"本次融资 ¥90,000 · 日息 ¥197"） */
  @State borrowPreviewText: string = '';

  private prices: number[] = [];
  private currentPrice: number = 0;
  private lastRatio: number = 0;
  private timerId: number = -1;
  /** 图表组件引用：数据变化后主动触发重绘 */
  private chart: PriceChart | null = null;
  private eventScroller: Scroller = new Scroller();
  private tickCount: number = 0;
  /** 本局是否已计入结束统计（避免重复累计） */
  private roundCounted: boolean = false;
  /** 快讯条恢复等待态的计时器（随机盘专用） */
  private newsTimer: number = -1;

  aboutToAppear(): void {
    const host = this.getUIContext().getHostContext();
    if (host !== undefined) {
      AppContext.init(host.resourceManager);
    }
    /*
     * 难度的唯一真源是 DifficultyService（主页写入、EntryAbility 恢复）。
     *
     * 为什么**不能**直接信 this.difficulty（@Prop 入参）：
     * 组件复用时 aboutToAppear 不会重跑，而这个 @Prop 在部分场景下会滞后——
     * 家里从主页改了难度再进局，TradeView 可能还揣着上一次实例的旧档位，
     * setDifficulty(旧值) 会顺手把全局难度一起改回去。
     *
     * 只有「继续存档」例外：那一局的钱是自己打出来的，必须按存档里记的档位还原，
     * 不能被主页后来改的档位覆盖。
     */
    const snap: SaveSnapshot | null = this.resume ? SaveService.load() : null;
    const resumeDiff: number = (snap !== null && snap.difficulty !== undefined)
      ? DifficultyService.indexOfId(snap.difficulty)
      : this.difficulty;
    this.applyDifficulty(this.resume ? resumeDiff : DifficultyService.getIndex());
    if (this.resume) {
      if (snap !== null && snap.mode === 'random' && snap.live !== undefined) {
        this.loadRandomResume(snap);
      } else {
        this.loadScenarioResume(this.scenarioId);
      }
    } else if (this.mode === 'random') {
      this.loadRandom();
    } else {
      this.loadScenario(this.scenarioId);
    }
  }

  /**
   * 落地本局难度：写入 DifficultyService + TradingService，并刷新本地副本。
   * 所有「进新一局」的入口都必须走这里，否则会出现
   * 「主页显示困难、局内仍是标准」这种错位。
   */
  private applyDifficulty(index: number): void {
    AppContext.getTrading().setDifficulty(index);
    this.diff = DifficultyService.get();
    // 杠杆默认 1 倍；但若上次选中值超过本档上限，收回到上限
    if (this.leverage > this.diff.maxLeverage) {
      this.leverage = this.diff.maxLeverage;
    }
  }

  aboutToDisappear(): void {
    this.stopPlay();
    // 清理快讯计时器，避免组件销毁后回调
    if (this.newsTimer >= 0) {
      clearTimeout(this.newsTimer);
      this.newsTimer = -1;
    }
  }

  /**
   * 前后台切换回调。
   *
   * 转到后台：**先存档再暂停**。存档放前面是因为进程可能被系统回收，
   * 而 setInterval 在后台并不会老实等着，先落盘才安全。
   * 回到前台：保持暂停状态，由玩家自己点「继续」，不自动恢复 ——
   * 自动恢复等于把「回来时发生了什么」这件事藏起来，玩家会莫名其妙亏钱。
   */
  onForegroundChange(): void {
    if (this.finished || this.bankrupt) {
      return;
    }
    if (!this.foreground) {
      // 已经在暂停状态就不必再处理，避免重复存档
      if (this.paused) {
        return;
      }
      this.saveSnapshot();
      this.stopPlay();
      this.paused = true;
      this.pausedByBackground = true;
      return;
    }
    /*
     * 回到前台：行情仍保持暂停，但必须告诉玩家一声。
     * 不说的话他会看到「进度条不动、按钮写着继续」，以为是卡死了。
     * 提示完就把标志清掉，免得每次回前台都弹一遍。
     */
    if (this.pausedByBackground) {
      this.pausedByBackground = false;
      this.showTip('已为你暂停行情，点「继续」接着走');
    }
  }

  /**
   * 收到返回键信号：先存档，再弹「退出这一局？」。
   *
   * 为什么存档必须由本组件做：行情游标、账户快照、随机盘的生成器状态
   * 都只存在于 TradeView 里，App 页拿不到。
   */
  onReturnPending(): void {
    // 0 是初始值，不是有效信号；其余任何时间戳都表示「玩家按了返回键」
    if (this.returnPending <= 0) {
      return;
    }
    if (this.finished || this.bankrupt) {
      // 已结束的对局没有可丢的进度，直接返回
      this.onBack();
      return;
    }
    this.saveSnapshot();
    this.stopPlay();
    this.paused = true;
    // 弹窗放在下一个 tick：@Watch 回调时视图树可能还在更新中，
    // 同帧弹窗偶发不显示，延一帧最稳。
    setTimeout(() => {
      const ctx = this.getUIContext();
      ctx.showAlertDialog({
        title: '退出这一局？',
        message: '进度已保存，下次可从主页「继续上一局」接着玩。',
        autoCancel: true,
        primaryButton: {
          value: '继续玩',
          action: () => {
            // 玩家选择继续：把刚才因为暂停停下的行情接上。
            // 但如果这期间应用已经切到后台，就别再启动 —— 那会造成「后台还在跑」
            if (this.foreground) {
              this.startPlay();
            }
          }
        },
        secondaryButton: {
          value: '退出',
          action: () => {
            this.onBack();
          }
        }
      });
    }, 0);
  }

  async loadScenario(id: string): Promise<void> {
    try {
      await AppContext.getMarket().load(id);
      this.applyLoaded();
    } catch (err) {
      const e = err as Error;
      this.scenarioName = `加载失败：${e.message}`;
      // 预览器拿不到 resourceManager，剧本必然加载失败。给一段假数据，
      // 让曲线、进度、账户这些排版元素都能显示出来，方便调样式。
      if (AppConfig.PREVIEW_MODE) {
        this.mockFill();
      }
    }
  }

  /** 预览器专用：没有真实剧本时用一段正弦波价格 + 假账户填满页面 */
  private mockFill(): void {
    this.scenarioName = '示例剧本（预览）';
    const base: number = 100;
    const arr: number[] = [];
    for (let i = 0; i < 46; i++) {
      arr.push(base + Math.sin(i / 4) * 9 + Math.sin(i / 1.7) * 3 + i * 0.25);
    }
    this.prices = arr;
    this.currentPrice = arr[arr.length - 1];
    this.lastRatio = 0.012;
    this.progressText = `第 ${arr.length} 个交易日`;
    this.eraText = '';
    this.priceText = this.currentPrice.toFixed(2);
    this.changeText = '+1.20%';
    this.changeUp = true;
    this.cashText = this.formatMoney(this.diff.initCash);
    this.sharesText = '2,000';
    this.pnlText = '+8,420.00';
    this.pnlUp = true;
    this.netText = this.formatMoney(this.diff.initCash + 8420);
    this.debtText = '0.00';
    this.debtInterestText = '0.00';
    this.debtPrincipalText = '0';
    this.dailyInterestText = '0';
    // 可借额度 = 本金 × 本档借款倍数上限（困难档封额为 0）
    this.loanAvailText = this.formatMoney(this.diff.loanAllowed
      ? this.diff.initCash * this.diff.maxLoanMultiple : 0);
    this.sellableText = '2,000';
    this.feeText = '0.00';
    this.introText = '预览模式：未加载真实剧本，数据为示例值，仅用于检查排版。';
  }

  /** 从存档恢复：加载剧本后回拨游标、账户与曲线 */
  async loadScenarioResume(id: string): Promise<void> {
    try {
      await AppContext.getMarket().load(id);
      this.applyLoaded();
      const snap: SaveSnapshot | null = SaveService.load();
      if (snap === null || snap.scenarioId !== id) {
        return;
      }
      const market = AppContext.getMarket();
      market.setCursor(snap.cursor);
      // 本金随存档恢复；旧存档没这个字段时，沿用 setRules 按本剧本重算的值
      if (snap.initCash !== undefined) {
        AppContext.getTrading().setRunCash(snap.initCash);
      }
      AppContext.getTrading().restore(snap.account);
      this.prices = market.historyPrices();
      const bar: KLine | null = market.currentBar;
      if (bar !== null) {
        this.currentPrice = bar.price;
      }
      this.eventList = [];
      this.appendEvents(market.eventsPassed());
      this.stockTabs = market.stocks;
      if (market.stocks.length > 0) {
        this.activeStockId = market.activeStock === null ? market.stocks[0].id : market.activeStock.id;
      }
      this.syncValuationPrices();
      this.bankrupt = AppContext.getTrading().netAsset(this.currentPrice) <= 0;
      // 恢复出来就是爆仓档的存档，闸门要重新关上（applyLoaded 刚把它打开了）
      if (this.bankrupt) {
        AppContext.getTrading().closeTrading();
        this.closeOrderPanel();
      }
      AppContext.getTrading().updateNetTracking(this.currentPrice);
      this.syncMarketText();
      this.syncAccount();
      // 恢复后的现金来自存档，不是按新剧本重算的本金，面板要按它重填
      this.resetOrderPanel();
      this.chart?.redraw();
    } catch (err) {
      const e = err as Error;
      this.scenarioName = `恢复失败：${e.message}`;
    }
  }

  /** 保存当前对局快照（历史与随机都支持；已结束/爆仓不存） */
  saveSnapshot(): void {
    if (this.finished || this.bankrupt) {
      return;
    }
    const market = AppContext.getMarket();
    if (this.mode === 'random') {
      const live = market.liveMarket;
      if (live === null) {
        return;
      }
      const snap: SaveSnapshot = {
        mode: 'random',
        scenarioId: market.meta === null ? 'random-live' : market.meta.id,
        scenarioName: market.meta === null ? '' : market.meta.name,
        cursor: market.dayIndex,
        totalDays: market.totalDays,
        account: AppContext.getTrading().snapshot(),
        initCash: AppContext.getTrading().initCash,
        savedAt: new Date().toISOString(),
        difficulty: this.diff.id,
        live: live.serialize()
      };
      SaveService.save(snap);
      return;
    }
    const meta = market.meta;
    const snap: SaveSnapshot = {
      mode: 'history',
      scenarioId: this.scenarioId,
      scenarioName: meta === null ? '' : meta.name,
      cursor: market.dayIndex,
      totalDays: market.totalDays,
      account: AppContext.getTrading().snapshot(),
      initCash: AppContext.getTrading().initCash,
      savedAt: new Date().toISOString(),
      difficulty: this.diff.id
    };
    SaveService.save(snap);
  }

  /** 生成并载入一局随机行情（活市场：无限延续） */
  loadRandom(): void {
    try {
      const m: LiveRandomMarket = AppContext.getRandom().generateLive();
      AppContext.getMarket().loadLive(m);
      this.applyLoaded();
    } catch (err) {
      const e = err as Error;
      this.scenarioName = `生成失败：${e.message}`;
    }
  }

  /** 从存档恢复随机盘（活市场 + 账户） */
  loadRandomResume(snap: SaveSnapshot): void {
    if (snap.live === undefined) {
      this.loadRandom();
      return;
    }
    try {
      const m: LiveRandomMarket = LiveRandomMarket.restore(snap.live);
      AppContext.getMarket().loadLive(m);
      this.applyLoaded();
      const market = AppContext.getMarket();
      // 本金随存档恢复；旧存档没这个字段时，沿用 setRules 按本剧本重算的值
      if (snap.initCash !== undefined) {
        AppContext.getTrading().setRunCash(snap.initCash);
      }
      AppContext.getTrading().restore(snap.account);
      this.stockTabs = market.stocks;
      if (market.stocks.length > 0) {
        this.activeStockId = market.activeStock === null ? market.stocks[0].id : market.activeStock.id;
      }
      this.syncValuationPrices();
      const bar: KLine | null = market.currentBar;
      if (bar !== null) {
        this.currentPrice = bar.price;
      }
      // 曲线与事件列表必须按「已走过的部分」重建：随机盘续档后
      // 图上是空的、历史现场也是空的，玩家看不出自己上一局打到哪了
      this.prices = market.historyPrices();
      this.eventList = [];
      this.appendEvents(market.eventsPassed());
      this.bankrupt = AppContext.getTrading().netAsset(this.currentPrice) <= 0;
      // 恢复出来就是爆仓档的存档，闸门要重新关上（applyLoaded 刚把它打开了）
      if (this.bankrupt) {
        AppContext.getTrading().closeTrading();
        this.closeOrderPanel();
      }
      AppContext.getTrading().updateNetTracking(this.currentPrice);
      this.syncMarketText();
      this.syncAccount();
      // 恢复后的现金来自存档，不是按新剧本重算的本金，面板要按它重填
      this.resetOrderPanel();
      this.chart?.redraw();
      this.startPlay();
    } catch (err) {
      const e = err as Error;
      this.scenarioName = `恢复失败：${e.message}`;
    }
  }

  /** 随机模式：用户主动结束本局（唯一结束方式） */
  endRound(): void {
    this.stopPlay();
    this.paused = true;
    this.finished = true;
    // 关交易闸门：界面 disable + 服务层兜底，双保险
    AppContext.getTrading().closeTrading();
    // 展开态直接收起，玩家结束那一刻如果正开着下单面板，
    // 收起来比"留一个灰掉的按钮"更清楚地表达「这局打完了」
    this.closeOrderPanel();
    this.progressText = '已手动结束';
    SaveService.clear();
    this.finishRound();
  }

  /** 剧本载入后的页面初始化（历史与随机共用） */
  applyLoaded(): void {
    const market = AppContext.getMarket();
    /*
     * 每一局都是独立账户：先按本剧本规则重置。
     *
     * 本金不再取难度档那个固定值，而是「起点价 × 100 股 × 本档手数」——
     * 剧本点位从 381 到 29551，固定本金必然出现「一手都买不起」。
     * 万点级剧本（2008 / 2020）手数单独降到 3/2/2，避免本金上千万。
     */
    const rules = market.rules;
    const startBar: KLine | null = market.currentBar;
    const startPrice: number = startBar === null ? 0 : startBar.price;
    const lots: number = lotsForScenario(this.scenarioId, DifficultyService.getIndex());
    if (rules !== null) {
      AppContext.getTrading().setRules(rules, startPrice, lots);
    } else {
      AppContext.getTrading().reset();
    }
    /*
     * 把「开局第一天」的日期落位。
     *
     * reset() 会把 lastDate 清空，而只有 newDay() 才会写它；
     * 成交流水记的正是 lastDate。不补这一下，开局当天买的那一笔
     * date 就是空串 —— 复盘页按日期定位买卖点永远找不到它，
     * 流水那一列也只有一个空白。此时债务为 0，newDay 不会计息。
     */
    if (startBar !== null) {
      AppContext.getTrading().newDay(startBar.date);
    }
    // 多标的：注册独立记账并选中第一只
    const stocks: StockSpec[] = market.stocks;
    this.stockTabs = stocks;
    if (stocks.length > 0) {
      const ids: string[] = [];
      for (const st of stocks) {
        ids.push(st.id);
      }
      AppContext.getTrading().enableMultiStock(ids);
      this.activeStockId = stocks[0].id;
      market.selectStock(stocks[0].id);
    } else {
      this.activeStockId = '';
    }
    this.bankrupt = false;
    this.warned = false;
    this.liquidated = false;
    this.roundCounted = false;
    this.showLoan = false;
    // 追缴保证金：新一局重新上膛，已追加金额清零
    this.marginCallShown = false;
    this.marginCallArmed = true;
    this.showMarginCall = false;
    this.marginCallShortage = '';
    this.injectedCash = 0;
    this.injectedSynced = -1;
    const meta = market.meta;
    if (meta !== null) {
      this.scenarioName = meta.name;
      // 图表左上角只显示日期，年代信息不再画进图表
      this.eraText = '';
      this.introText = meta.intro;
    }
    this.eventList = [];
    // 补出第 1 天事件（否则加载当天的事件永远不会触发）
    this.appendEvents(market.eventsToday());
    AppContext.getAchievements().startSession();
    this.prices = [];
    const bar: KLine | null = market.currentBar;
    if (bar !== null) {
      this.prices.push(bar.price);
      this.currentPrice = bar.price;
    }
    this.finished = false;
    // 新一局开闸：只开交易闸门，不动账户。
    // （上面的 setRules / reset 已经按剧本规则重置过账户，这里不能再 reset 一次）
    AppContext.getTrading().openTrading();
    // 上一局结束时的收起状态要复位，否则新一局还停在上局"打完了"的样子
    this.orderExpanded = false;
    this.tradeTip = '';
    this.syncValuationPrices();
    AppContext.getTrading().updateNetTracking(this.currentPrice);
    this.syncMarketText();
    this.syncAccount();
    // 面板要在账户就绪后重置：保证金依赖当前现金与一手成本
    this.resetOrderPanel();
    this.chart?.redraw();
    this.startPlay();
  }

  startPlay(): void {
    this.stopPlay();
    this.paused = false;
    // 节奏由难度决定：休闲 1.2s / 标准 0.78s / 硬核 0.49s
    this.timerId = setInterval(() => {
      this.onTick();
    }, this.diff.tickMs);
  }

  stopPlay(): void {
    if (this.timerId >= 0) {
      clearInterval(this.timerId);
      this.timerId = -1;
    }
  }

  /** 行情推进到暂停/结束：随机盘永远显示"继续" */
  togglePause(): void {
    if (this.finished) {
      if (this.mode === 'random') {
        // 随机盘已结束：去复盘页
        this.onFinish();
      } else {
        this.replay();
      }
      return;
    }
    if (this.paused) {
      // 继续：光把 paused 翻成 false 不够 —— 暂停时 stopPlay() 已经把
      // setInterval 清掉了，没有定时器就不会再触发 onTick，行情会彻底停住。
      // 必须重新起一个定时器才真的动起来。
      this.pausedByBackground = false;
      this.startPlay();
    } else {
      this.stopPlay();
      this.paused = true;
    }
  }

  /** 把事件加入列表：历史剧本累积保留；随机盘弹快讯，但同样保留历史 */
  appendEvents(events: ScenarioEvent[]): void {
    if (events.length === 0) {
      return;
    }
    if (this.mode === 'random') {
      /*
       * 快讯条只展示最新一条，但历史消息必须真的留下来。
       * 续档时是拿 eventsPassed() 一次性补喂的 ——
       * 如果只「闪一下最后一条」，等于这段历史根本没恢复，
       * 玩家回看时只看得到一条 5 秒后消失的提示。
       */
      this.eventList = this.eventList.concat(events);
      if (this.eventList.length > RANDOM_EVENT_KEEP) {
        this.eventList = this.eventList.slice(this.eventList.length - RANDOM_EVENT_KEEP);
      }
      const last: ScenarioEvent = events[events.length - 1];
      this.newsText = `${last.title}：${last.desc}`;
      if (this.newsTimer >= 0) {
        clearTimeout(this.newsTimer);
      }
      this.newsTimer = setTimeout(() => {
        this.newsText = '等待市场消息…';
        this.newsTimer = -1;
      }, 5000);
      return;
    }
    // 历史现场：累积保留，滚动到底部
    for (const ev of events) {
      this.eventList = this.eventList.concat([ev]);
    }
    setTimeout(() => {
      this.eventScroller.scrollEdge(Edge.Bottom);
    }, 60);
  }

  /** 重播：历史剧本从头再来，随机模式重新生成一局 */
  replay(): void {
    // 重播走不到 aboutToAppear（组件被复用），必须自己重新对齐一次难度：
    // 玩家可能刚回主页把难度从标准改成困难，这一局重开就该按困难算
    this.applyDifficulty(DifficultyService.getIndex());
    if (this.mode === 'random') {
      this.loadRandom();
      return;
    }
    const market = AppContext.getMarket();
    market.restart();
    // 重播也走 setRules：玩家可能刚在主页改了难度，手数要跟着重算，
    // 直接 reset 会沿用上一局的本金
    const rb: KLine | null = market.currentBar;
    const rp: number = rb === null ? 0 : rb.price;
    const rl: number = lotsForScenario(this.scenarioId, DifficultyService.getIndex());
    if (market.rules !== null) {
      AppContext.getTrading().setRules(market.rules, rp, rl);
    } else {
      AppContext.getTrading().reset();
    }
    // 同 applyLoaded：重播后第一天的成交也要有日期可记
    if (rb !== null) {
      AppContext.getTrading().newDay(rb.date);
    }
    this.prices = [];
    const bar: KLine | null = market.currentBar;
    if (bar !== null) {
      this.prices.push(bar.price);
      this.currentPrice = bar.price;
    }
    this.finished = false;
    this.paused = false;
    this.roundCounted = false;
    /*
     * 爆仓 / 强平 / 预警三个标志必须一起复位。
     *
     * 上一局如果是「触及强平线 → 强平 → 资不抵债」收场，这三个标志
     * 会一直是 true：重播时 advanced 的 tick 里 `!this.liquidated` 不成立，
     * 新一局第一次跌破强平线不会强平；顶部还会挂着上一局的
     * 「⚠ 已触及维护保证金线」。本金换了、仓位清了，状态却没清零。
     */
    this.bankrupt = false;
    this.liquidated = false;
    this.warned = false;
    // loadRandom 走 applyLoaded 已经复位过面板；历史剧本走这里，要自己复位
    this.orderExpanded = false;
    this.tradeTip = '';
    this.marginCallShown = false;
    this.marginCallArmed = true;
    this.showMarginCall = false;
    this.marginCallShortage = '';
    this.injectedCash = 0;
    this.injectedSynced = -1;
    if (this.mode === 'random' && this.stockTabs.length > 0) {
      this.activeStockId = this.stockTabs[0].id;
      AppContext.getMarket().selectStock(this.activeStockId);
    }
    AppContext.getTrading().updateNetTracking(this.currentPrice);
    this.eventList = [];
    this.appendEvents(market.eventsToday()); // 补出第 1 天事件
    AppContext.getAchievements().startSession();
    this.syncMarketText();
    this.syncAccount();
    // 重播后本金可能随难度变了，保证金要按新现金重算一次
    this.resetOrderPanel();
    this.chart?.redraw();
    this.startPlay();
  }

  /** 每个 tick 推进一步行情 */
  onTick(): void {
    if (this.paused || this.finished) {
      return;
    }
    const market = AppContext.getMarket();
    const events: ScenarioEvent[] = market.advance();
    const bar: KLine | null = market.currentBar;
    if (bar === null) {
      return;
    }
    this.currentPrice = bar.price;
    this.prices.push(bar.price);
    const trading = AppContext.getTrading();
    trading.newDay(bar.date);
    this.syncValuationPrices();
    trading.updateNetTracking(bar.price);
    this.syncMarketText();
    this.syncAccount();
    // 价格涨了会让「刚够一手」的保证金失效，这里按当前价兜一次
    this.autoFitMargin();
    this.chart?.redraw();
    const netNow: number = trading.netAsset(bar.price);
    // 强平线随难度变化（困难档净资产跌到 40% 就会被强平）
    const liquidateLine: number = trading.liquidateLine;
    // 维护保证金强平：净资产跌破强平线 → 强制平掉全部持仓。
    //
    // 必须同时满足「还有仓位」和「还有负债」：
    // - 空仓时净值低是既定结果，没有仓位可以平，硬判会每 tick 弹一次
    //   「仓位已被强制平仓」，而玩家手里根本没有仓位；
    // - 无负债（1 倍全款）不存在对手方风险，现实券商也不会强平，
    //   强行平掉只是剥夺了等待反弹的机会。
    if (!this.liquidated && !this.bankrupt
      && this.hasAnyPosition() && trading.debt > 0
      && netNow <= liquidateLine) {
      this.liquidated = true;
      this.warned = true;
      this.liquidateAll(bar.price);
      // 平仓后立即用现金清偿债务，防止残留负债继续按日计息
      const settled: number = trading.settleDebt();
      this.syncValuationPrices();
      this.syncAccount();
      this.paused = true;
      if (trading.netAsset(bar.price) <= 0) {
        this.bankrupt = true;
        trading.closeTrading();
        this.closeOrderPanel();
        this.progressText = '已爆仓';
        this.showTip('触及维护保证金线，强平后资不抵债，已爆仓（负债已核销）');
        SaveService.clear();
      } else {
        this.progressText = '已强制平仓';
        this.showTip(`⚠ 触及维护保证金线，仓位已被强制平仓，已用现金偿还债务 ${this.formatMoney(settled)}`);
      }
    }
    // 爆仓：净资产 ≤ 0
    if (!this.bankrupt && trading.netAsset(bar.price) <= 0) {
      this.bankrupt = true;
      this.liquidated = true;
      trading.closeTrading();
      // 爆仓时强制结清剩余持仓并核销债务，避免"已爆仓却仍欠巨债"；
      // 若已无持仓/无债务，两个调用都是无害空操作
      this.liquidateAll(bar.price);
      trading.settleDebt();
      this.syncValuationPrices();
      this.syncAccount();
      this.paused = true;
      this.closeOrderPanel();
      this.progressText = '已爆仓';
      this.showTip('净资产归零，已爆仓（负债已核销）');
      SaveService.clear();
    }
    // 追缴保证金的判定这次不再写在这里。
    // 它必须等本 tick 的强平 / 爆仓分支把仓位和债务重置完之后再判，
    // 否则拿的是平仓前的净值 —— 仓位已清零、债务已结清，
    // 仍然会弹一次「请追加保证金」，而且弹窗里的数字全对不上。
    // 具体见本函数末尾的 checkMarginCall()。
    if (market.finished) {
      this.finished = true;
      this.stopPlay();
      // 剧本播完同样是「局终」，一并关掉交易闸门
      trading.closeTrading();
      this.closeOrderPanel();
      this.progressText = '剧本终结';
      SaveService.clear();
    }
    if (events.length > 0) {
      // 不打断行情：事件累积到历史现场列表，可滑动回看
      this.appendEvents(events);
    }
    // 每推进一天判定一次成就（如做空持仓、杠杆、净资产达标）
    this.checkAchievements();
    this.finishRound();
    // 每 5 个交易日存一次档，防止异常退出丢进度
    this.tickCount += 1;
    if (this.tickCount % 5 === 0) {
      this.saveSnapshot();
    }
    // 放在最后：此时仓位、债务、结算状态都已经定型，净值读数才是真的
    this.checkMarginCall(bar.price, liquidateLine);
  }

  /**
   * 追缴保证金提醒（每 tick 结束时判定）。
   *
   * 三件事必须一起做对，否则就是「每 0.5~1.2 秒弹一次」的死循环：
   *
   * 1. 净值要按**当前真实状态**重算。强平分支执行完时，本 tick 开头算的
   *    netNow 已经是历史读数（仓位清零、债务结清后的净值高得多），
   *    继续拿它比追缴线就是凭一个已经不存在的风险去提醒。
   * 2. 已经强平 / 爆仓 / 局终就不再问 —— 没有仓位可以补救了。
   * 3. 玩家点「放弃」后**不能**立刻复位开关。净值仍在线下，
   *    下一个 tick 会原样再触发一次。改成「回到线上才复位」：
   *    一段下跌只提醒一次，反弹回来再跌才会再提醒。
   */
  checkMarginCall(price: number, liquidateLine: number): void {
    const t = AppContext.getTrading();
    if (this.bankrupt || this.liquidated || this.finished || t.isClosed()) {
      return;
    }
    // 没有仓位就没有「补保证金」的意义：强平后净值偏低是结果，
    // 不是风险；这里再弹窗只会让玩家以为还有仓位没处理
    if (!this.hasAnyPosition()) {
      return;
    }
    const net: number = t.netAsset(price);
    const callLine: number = liquidateLine * MARGIN_CALL_RATIO;
    if (net > callLine) {
      // 回升到安全区：下一轮下跌重新具备提醒资格
      if (this.marginCallShown) {
        this.marginCallShown = false;
        this.marginCallArmed = true;
      }
      return;
    }
    if (this.marginCallShown || !this.marginCallArmed) {
      return;
    }
    this.marginCallShown = true;
    this.marginCallArmed = false;
    this.warned = true;
    // 用刚算出的净值，而不是本 tick 开头的旧读数
    this.openMarginCall(net, liquidateLine);
  }

  /** 组装成就判定上下文 */
  buildAchievementContext(): AchievementContext {
    const market = AppContext.getMarket();
    const trading = AppContext.getTrading();
    const bar: KLine | null = market.currentBar;
    const price: number = bar === null ? this.currentPrice : bar.price;
    return {
      scenarioId: this.scenarioId,
      mode: this.mode,
      dayIndex: market.dayIndex,
      totalDays: market.totalDays,
      finished: this.finished,
      bankrupt: this.bankrupt,
      netAsset: trading.netAsset(price),
      initCash: trading.initCash,
      price: price,
      shares: trading.shares(this.stockId()),
      maxDrawdown: trading.maxDrawdown,
      tradeCount: trading.tradeCount,
      buyCount: trading.buyCount,
      sellCount: trading.sellCount,
      closedCount: trading.closedCount,
      winRate: trading.winRate,
      maxLeverage: trading.maxLeverageUsed,
      totalBorrowed: trading.totalBorrowed
    };
  }

  /** 弹出解锁提示 */
  notifyAchievements(gained: AchievementDef[]): void {
    if (gained.length === 0) {
      return;
    }
    if (gained.length === 1) {
      this.showTip(`解锁成就「${gained[0].name}」`);
      return;
    }
    let names: string = '';
    for (const a of gained) {
      names = names === '' ? a.name : `${names}、${a.name}`;
    }
    this.showTip(`解锁 ${gained.length} 个成就：${names}`);
  }

  /** 判定普通成就 */
  checkAchievements(): void {
    if (this.bankrupt || this.finished) {
      return;
    }
    const gained: AchievementDef[] = AppContext.getAchievements().check(this.buildAchievementContext());
    this.notifyAchievements(gained);
  }

  /** 一局结束时累计统计并判定收尾成就（每局只算一次） */
  finishRound(): void {
    if (this.roundCounted || (!this.finished && !this.bankrupt)) {
      return;
    }
    this.roundCounted = true;
    const ctx: AchievementContext = this.buildAchievementContext();
    // 战绩与成就共用同一份上下文、同一个「每局只算一次」的闸门。
    // 绝对不能挪到结算页去写：结算页每次进入都会重跑 loadData，会重复记一局。
    this.saveRecord(ctx);
    const gained: AchievementDef[] = AppContext.getAchievements().finishRound(ctx);
    this.notifyAchievements(gained);
  }

  /**
   * 写入一条历史战绩。
   * 场景名与难度名都要落中文，不能只存 id —— 以后改名了老记录会跟着变。
   */
  saveRecord(ctx: AchievementContext): void {
    const market = AppContext.getMarket();
    const trading = AppContext.getTrading();
    const meta = market.meta;
    const diff = this.diff;
    const initCash: number = trading.initCash;
    const base: number = initCash > 0 ? initCash : diff.initCash;
    // 收益率基数 = 初始本金 + 本局追加的保证金。
    // 玩家自掏腰包救急不该被扣收益率：不加上这笔钱，
    // 补过仓的玩家分母偏小、收益率会被系统性压低，等于惩罚自救行为。
    const injected: number = trading.injectedTotal;
    const rateBase: number = base + injected;
    const rate: number = rateBase > 0 ? (ctx.netAsset - rateBase) / rateBase : 0;

    // 同期标的涨跌：用整段行情首尾价算，「什么都不做」的参照线
    let bench: number = 0;
    const prices: number[] = market.historyPrices();
    if (prices.length >= 2 && prices[0] > 0) {
      bench = (prices[prices.length - 1] - prices[0]) / prices[0];
    }

    const now: number = Date.now();
    const rec: RoundRecord = {
      id: `${now}-${Math.floor(Math.random() * 10000)}`,
      finishedAt: now,
      mode: this.mode,
      scenarioId: this.scenarioId,
      scenarioName: meta === null ? (this.mode === 'random' ? '随机模拟' : '历史剧本') : meta.name,
      difficultyId: diff.id,
      difficultyName: diff.name,
      initCash: base,
      netAsset: ctx.netAsset,
      returnRate: rate,
      maxDrawdown: ctx.maxDrawdown,
      verdict: '',
      aiComment: '',
      benchDiff: (rate - bench) * 100,
      tradeCount: ctx.tradeCount,
      winRate: ctx.winRate,
      maxLeverage: ctx.maxLeverage,
      totalBorrowed: ctx.totalBorrowed,
      dayIndex: ctx.dayIndex,
      totalDays: ctx.totalDays,
      bankrupt: ctx.bankrupt,
      pinned: false,
      pinnedAt: 0
    };
    AppContext.getRecords().add(rec);
  }

  syncMarketText(): void {
    const market = AppContext.getMarket();
    const bar: KLine | null = market.currentBar;
    if (bar === null) {
      return;
    }
    this.priceText = bar.price.toFixed(2);
    const ratio: number = market.dayChangeRatio();
    this.lastRatio = ratio;
    this.changeUp = ratio >= 0;
    const sign: string = ratio >= 0 ? '+' : '';
    this.changeText = `${sign}${(ratio * 100).toFixed(2)}%`;
    if (!this.finished) {
      if (market.isLive) {
        // 图表左上角只留日期（第 N 个交易日），后缀「· 无限延续」不进图表
        this.progressText = `第 ${market.dayIndex + 1} 个交易日`;
      } else {
        this.progressText = `第 ${market.dayIndex + 1} 个交易日`;
      }
    }
  }

  syncAccount(): void {
    const t = AppContext.getTrading();
    const sid: string | null = this.stockId();
    const shares: number = t.shares(sid);
    this.cashText = this.formatMoney(t.cash);
    if (shares > 0) {
      this.sharesText = `多 ${shares} 股`;
    } else if (shares < 0) {
      this.sharesText = `空 ${-shares} 股`;
    } else {
      this.sharesText = '0 股';
    }
    if (shares !== 0) {
      const avg: number = t.avgCost(sid);
      this.avgCostText = shares > 0 ? `成本 ${avg.toFixed(2)}` : `卖空均价 ${avg.toFixed(2)}`;
      const pnl: number = t.pnl(this.currentPrice, sid);
      this.pnlUp = pnl >= 0;
      this.pnlText = `${pnl >= 0 ? '+' : '-'}${this.formatMoney(Math.abs(pnl))}`;
    } else {
      this.avgCostText = '成本 --';
      this.pnlUp = true;
      this.pnlText = '0';
    }
    const net: number = t.netAsset(this.currentPrice);
    this.netText = `${net < 0 ? '-' : ''}${this.formatMoney(Math.abs(net))}`;
    /*
     * 强平过一次后，只要重新建仓，风控闸门必须重新上膛。
     * liquidated 只在开新局 / 重播时复位，不处理这里的话：
     * 强平后继续交易既不会再触发强平，也不会再追缴，
     * 等于「死过一次就免疫风控」，只剩净资产 ≤ 0 的爆仓兜底。
     */
    if (this.liquidated && this.hasAnyPosition()) {
      this.liquidated = false;
      this.warned = false;
      this.marginCallShown = false;
      this.marginCallArmed = true;
    }
    // 追缴线是「强平线 × 追缴倍数」，与 onTick 的判定同源；
    // 只有还持有仓位时才提示——仓位已经清空，补钱也无仓可救
    this.nearCall = this.hasAnyPosition()
      && net > 0 && net <= t.liquidateLine * MARGIN_CALL_RATIO;
    this.debtText = this.formatMoney(t.debt);
    // 有无负债决定困难档要不要露出还款卡：0.5 元以下按无负债处理，
    // 四舍五入后就是 0，不值得为几毛钱留一个入口。
    this.hasDebt = t.debt > 0.5;
    this.feeText = this.formatMoney(t.feeTotal);
    this.loanAvailText = this.formatMoney(t.loanAvailable);
    this.sellableText = `${t.sellableShares(sid)} 股`;
    this.debtPrincipalText = this.formatMoney(t.debtPrincipal);
    this.debtInterestText = this.formatMoney(t.debtInterest);
    this.dailyInterestText = this.formatMoney(t.dailyInterest);
    // 注入总额以服务端为准（会随存档恢复），仅在数值变化时赋值以免每帧刷新
    if (this.injectedSynced !== t.injectedTotal) {
      this.injectedSynced = t.injectedTotal;
      this.injectedCash = t.injectedTotal;
    }
    this.syncHoldings();
    this.updatePreview();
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

  /** 多标的辅助：当前股票 id（单标的模式返回 null） */
  stockId(): string | null {
    return this.stockTabs.length > 0 ? this.activeStockId : null;
  }

  /**
   * 当前是否还持有任意仓位（多标的逐个查）。
   *
   * 追缴/强平只对「有仓位可救」的局面有意义；强平后仓位清零，
   * 不能因为净值还低就继续弹「保证金不足」。
   */
  hasAnyPosition(): boolean {
    const t = AppContext.getTrading();
    if (this.stockTabs.length === 0) {
      return t.shares(null) !== 0;
    }
    for (const st of this.stockTabs) {
      if (t.shares(st.id) !== 0) {
        return true;
      }
    }
    return false;
  }

  /** 行情推进后刷新所有股票的估值价（多标的） */
  syncValuationPrices(): void {
    if (this.stockTabs.length === 0) {
      return;
    }
    const market = AppContext.getMarket();
    const map: Record<string, number> = {};
    for (const st of this.stockTabs) {
      const bar: KLine | null = market.barAt(st.id, market.dayIndex);
      if (bar !== null) {
        map[st.id] = bar.price;
      }
    }
    AppContext.getTrading().setValuationPrices(map);
  }

  /** 切换选中股票 */
  pickStock(id: string): void {
    if (this.activeStockId === id) {
      return;
    }
    this.activeStockId = id;
    this.closeQtyText = '';
    AppContext.getMarket().selectStock(id);
    // 重画当前股票的曲线与账户栏
    this.prices = AppContext.getMarket().historyPrices();
    const bar: KLine | null = AppContext.getMarket().currentBar;
    if (bar !== null) {
      this.currentPrice = bar.price;
    }
    this.syncMarketText();
    this.syncAccount();
    this.chart?.redraw();
  }

  /** 刷新持仓总览（随机盘）：每只股票一行，含持仓方向与浮动盈亏 */
  syncHoldings(): void {
    if (this.stockTabs.length === 0) {
      return;
    }
    const market = AppContext.getMarket();
    const t = AppContext.getTrading();
    const rows: HoldingRow[] = [];
    const held: HoldingRow[] = [];
    for (const st of this.stockTabs) {
      const bar: KLine | null = market.barAt(st.id, market.dayIndex);
      const price: number = bar === null ? 0 : bar.price;
      const prev: KLine | null = market.dayIndex > 0 ? market.barAt(st.id, market.dayIndex - 1) : null;
      let ratio: number = 0;
      if (prev !== null && prev.price > 0) {
        ratio = (price - prev.price) / prev.price;
      }
      const shares: number = t.shares(st.id);
      let direction: number = 0;
      let sharesText: string = '空仓';
      let pnl: number = 0;
      if (shares > 0) {
        direction = 1;
        sharesText = `多 ${shares} 股`;
        pnl = t.pnl(price, st.id);
      } else if (shares < 0) {
        direction = -1;
        sharesText = `空 ${-shares} 股`;
        pnl = t.pnl(price, st.id);
      }
      const row: HoldingRow = {
        id: st.id,
        name: st.name,
        code: st.code,
        priceText: price.toFixed(2),
        changeText: `${ratio >= 0 ? '+' : ''}${(ratio * 100).toFixed(2)}%`,
        changeUp: ratio >= 0,
        sharesText: sharesText,
        pnlText: pnl === 0 ? '0' : `${pnl >= 0 ? '+' : '-'}${this.formatMoney(Math.abs(pnl))}`,
        up: pnl >= 0,
        direction: direction
      };
      rows.push(row);
      if (direction !== 0) {
        held.push(row);
      }
    }
    this.holdingRows = rows;
    this.positionRows = held;
  }

  /** 当前选中股票名称 */
  activeStockName(): string {
    for (const st of this.stockTabs) {
      if (st.id === this.activeStockId) {
        return st.name;
      }
    }
    return '--';
  }

  /** 当前选中股票代码 */
  activeStockCode(): string {
    for (const st of this.stockTabs) {
      if (st.id === this.activeStockId) {
        return st.code;
      }
    }
    return '';
  }

  /** 有持仓的股票只数（持仓卡徽标） */
  positionCount(): number {
    let n: number = 0;
    for (const r of this.holdingRows) {
      if (r.direction !== 0) {
        n += 1;
      }
    }
    return n;
  }

  // ===== 追缴保证金 =====

  /**
   * 打开追缴提醒：暂停行情并算好需要补多少。
   *
   * 补仓金额 = 「强平线 × 1.35」- 当前净资产。
   *
   * 这里补的钱是**外部注资**（injectCash：加现金、不记负债），
   * 所以不能用 `t.cash` 判断「够不够」—— 满仓临近强平的人可用余额本来就是 0，
   * 按余额拦会让按钮永远置灰，弹窗等于只能点「放弃」。
   * 只有注资真的被服务端拒绝时，才把原因写进 shortage。
   */
  openMarginCall(netNow: number, liquidateLine: number): void {
    this.stopPlay();
    this.paused = true;
    this.progressText = '⚠ 保证金不足';
    this.marginCallNet = netNow;
    this.marginCallLine = liquidateLine;
    const target: number = liquidateLine * MARGIN_CALL_TARGET;
    const need: number = Math.max(0, Math.ceil(target - netNow));
    this.marginCallNeed = need;
    this.marginCallShortage = '';
    this.showMarginCall = true;
  }

  /** 确认追加保证金：从场外注资，净资产随之上升（不计负债、不产生利息） */
  confirmMarginCall(): void {
    const t = AppContext.getTrading();
    const need: number = this.marginCallNeed;
    if (need <= 0) {
      this.dismissMarginCall(true);
      return;
    }
    const r: Result<Account> = t.injectCash(need);
    if (!r.ok) {
      this.marginCallShortage = r.message;
      return;
    }
    this.injectedCash += need;
    this.injectedSynced = t.injectedTotal;
    this.showMarginCall = false;
    this.marginCallShortage = '';
    // 补齐后净资产已回到触发线之上。
    // 这里**不**强行复位开关：交给 checkMarginCall 的「回升复位」判断，
    // 万一补完仍在追缴线下方（补的只是差额，行情又跌），
    // 也需要等下一次真正回升才能再次提醒，否则又是连弹。
    this.syncAccount();
    this.saveSnapshot();
    this.showTip(`已追加保证金 ¥${this.formatMoney(need)}，本局继续`);
    if (!this.finished && !this.bankrupt && !this.isTradingClosed()) {
      this.startPlay();
      this.progressText = `第 ${AppContext.getMarket().dayIndex + 1} 个交易日`;
    }
  }

  /**
   * 关闭追缴弹窗并继续行情。
   *
   * - resumed=true：已经处理完了（金额为 0 之类），维持现状
   * - resumed=false：玩家选择「放弃」，继续跑行情，真跌到强平线就强平
   *
   * 「放弃」后**不复位** marginCallShown：净值还在追缴线下方，
   * 一复位下一个 tick 就会原样再触发一次，变成每 0.5~1.2 秒一个弹窗、
   * 根本没法操作。改成等净值回升到线上由 checkMarginCall 复位 ——
   * 规则变成「一段下跌只提醒一次，反弹后再跌才会再提醒」。
   */
  dismissMarginCall(resumed: boolean = false): void {
    this.showMarginCall = false;
    this.marginCallShortage = '';
    if (resumed) {
      // 已处理完，允许后续重新提醒
      this.marginCallShown = false;
      this.marginCallArmed = true;
    }
    if (!this.finished && !this.bankrupt && !this.isTradingClosed()) {
      this.startPlay();
      this.progressText = `第 ${AppContext.getMarket().dayIndex + 1} 个交易日`;
    }
  }

  /** 统一 Toast，内部捕获异常，使用组件上下文推荐写法 */
  showTip(msg: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message: msg, duration: 1400 });
    } catch (err) {
      const e = err as Error;
      console.info(`[StockLab] toast 失败: ${e.message}`);
    }
  }

  // ===== 下单面板 =====

  /** 保证金输入变化 */
  setMargin(v: string): void {
    this.marginText = v;
    this.tradeTip = '';
    this.updatePreview();
  }

  /** 一键填满可用现金（预留手续费：所需现金 = 保证金 × (1 + 杠杆 × 费率)） */
  fillMarginMax(): void {
    const t = AppContext.getTrading();
    const rate: number = this.currentFeeRate();
    const maxMargin: number = t.cash / (1 + this.leverage * rate);
    this.marginText = `${Math.max(0, Math.floor(maxMargin))}`;
    // 玩家主动按了 MAX，不再让系统按一手成本去改它
    this.autoMarginValue = -1;
    this.tradeTip = '';
    this.updatePreview();
  }

  /** 杠杆变化（滑块） */
  setLeverage(v: number): void {
    this.leverage = Math.max(1, Math.min(Math.round(v), this.diff.maxLeverage));
    this.tradeTip = '';
    this.updatePreview();
    // 降低杠杆会抬高一手成本，可能立刻买不动了；抬高则不触发
    this.autoFitMargin();
  }

  parseMargin(): number {
    const n: number = parseInt(this.marginText, 10);
    if (isNaN(n) || n <= 0) {
      return 0;
    }
    return n;
  }

  currentFeeRate(): number {
    const rules = AppContext.getMarket().rules;
    if (rules === null) {
      return 0;
    }
    return rules.feeRate;
  }

  /** 保证金 × 杠杆 折算成整手股数（手续费也占现金，算进去才不会「满仓差一点」） */
  previewQty(): number {
    const margin: number = this.parseMargin();
    if (margin <= 0 || this.currentPrice <= 0) {
      return 0;
    }
    // 每 1 股要花的自有现金 = 价格 / 杠杆 + 手续费。
    // 只按 保证金×杠杆 折算，在保证金用满时会多算一手，
    // 点下去又被「现金不足（含手续费）」拦回来。
    const perShare: number = this.currentPrice / this.leverage + this.currentPrice * this.currentFeeRate();
    const qty: number = Math.floor(margin / perShare / 100) * 100;
    return qty > 0 ? qty : 0;
  }

  /** 一手（100 股）至少要多少自有资金：股数按整手撮合，不够一手就是下不进去 */
  minMarginOneLot(): number {
    if (this.currentPrice <= 0) {
      return 0;
    }
    return this.currentPrice * 100 * (1 / this.leverage + this.currentFeeRate());
  }

  /**
   * 进新一局时把保证金填成「至少够开 1 手」。
   *
   * 本金现在按手数给（10/5/3 手），但「本金 10%」在点位高的剧本里
   * 可能还不到一手成本：2020 疫情困难档本金 886 万、一手 295 万，
   * 10% 只有 88 万，沿用旧逻辑照样提示「不足一手」。
   * 所以这里按一手成本兜底，取「本金 10%」与「一手成本 × 1.05」的较大值。
   * 1.05 的余量见 MARGIN_LOT_BUFFER：不留余量的话价格涨一点就又会掉回「不足一手」。
   */
  resetOrderPanel(): void {
    const cash: number = AppContext.getTrading().cash;
    this.closeQtyText = '';
    this.tradeTip = '';
    this.leverage = 1;
    const price: number = this.currentPrice;
    if (price <= 0 || cash <= 0) {
      this.marginText = `${Math.max(0, Math.round(cash * 0.1))}`;
      this.autoMarginValue = -1; // 行情没就绪，不参与自动校正
      this.updatePreview();
      return;
    }
    const oneLot: number = price * 100 * (1 + this.currentFeeRate());
    const target: number = Math.max(cash * 0.1, oneLot * MARGIN_LOT_BUFFER);
    // 向上取整：小于一手成本一点点，previewQty 就会算成 99 股 → 0 手
    const v: number = Math.min(cash, Math.ceil(target));
    this.marginText = `${v}`;
    this.autoMarginValue = v;
    this.updatePreview();
  }

  /**
   * 行情推进后校正保证金。
   *
   * 保证金填的是「金额」，而一手成本 = 价格 × 100 会随行情上涨；
   * 进局时刚好够一手的那个数，价格一涨就买不动了 ——
   * 表现就是「股市一涨，立刻又提示不足一手」。
   *
   * 所以每个 tick 检查一次：只要输入框里还是系统给的数（玩家没手动改），
   * 且当前已买不到一手、现金却买得起，就按当前价重新兜到一手。
   * 玩家手输过的数字一律不动，避免「改了我填的数」。
   */
  autoFitMargin(): void {
    if (this.autoMarginValue < 0) {
      return;
    }
    if (Math.abs(this.parseMargin() - this.autoMarginValue) >= 0.5) {
      return; // 已被玩家改成别的数，交给玩家自己决定
    }
    if (this.previewQty() > 0) {
      return; // 还买得到，不动
    }
    const need: number = this.minMarginOneLot();
    const cash: number = AppContext.getTrading().cash;
    if (need <= 0 || cash < need) {
      return; // 现金真的不够一手，交给 orderBlockReason 说清楚
    }
    const v: number = Math.min(cash, Math.ceil(need * MARGIN_LOT_BUFFER));
    this.marginText = `${v}`;
    this.autoMarginValue = v;
    this.updatePreview();
  }

  /** 按钮里的股数文案：上万改成「万」，否则「平多 19800 股」会被按钮挤断 */
  qtyLabel(n: number): string {
    if (n >= 10000) {
      let w: string = (n / 10000).toFixed(2);
      while (w.endsWith('0')) {
        w = w.substring(0, w.length - 1);
      }
      if (w.endsWith('.')) {
        w = w.substring(0, w.length - 1);
      }
      return `${w}万股`;
    }
    return `${n} 股`;
  }

  /**
   * 当前参数下不了单的具体原因（空串 = 可以下单）。
   * 以前所有拦单都显示同一句「请填写保证金，并确认行情已就绪」，
   * 玩家拿 1000 元想加一手近 3000 元的票，根本看不出问题出在哪。
   */
  orderBlockReason(): string {
    if (this.currentPrice <= 0) {
      return '行情还没就绪，稍等一下再下单';
    }
    const margin: number = this.parseMargin();
    if (margin <= 0) {
      return '请先填写投入保证金';
    }
    if (this.previewQty() <= 0) {
      const need: number = this.minMarginOneLot();
      const head: string = `开仓 1 手 = 100 股，至少需要 ¥${this.formatMoney(need)}`;
      const cash: number = AppContext.getTrading().cash;
      if (cash < need) {
        return `${head}，可用现金只有 ¥${this.formatMoney(cash)}`;
      }
      return `${head}，当前填了 ¥${this.formatMoney(margin)}`;
    }
    return '';
  }

  /** 平仓/买回可用的最大股数：多头看 T+1 之后的可卖，空头看空头股数 */
  maxCloseQty(): number {
    const t = AppContext.getTrading();
    const sid: string | null = this.stockId();
    const shares: number = t.shares(sid);
    if (shares > 0) {
      return t.sellableShares(sid);
    }
    return shares < 0 ? -shares : 0;
  }

  /**
   * 平仓股数。输入框留空 = 全部可平（默认行为不变）；
   * 手输按整手向下取整，超过可平数量则截到上限。
   */
  planCloseQty(): number {
    const max: number = this.maxCloseQty();
    if (max <= 0) {
      return 0;
    }
    const txt: string = this.closeQtyText.trim();
    if (txt === '') {
      return max;
    }
    const raw: number = parseInt(txt, 10);
    if (isNaN(raw) || raw <= 0) {
      return 0;
    }
    const lots: number = Math.floor(raw / 100) * 100;
    return lots > max ? max : lots;
  }

  setCloseQty(v: string): void {
    this.closeQtyText = v;
    this.tradeTip = '';
    this.updatePreview();
  }

  /** 按比例填平仓股数（f=1 即全部），不足一手时补到 1 手 */
  setCloseRatio(f: number): void {
    const max: number = this.maxCloseQty();
    let lots: number = Math.floor(max * f / 100) * 100;
    if (lots < 100) {
      lots = max >= 100 ? 100 : max;
    }
    if (lots > max) {
      lots = max;
    }
    this.closeQtyText = `${lots}`;
    this.tradeTip = '';
    this.updatePreview();
  }

  /** 买入方向的数量：空头时只平空，不反手 */
  previewBuyQty(): number {
    const t = AppContext.getTrading();
    const sid: string | null = this.stockId();
    const shares: number = t.shares(sid);
    if (shares < 0) {
      // 平空数量由玩家在「买回股数」里定，planCloseQty 已按空头股数封顶
      return this.planCloseQty();
    }
    return this.previewQty();
  }

  /** 平空只花现金、不借新钱；加多/开多才用滑块上的杠杆 */
  effectiveBuyLeverage(): number {
    return AppContext.getTrading().shares(this.stockId()) < 0 ? 1 : this.leverage;
  }

  /** 本次买入的融资额（与 TradingService.buy 共用同一公式，保证弹窗数 = 实借数） */
  previewBorrow(): number {
    return AppContext.getTrading().plannedBorrow(this.currentPrice, this.previewBuyQty(), this.effectiveBuyLeverage());
  }

  /**
   * 融资买入前的确认：把「借多少、每天利息多少、借完总负债多少」摆到台面上。
   * 玩家确认后才会真正调用 buy —— 未确认的融资不会发生。
   */
  openBorrowConfirm(qty: number, borrow: number): void {
    const t = AppContext.getTrading();
    const net: number = t.netAsset(this.currentPrice, this.stockId());
    const debtAfter: number = t.debt + borrow;
    this.pendingBuyQty = qty;
    this.borrowConfirmAmount = borrow;
    this.borrowConfirmDaily = t.plannedDailyInterest(borrow);
    this.borrowConfirmRate = t.dailyRate * 250;
    this.borrowConfirmTotalDebt = debtAfter;
    // 融资买入不改变净资产（现金换成了持仓，同时多了一笔等额负债），
    // 所以成交后的担保比例可以按「净资产 + 新负债」直接推出
    this.borrowConfirmRatio = debtAfter > 0 ? (net + debtAfter) / debtAfter : 0;
    this.showBorrowConfirm = true;
  }

  cancelBorrowConfirm(): void {
    this.showBorrowConfirm = false;
    this.pendingBuyQty = 0;
    this.tradeTip = '已取消融资买入';
  }

  confirmBorrowAndBuy(): void {
    const qty: number = this.pendingBuyQty;
    this.showBorrowConfirm = false;
    this.pendingBuyQty = 0;
    if (qty > 0) {
      this.executeBuy(qty);
    }
  }

  /** 真正下单（融资单要先过确认弹窗） */
  private executeBuy(qty: number): void {
    const t = AppContext.getTrading();
    const before: number = t.shares(this.stockId());
    const r: Result<Account> = t.buy(this.currentPrice, qty, this.lastRatio, this.effectiveBuyLeverage(), this.stockId());
    if (r.ok) {
      this.tradeTip = '';
      this.showTip(before < 0 ? `平空 ${qty} 股成交` : `买入 ${qty} 股成交`);
      if (before < 0) {
        // 平空后股数归位，下次默认全平
        this.closeQtyText = '';
      }
      this.syncAccount();
      this.saveSnapshot();
      this.checkAchievements();
    } else {
      this.tradeTip = r.message;
    }
  }


  /** 卖出方向的数量：多头时按「平仓股数」卖出，空头时加空，无持仓时开空 */
  previewSellQty(): number {
    const t = AppContext.getTrading();
    const sid: string | null = this.stockId();
    const shares: number = t.shares(sid);
    if (shares > 0) {
      // 平多不花保证金：数量只由玩家在「平仓股数」里定（留空即全部可卖），
      // 与买入共用同一块面板，但绝不拿保证金去折算卖出股数。
      return this.planCloseQty();
    }
    const rules = AppContext.getMarket().rules;
    if (shares === 0 && rules !== null && !rules.shortSell) {
      return 0;
    }
    return this.previewQty();
  }

  /** 当前市场是否允许做空 */
  canShort(): boolean {
    const rules = AppContext.getMarket().rules;
    return rules !== null && rules.shortSell;
  }

  /** 刷新参数反馈（名义仓位 / 手续费 / 可承受反向波动）与按钮文案 */
  updatePreview(): void {
    const t = AppContext.getTrading();
    const margin: number = this.parseMargin();
    const qty: number = this.previewQty();
    const notional: number = qty * this.currentPrice;
    const fee: number = notional * this.currentFeeRate();
    this.notionalText = this.formatMoney(notional);
    this.feePreviewText = this.formatMoney(fee);
    // 平仓输入区的显隐与措辞由它决定（0 = 没持仓）
    this.closeMaxQty = this.maxCloseQty();
    const posShares: number = t.shares(this.stockId());
    this.positionDir = posShares > 0 ? 1 : (posShares < 0 ? -1 : 0);

    // 融资不是免费额度，先把「借多少、每天多少利息」写在按钮上方
    const borrow: number = this.previewBorrow();
    if (borrow > 0.5) {
      this.borrowPreviewText = `本次融资 ¥${this.formatMoney(borrow)} · 日息 ¥${this.formatMoney(t.plannedDailyInterest(borrow))}`;
    } else {
      this.borrowPreviewText = '';
    }

    const buyQty: number = this.previewBuyQty();
    const sellQty: number = this.previewSellQty();
    const shares: number = t.shares(this.stockId());
    // 参数不成立时按钮直接说出原因，别等玩家点了才弹一句看不懂的话
    const block: string = this.orderBlockReason();
    this.lotHint = block;
    const priceReady: boolean = this.currentPrice > 0;
    const lotBlocked: boolean = priceReady && margin > 0 && qty <= 0;
    if (shares > 0) {
      this.buyBtnText = buyQty > 0 ? `加多 ${this.qtyLabel(buyQty)}` : (lotBlocked ? '不足1手' : '加多');
      this.sellBtnText = sellQty > 0 ? `平多 ${this.qtyLabel(sellQty)}` : '平多';
    } else if (shares < 0) {
      this.buyBtnText = buyQty > 0 ? `平空 ${this.qtyLabel(buyQty)}` : '平空';
      if (!this.canShort()) {
        this.sellBtnText = '做空不可用';
      } else {
        this.sellBtnText = sellQty > 0 ? `加空 ${this.qtyLabel(sellQty)}` : (lotBlocked ? '不足1手' : '加空');
      }
    } else {
      this.buyBtnText = buyQty > 0 ? `做多 ${this.qtyLabel(buyQty)}` : (lotBlocked ? '不足1手' : '做多');
      if (!this.canShort()) {
        this.sellBtnText = '做空不可用';
      } else {
        this.sellBtnText = sellQty > 0 ? `做空 ${this.qtyLabel(sellQty)}` : (lotBlocked ? '不足1手' : '做空');
      }
    }

    if (margin > 0 && this.leverage > 1) {
      // 自有资金能承受的反向波动：保证金 / 名义仓位（再扣掉手续费）
      const risk: number = Math.max(0, (margin - fee) / (margin * this.leverage));
      this.riskText = `${(risk * 100).toFixed(2)}%`;
    } else if (margin > 0) {
      this.riskText = '无杠杆';
    } else {
      this.riskText = '--';
    }
  }

  /** 本局不能再交易时的界面收尾：收起下单面板、清掉旧提示 */
  closeOrderPanel(): void {
    this.orderExpanded = false;
    this.tradeTip = '';
  }

  /**
   * 本局是否已经不能下单。
   * 结束（手动 / 剧本播完）与爆仓都要锁死开仓入口：
   * 否则行情停了、净资产已经定格，还能继续买卖就是纯送钱给玩家。
   */
  isTradingClosed(): boolean {
    return this.finished || this.bankrupt;
  }

  /** 下单被拦时的统一提示（顺带把焦点指向复盘入口） */
  warnClosed(): void {
    this.tradeTip = this.bankrupt ? '本局已爆仓，不能继续交易' : '本局已结束，点「查看结算复盘」查看战绩';
  }

  /** 买入：空头时先平空，多头时加仓 */
  confirmBuy(): void {
    if (this.isTradingClosed()) {
      this.warnClosed();
      return;
    }
    const qty: number = this.previewBuyQty();
    if (qty <= 0) {
      const shares: number = AppContext.getTrading().shares(this.stockId());
      const why: string = this.orderBlockReason();
      if (shares < 0) {
        this.tradeTip = '买回股数至少 1 手（100 股），留空则默认全部';
      } else if (why !== '') {
        this.tradeTip = why;
      } else {
        this.tradeTip = '可买数量为 0，请调整保证金或杠杆';
      }
      return;
    }
    // 需要融资就先问一遍：这次要借多少、利息多少，玩家点头才算借
    const borrow: number = AppContext.getTrading().plannedBorrow(this.currentPrice, qty, this.effectiveBuyLeverage());
    if (borrow > 0.5) {
      this.openBorrowConfirm(qty, borrow);
      return;
    }
    this.executeBuy(qty);
  }

  /** 卖出：多头时平多（受 T+1），空头时加空，无持仓时开空 */
  confirmSell(): void {
    if (this.isTradingClosed()) {
      this.warnClosed();
      return;
    }
    const t = AppContext.getTrading();
    const qty: number = this.previewSellQty();
    if (qty <= 0) {
      if (t.shares(this.stockId()) > 0) {
        // 持仓还在却算出 0 股：要么 T+1 全冻结，要么填的股数不足一手
        if (this.maxCloseQty() <= 0) {
          this.tradeTip = '可卖持仓为 0（T+1 今日买入，明天才能卖）';
        } else {
          this.tradeTip = '平仓股数至少 1 手（100 股），留空则默认全部';
        }
      } else if (!this.canShort()) {
        this.tradeTip = '本市场不支持做空';
      } else {
        const why: string = this.orderBlockReason();
        this.tradeTip = why !== '' ? why : '可卖数量为 0，请调整保证金或杠杆';
      }
      return;
    }
    if (t.shares(this.stockId()) <= 0 && !this.canShort()) {
      this.tradeTip = '本市场不支持做空';
      return;
    }
    const before: number = t.shares(this.stockId());
    const r: Result<Account> = t.sell(this.currentPrice, qty, this.lastRatio, this.stockId());
    if (r.ok) {
      this.tradeTip = '';
      this.showTip(before <= 0 ? `做空 ${qty} 股成交` : `卖出 ${qty} 股成交`);
      // 手数重新归位：下次点「平多」还是默认全平，不会残留上次的股数
      this.closeQtyText = '';
      this.syncAccount();
      this.saveSnapshot();
      this.checkAchievements();
    } else {
      this.tradeTip = r.message;
    }
  }

  /** 一键平仓：多头全卖，空头全买回 */
  closeAll(): void {
    if (this.isTradingClosed()) {
      this.warnClosed();
      return;
    }
    const t = AppContext.getTrading();
    const sid: string | null = this.stockId();
    const shares: number = t.shares(sid);
    if (shares === 0) {
      this.tradeTip = this.stockTabs.length > 0 ? '当前股票没有持仓' : '当前没有持仓';
      return;
    }
    // 平仓前先记下成交笔数：成交后只取新增那条的 realized，
    // 不能直接拿「最后一条」—— 万一平仓被拒，最后一条还是上一笔的历史记录
    const txBefore: number = t.tradeRecords.length;
    const isLong: boolean = shares > 0;
    const qty: number = isLong ? t.sellableShares(sid) : -shares;
    const r: Result<Account> = isLong
      ? t.sell(this.currentPrice, qty, this.lastRatio, sid)
      : t.buy(this.currentPrice, qty, this.lastRatio, 1, sid);
    if (r.ok) {
      this.tradeTip = '';
      const pnl: number = this.realizedOfNewTx(txBefore);
      this.syncAccount();
      this.saveSnapshot();
      this.checkAchievements();
      // 用结果弹窗替代 toast：平仓是这一局里信息量最大的一步，
      // 玩家最想知道的不是「成功了」，而是「这单赚了还是亏了、赚了多少」
      this.closePnl = pnl;
      this.closeQty = Math.abs(qty);
      this.closeDesc = isLong
        ? `${this.scenarioName} 多头仓位已结清`
        : `${this.scenarioName} 空头仓位已回补`;
      this.showCloseResult = true;
      // 弹窗期间停住行情，否则结果还没看清价格又跑了
      if (!this.paused && !this.finished) {
        this.stopPlay();
        this.paused = true;
        this.pausedByResult = true;
      }
    } else {
      this.tradeTip = r.message;
    }
  }

  /** 取平仓新增的那条成交记录的已实现盈亏；取不到返回 0 */
  private realizedOfNewTx(txBefore: number): number {
    const recs = AppContext.getTrading().tradeRecords;
    if (recs.length <= txBefore) {
      return 0;
    }
    return recs[recs.length - 1].realized;
  }

  /** 关闭平仓结果弹窗：如果是弹窗引起的暂停，点完继续跑行情 */
  dismissCloseResult(): void {
    this.showCloseResult = false;
    if (this.pausedByResult) {
      this.pausedByResult = false;
      if (!this.finished && !this.bankrupt) {
        this.startPlay();
      }
    }
  }

  /** 维护保证金强平：无视 T+1 平掉所有股票持仓 */
  liquidateAll(price: number): void {
    const t = AppContext.getTrading();
    const market = AppContext.getMarket();
    if (this.stockTabs.length === 0) {
      t.forceClose(price, null);
      return;
    }
    for (const st of this.stockTabs) {
      const bar: KLine | null = market.barAt(st.id, market.dayIndex);
      const px: number = bar === null ? price : bar.price;
      t.forceClose(px, st.id);
    }
  }

  // ===== 贷款面板 =====

  openLoan(): void {
    // 困难档仍然放他进面板：只能看到「不可用」提示和还款入口。
    // 直接把卡片藏起来会让人以为界面出 bug 了。
    if (!this.diff.loanAllowed) {
      this.loanTip = `${this.diff.name}难度不开放借款`;
    } else {
      this.loanTip = '';
      this.loanAmountText = '100000';
    }
    this.updateLoanPreview();
    this.showLoan = true;
  }

  /** 按当前输入预估利息成本 */
  updateLoanPreview(): void {
    if (!this.diff.loanAllowed) {
      this.loanPreviewText = '';
      return;
    }
    const amt: number = this.parseLoanAmount();
    if (amt <= 0) {
      this.loanPreviewText = '';
      return;
    }
    const r: number = AppContext.getTrading().dailyRate;
    const m30: number = amt * (Math.pow(1 + r, 30) - 1);
    const m250: number = amt * (Math.pow(1 + r, 250) - 1);
    this.loanPreviewText = `借 ${this.formatMoney(amt)}：30 个交易日利息约 ${this.formatMoney(m30)}，持满 250 个交易日约 ${this.formatMoney(m250)}`;
  }

  fillLoan(v: number): void {
    this.loanAmountText = `${v}`;
    this.updateLoanPreview();
  }

  /** 快捷借款金额：本金 × 比例，向下取整到 1 万 */
  quickLoanValue(ratio: number): number {
    const raw: number = AppContext.getTrading().initCash * ratio;
    return Math.max(10000, Math.floor(raw / 10000) * 10000);
  }

  /** 快捷借款按钮文案：50万 / 10万 / 5万 / 2万 */
  quickLoanText(ratio: number): string {
    const v: number = this.quickLoanValue(ratio);
    if (v >= 10000) {
      return `${Math.round(v / 10000)}万`;
    }
    return `${Math.round(v / 1000)}千`;
  }

  /** 难度标签配色：休闲绿 / 标准金 / 硬核红（都用现有 token，不新造色值） */
  diffColor(): string {
    if (this.difficulty === 0) {
      return AppConfig.DOWN_TEXT;
    }
    if (this.difficulty === 2) {
      return AppConfig.UP_TEXT;
    }
    return AppConfig.LIGHT_ACCENT;
  }

  diffBg(): string {
    if (this.difficulty === 0) {
      return AppConfig.DOWN_BG;
    }
    if (this.difficulty === 2) {
      return AppConfig.UP_BG;
    }
    return AppConfig.LIGHT_GOLD_BG;
  }

  fillLoanMax(): void {
    this.loanAmountText = `${Math.round(AppContext.getTrading().loanAvailable)}`;
    this.updateLoanPreview();
  }

  parseLoanAmount(): number {
    const n: number = parseInt(this.loanAmountText, 10);
    if (isNaN(n) || n <= 0) {
      return 0;
    }
    return n;
  }

  confirmBorrow(): void {
    if (!this.diff.loanAllowed) {
      this.loanTip = `${this.diff.name}难度不开放借款`;
      return;
    }
    const amount: number = this.parseLoanAmount();
    if (amount <= 0) {
      this.loanTip = '请输入有效金额';
      return;
    }
    const r = AppContext.getTrading().borrow(amount);
    if (r.ok) {
      this.showLoan = false;
      this.showTip(`已借入 ${this.formatMoney(amount)} 元`);
      this.syncAccount();
      this.saveSnapshot();
      this.checkAchievements();
    } else {
      this.loanTip = r.message;
    }
  }

  confirmRepay(): void {
    const amount: number = this.parseLoanAmount();
    if (amount <= 0) {
      this.loanTip = '请输入有效金额';
      return;
    }
    const t = AppContext.getTrading();
    const r = t.repay(amount);
    if (r.ok) {
      this.showLoan = false;
      // 用实际扣款额提示，避免输入超额时提示与扣款不一致
      this.showTip(`已还款 ${this.formatMoney(t.lastRepayAmount)} 元`);
      this.syncAccount();
      this.saveSnapshot();
    } else {
      this.loanTip = r.message;
    }
  }

  /** 切换图表形态 */
  setMode(m: number): void {
    if (this.chartMode === m) {
      return;
    }
    this.chartMode = m;
    this.chart?.redraw();
  }

  build() {
    Stack() {
      Column() {
        // 顶栏：固定在顶部，不随内容滚动（返回 / 暂停 / 结束随时可及）
        Row() {
          Text('‹')
            .fontSize(AppConfig.FS_DISPLAY)
            .fontColor(AppConfig.GRAY_SECONDARY)
            .width(26)
            .height(AppConfig.FS_DISPLAY)
            .textAlign(TextAlign.Center)
            .stateStyles({
              pressed: {
                .backgroundColor(AppConfig.PRESS_FILL_FLAT)
                .borderRadius(AppConfig.RADIUS_SM)
              }
            })
            .onClick(() => {
              this.stopPlay();
              this.onBack();
            })
          Text(AppConfig.APP_NAME)
            .fontSize(AppConfig.FS_TITLE)
            .fontWeight(FontWeight.Medium)
            .fontColor(AppConfig.COLOR_TEXT)
            .margin({ left: 4 })
          Blank()
          // 难度标签：让玩家随时知道自己在哪一档（三档配色区分，不抢主数值的视线）
          Text(this.diff.name)
            .fontSize(AppConfig.FS_CAPTION)
            .fontColor(this.diffColor())
            .backgroundColor(this.diffBg())
            .borderRadius(AppConfig.RADIUS_SM)
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            .margin({ right: 6 })
          Text(this.scenarioName)
            .fontSize(AppConfig.FS_BODY)
            .fontColor(AppConfig.LIGHT_ACCENT)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .margin({ right: 4 })
          Text(this.finished ? '↻' : (this.paused ? '▶' : '⏸'))
            .fontSize(AppConfig.FS_TITLE)
            .fontColor(AppConfig.GRAY_SECONDARY)
            .padding({ left: 8, right: 6, top: 4, bottom: 4 })
            .stateStyles({
              pressed: {
                .backgroundColor(AppConfig.PRESS_FILL_FLAT)
                .borderRadius(AppConfig.RADIUS_SM)
              }
            })
            .onClick(() => {
              this.togglePause();
            })
          if (this.mode === 'random' && !this.finished && !this.bankrupt) {
            Text('⏹')
              .fontSize(AppConfig.FS_BODY)
              .fontColor(AppConfig.COLOR_UP)
              .padding({ left: 6, right: 2, top: 4, bottom: 4 })
              .stateStyles({
                pressed: {
                  .backgroundColor(AppConfig.PRESS_FILL_FLAT)
                  .borderRadius(AppConfig.RADIUS_SM)
                }
              })
              .onClick(() => {
                this.endRound();
              })
          }
        }
        .width('100%')
        .padding({ left: AppConfig.SPACE_MD, right: AppConfig.SPACE_MD, top: 14, bottom: AppConfig.SPACE_XS })
        .backgroundColor(AppConfig.LIGHT_BG)

        Scroll() {
          Column() {

        // 账户概览（随机盘）
        if (this.mode === 'random') {
          Column() {
            Row() {
              Text('账户总权益')
                .fontSize(AppConfig.FS_CAPTION)
                .fontColor(AppConfig.GRAY_SECONDARY)
              Blank()
              Text('模拟账户')
                .fontSize(AppConfig.FS_CAPTION)
                .fontColor(AppConfig.COLOR_DOWN)
                .backgroundColor(AppConfig.DOWN_BG)
                .borderRadius(AppConfig.RADIUS_SM)
                .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            }
            .width('100%')
            Text(this.netText)
              .fontSize(AppConfig.FS_DISPLAY)
              .fontWeight(FontWeight.Bold)
              .fontColor((this.liquidated || this.nearCall) ? AppConfig.WARN : AppConfig.COLOR_TEXT)
              .margin({ top: 4 })
            if (!this.bankrupt && (this.liquidated || this.nearCall)) {
              Row() {
                Text(this.liquidated
                  ? '⚠ 已触及维护保证金线，仓位被强制平仓'
                  // nearCall 是每次 syncAccount 重算的实时状态：
                  // 只有它能在「还没被强平」时把这行显示出来。
                  // 判定线必须引用真正的公式（强平线 × 追缴倍数），
                  // warnRatio 是早期方案的遗留字段，不参与任何判定。
                  : `⚠ 净资产已低于追缴线 ¥${this.formatMoney(AppContext.getTrading().liquidateLine * MARGIN_CALL_RATIO)}`)
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(AppConfig.WARN)
                  .layoutWeight(1)
                if (this.nearCall && !this.liquidated) {
                  // 「放弃」之后不会再自动弹窗（否则就是每 tick 一次），
                  // 这里留一个手动入口，想补的时候随时能补
                  Button('追加 ›')
                    .height(22)
                    .fontSize(AppConfig.FS_CAPTION)
                    .fontColor(AppConfig.WARN)
                    .backgroundColor(Color.Transparent)
                    .padding({ left: 6, right: 0 })
                    .onClick(() => {
                      const t = AppContext.getTrading();
                      this.openMarginCall(t.netAsset(this.currentPrice), t.liquidateLine);
                    })
                }
              }
              .width('100%')
              .margin({ top: 2 })
              .alignItems(VerticalAlign.Center)
            }

            Row() {
              Column() {
                Text('可用余额')
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(AppConfig.GRAY_TERTIARY)
                Text(this.cashText)
                  .fontSize(AppConfig.FS_BODY)
                  .fontColor(AppConfig.COLOR_TEXT)
                  .margin({ top: 2 })
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)

              Column() {
                Text('浮动盈亏')
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(AppConfig.GRAY_TERTIARY)
                Text(this.pnlText)
                  .fontSize(AppConfig.FS_BODY)
                  .fontColor(this.pnlUp ? AppConfig.COLOR_UP : AppConfig.COLOR_DOWN)
                  .margin({ top: 2 })
              }
              .alignItems(HorizontalAlign.Center)
              .layoutWeight(1)

              Column() {
                Text('待还贷款')
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(AppConfig.GRAY_TERTIARY)
                Text(this.debtText)
                  .fontSize(AppConfig.FS_BODY)
                  .fontColor(AppConfig.DEBT)
                  .margin({ top: 2 })
              }
              .alignItems(HorizontalAlign.End)
              .layoutWeight(1)
            }
            .width('100%')
            .margin({ top: 10 })
          }
          .width('100%')
          .padding(14)
          .margin({ top: 10 })
          .backgroundColor(AppConfig.LIGHT_CARD)
          .borderRadius(AppConfig.RADIUS_LG)
          .border({ width: 1, color: AppConfig.LINE })
          .alignItems(HorizontalAlign.Start)
        }

        // 标的切换（随机盘）：下拉选择，选项显示持仓数量
        if (this.mode === 'random') {
          Row() {
            Text('标的')
              .fontSize(AppConfig.FS_CAPTION)
              .fontColor(AppConfig.GRAY_TERTIARY)
            Blank()
            Row({ space: 5 }) {
              Text(this.activeStockName())
                .fontSize(AppConfig.FS_BODY)
                .fontColor(AppConfig.COLOR_TEXT)
              Text(this.activeStockCode())
                .fontSize(AppConfig.FS_CAPTION)
                .fontColor(AppConfig.GRAY_TERTIARY)
              Text(this.showStockPicker ? '⌃' : '⌄')
                .fontSize(AppConfig.FS_CAPTION)
                .fontColor(AppConfig.GRAY_SECONDARY)
            }
            .padding({ left: 10, right: 10, top: 6, bottom: 6 })
            .backgroundColor(AppConfig.LIGHT_CARD)
            .borderRadius(AppConfig.RADIUS_MD)
            .border({ width: 1, color: AppConfig.LINE })
            .stateStyles({
              pressed: {
                .backgroundColor(AppConfig.PRESS_FILL_FLAT)
                .borderRadius(AppConfig.RADIUS_SM)
              }
            })
            .onClick(() => {
              this.showStockPicker = !this.showStockPicker;
            })
          }
          .width('100%')
          .padding({ left: AppConfig.SPACE_MD, right: AppConfig.SPACE_MD })
          .margin({ top: 10 })

          if (this.showStockPicker) {
            Column() {
              ForEach(this.holdingRows, (row: HoldingRow) => {
                Row() {
                  Row({ space: 6 }) {
                    Column()
                      .width(3)
                      .height(13)
                      .borderRadius(AppConfig.RADIUS_SM)
                      .backgroundColor(this.activeStockId === row.id ? AppConfig.COLOR_ACCENT : Color.Transparent)
                    Text(row.name)
                      .fontSize(AppConfig.FS_BODY)
                      .fontWeight(this.activeStockId === row.id ? FontWeight.Bold : FontWeight.Normal)
                      .fontColor(AppConfig.COLOR_TEXT)
                  }
                  .layoutWeight(1)
                  Text(row.sharesText)
                    .fontSize(AppConfig.FS_CAPTION)
                    .fontColor(row.direction === 1 ? AppConfig.COLOR_UP
                      : (row.direction === -1 ? AppConfig.COLOR_DOWN : AppConfig.GRAY_TERTIARY))
                }
                .width('100%')
                .padding({ left: 10, right: 10, top: 9, bottom: 9 })
                .borderRadius(AppConfig.RADIUS_SM)
                .backgroundColor(this.activeStockId === row.id ? AppConfig.FILL_SELECTED : Color.Transparent)
                .stateStyles({
                  pressed: {
                    .backgroundColor(AppConfig.PRESS_FILL_FLAT)
                    .borderRadius(AppConfig.RADIUS_SM)
                  }
                })
                .onClick(() => {
                  this.showStockPicker = false;
                  this.pickStock(row.id);
                })
              }, (row: HoldingRow) => `${row.id}|${row.sharesText}|${row.priceText}|${row.pnlText}|${row.up ? 1 : 0}|${this.activeStockId === row.id ? 1 : 0}`)
            }
            .width('100%')
            .padding(6)
            .margin({ top: 6 })
            .backgroundColor(AppConfig.LIGHT_CARD)
            .borderRadius(AppConfig.RADIUS_MD)
            .border({ width: 1, color: AppConfig.LINE })
            .shadow({ radius: 16, color: 'rgba(31,35,41,0.10)', offsetY: 6 })
          }
        }

        // 行情图表卡
        Column() {
          Row() {
            Column() {
              Text(this.mode === 'random' ? `${this.activeStockName()} ${this.activeStockCode()}` : this.scenarioName)
                .fontSize(AppConfig.FS_BODY)
                .fontColor(AppConfig.GRAY_SECONDARY)
              Text(this.priceText)
                .fontSize(AppConfig.FS_DISPLAY)
                .fontWeight(FontWeight.Bold)
                .fontColor(this.changeUp ? AppConfig.COLOR_UP : AppConfig.COLOR_DOWN)
                .margin({ top: 2 })
            }
            .alignItems(HorizontalAlign.Start)

            Blank()

            Row() {
              // 切换器搬到价格行右侧：图表里不再放浮层，右上角那个价格刻度
              // 也就不会被胶囊挡住（之前 112.52 这类最高价刻度正好被压住）
              Text('分时')
                .fontSize(AppConfig.FS_CAPTION)
                .fontColor(this.chartMode === 0 ? '#12141A' : AppConfig.GRAY_TERTIARY)
                .backgroundColor(this.chartMode === 0 ? AppConfig.COLOR_ACCENT : Color.Transparent)
                .borderRadius(6)
                .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                .onClick(() => {
                  this.setMode(0);
                })
              Text('K线')
                .fontSize(AppConfig.FS_CAPTION)
                .fontColor(this.chartMode === 1 ? '#12141A' : AppConfig.GRAY_TERTIARY)
                .backgroundColor(this.chartMode === 1 ? AppConfig.COLOR_ACCENT : Color.Transparent)
                .borderRadius(6)
                .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                .margin({ left: 2 })
                .onClick(() => {
                  this.setMode(1);
                })
            }
            .padding(3)
            .margin({ left: 10 })
            .backgroundColor(AppConfig.FILL)
            .border({ width: 1, color: AppConfig.LIGHT_LINE })
            .borderRadius(9)

            Text(this.changeText)
              .fontSize(AppConfig.FS_BODY)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.changeUp ? AppConfig.COLOR_UP : AppConfig.COLOR_DOWN)
              .backgroundColor(this.changeUp ? AppConfig.UP_BG : AppConfig.DOWN_BG)
              .borderRadius(AppConfig.RADIUS_SM)
              .padding({ left: 8, right: 8, top: 4, bottom: 4 })
              .margin({ left: 8 })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          // 走势图内容层：图表 + 快讯条统一包在独立 Column 里，
          // 作为卡片 Column 的唯一子节点；否则它们会被提升为卡片的直接子节点。
          Column() {
            // 实时走势图：预览器不支持「自定义组件内嵌 Canvas」，预览时换成纯布局简易图
            if (AppConfig.PREVIEW_MODE) {
              SimpleChart({
                prices: this.prices,
                up: this.lastRatio >= 0,
                chartMode: this.chartMode,
                progressText: this.progressText,
                eraText: this.eraText,
                onModeChange: (m: number) => {
                  this.setMode(m);
                }
              })
                .margin({ top: AppConfig.SPACE_SM })
            } else {
              PriceChart({
                prices: this.prices,
                up: this.lastRatio >= 0,
                chartMode: this.chartMode,
                progressText: this.progressText,
                eraText: this.eraText,
                onModeChange: (m: number) => {
                  this.setMode(m);
                },
                onReady: (ref: PriceChart) => {
                  this.chart = ref;
                }
              })
                .margin({ top: AppConfig.SPACE_SM })
            }

            // 快讯条（随机盘）：显示最新一条消息，5 秒后回到等待态
            if (this.mode === 'random') {
              Row({ space: 8 }) {
                Text('快讯')
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(AppConfig.COLOR_DOWN)
                  .backgroundColor(AppConfig.DOWN_BG)
                  .borderRadius(AppConfig.RADIUS_SM)
                  .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                Text(this.newsText)
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(AppConfig.GRAY_SECONDARY)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .layoutWeight(1)
                if (this.eventList.length > 0) {
                  // 快讯只露最新一条，这里给出累计条数，
                  // 让玩家知道之前的消息确实存着（复盘列表里能回看）
                  Text(`${this.eventList.length} 条`)
                    .fontSize(AppConfig.FS_CAPTION)
                    .fontColor(AppConfig.GRAY_TERTIARY)
                }
              }
              .width('100%')
              .padding({ left: 10, right: 10, top: 8, bottom: 8 })
              .margin({ top: 10 })
              .backgroundColor(AppConfig.FILL_SOFT)
              .borderRadius(AppConfig.RADIUS_MD)
            }
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
        }
        .width('100%')
        .padding(12)
        .margin({ top: 10 })
        .backgroundColor(AppConfig.LIGHT_CARD)
        .borderRadius(AppConfig.RADIUS_LG)
        .border({ width: 1, color: AppConfig.LINE })
        .alignItems(HorizontalAlign.Start)

        // ===== 下单面板（可收起：默认只显示摘要行）=====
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
                .onClick(() => {
                  this.orderExpanded = false;
                })
            }
            .width('100%')

            Row() {
              Text('交易股票')
                .fontSize(AppConfig.FS_CAPTION)
                .fontColor(AppConfig.COLOR_SUB)
              Blank()
              Text(this.mode === 'random' ? `${this.activeStockName()} ${this.activeStockCode()}` : this.scenarioName)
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
                      this.setMargin(v);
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

                // 刻度按真实比例摆放（1× 在左端、上限在右端）。
                // 用 margin 百分比直接定位，不用 Blank 拼间距 —— Blank 不能出现在
                // Stack / ForEach 下，编译器会报「Blank 不能嵌套在父组件中」。
                // 刻度只画到本档上限，休闲档（10×）就不会出现空跑的 20×/50× 标签。
                Stack({ alignContent: Alignment.Start }) {
                  ForEach(LEVERAGE_TICKS, (v: number, idx: number) => {
                    // 只画到本档上限：休闲档（10×）不该出现空跑的 20×/50× 标签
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

            // 有持仓才出现：平多按「股数」卖，平空按「股数」买回。
            // 和买入共用同一块面板，但量纲不同 —— 这里填的是股数，不是保证金。
            if (this.closeMaxQty > 0) {
              Row() {
                Text(this.positionDir > 0 ? '平仓股数' : '买回股数')
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(AppConfig.COLOR_SUB)
                Blank()
                Text(`可平 ${this.qtyLabel(this.closeMaxQty)}`)
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(AppConfig.GRAY_TERTIARY)
              }
              .width('100%')
              .margin({ top: 12 })

              Row() {
                // 不放占位文案：输入框窄，长提示会被截成「留空 = 全部…」，
                // 默认口径已写在上一行「可平 N 股」，右侧还有「全部」快捷键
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
                Text('股')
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

            // 保证金不够一手时提前讲清楚：否则点「加多」只会被一句通用提示挡回来
            if (this.lotHint !== '') {
              Row() {
                Text(this.lotHint)
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(AppConfig.WARN)
                  .layoutWeight(1)
              }
              .width('100%')
              .margin({ top: 8 })
            }

            // 融资额与日息必须写在按钮前面：让玩家在点下去之前就知道自己在借钱
            if (this.borrowPreviewText !== '') {
              Row() {
                Text('融资')
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(AppConfig.WARN)
                  .fontWeight(FontWeight.Medium)
                Text(this.borrowPreviewText)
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
                .fontColor(this.isTradingClosed() ? AppConfig.GRAY_TERTIARY : AppConfig.LIGHT_ACCENT)
                .padding({ top: 6, bottom: 2, left: 8 })
                .stateStyles({
                  pressed: {
                    .backgroundColor(AppConfig.PRESS_FILL_FLAT)
                    .borderRadius(AppConfig.RADIUS_SM)
                  }
                })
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
                .enabled(!this.isTradingClosed())
                .opacity(this.isTradingClosed() ? 0.4 : 1)
                .onClick(() => {
                  this.confirmBuy();
                })
              Button(`▼ ${this.sellBtnText}`)
                .layoutWeight(1)
                .height(48)
                .fontSize(AppConfig.FS_TITLE)
                .backgroundColor(AppConfig.DOWN_SOFT)
                .fontColor(AppConfig.DOWN_TEXT)
                .borderRadius(AppConfig.RADIUS_MD)
                .enabled(!this.isTradingClosed())
                .opacity(this.isTradingClosed() ? 0.4 : 1)
                .onClick(() => {
                  this.confirmSell();
                })
            }
            .width('100%')
            .margin({ top: 10 })
          }
          .width('100%')
          .padding({ left: AppConfig.SPACE_MD, right: AppConfig.SPACE_MD, top: AppConfig.SPACE_SM, bottom: AppConfig.SPACE_MD })
          .margin({ top: 10 })
          .backgroundColor(AppConfig.LIGHT_CARD)
          .borderRadius(AppConfig.RADIUS_LG)
          .border({ width: 1, color: AppConfig.LIGHT_LINE })
          .alignItems(HorizontalAlign.Start)
        } else {
          // 收起态：保证金摘要 + 买卖按钮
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
              .enabled(!this.isTradingClosed())
              .opacity(this.isTradingClosed() ? 0.4 : 1)
              .onClick(() => {
                this.confirmBuy();
              })
            Button(this.sellBtnText)
              .height(36)
              .fontSize(AppConfig.FS_BODY)
              .padding({ left: 14, right: 14 })
              .backgroundColor(AppConfig.DOWN_SOFT)
              .fontColor(AppConfig.DOWN_TEXT)
              .borderRadius(AppConfig.RADIUS_MD)
              .margin({ left: 8 })
              .enabled(!this.isTradingClosed())
              .opacity(this.isTradingClosed() ? 0.4 : 1)
              .onClick(() => {
                this.confirmSell();
              })
          }
          .width('100%')
          .padding({ left: AppConfig.SPACE_MD, right: AppConfig.SPACE_MD, top: AppConfig.SPACE_XS, bottom: AppConfig.SPACE_SM })
          .margin({ top: 10 })
          .backgroundColor(AppConfig.LIGHT_CARD)
          .borderRadius(AppConfig.RADIUS_LG)
          .border({ width: 1, color: AppConfig.LIGHT_LINE })
        }

        // 随机盘：持仓卡（列表 + 账户摘要）
        if (this.mode === 'random') {
          Column() {
            Row() {
              Text('持仓')
                .fontSize(AppConfig.FS_BODY)
                .fontWeight(FontWeight.Medium)
                .fontColor(AppConfig.COLOR_TEXT)
              Text(`${this.positionCount()}`)
                .fontSize(AppConfig.FS_CAPTION)
                .fontColor(AppConfig.LIGHT_CARD)
                .backgroundColor(AppConfig.LIGHT_ACCENT)
                .width(16)
                .height(16)
                .borderRadius(AppConfig.RADIUS_SM)
                .textAlign(TextAlign.Center)
                .margin({ left: 6 })
              Blank()
              Text('点击行切换')
                .fontSize(AppConfig.FS_CAPTION)
                .fontColor(AppConfig.GRAY_TERTIARY)
            }
            .width('100%')

            if (this.positionRows.length === 0) {
              Text('暂无持仓，在上方标的里选一只股票开始建仓吧')
                .fontSize(AppConfig.FS_CAPTION)
                .fontColor(AppConfig.GRAY_TERTIARY)
                .width('100%')
                .margin({ top: 8, bottom: 2 })
            } else {
              List({ scroller: this.eventScroller }) {
                ForEach(this.positionRows, (row: HoldingRow) => {
                  ListItem() {
                    Row() {
                      Row({ space: 4 }) {
                        // 选中标识：行首金色色条（空仓/持仓行统一占位，保证对齐）
                        Column()
                          .width(3)
                          .height(13)
                          .borderRadius(AppConfig.RADIUS_SM)
                          .backgroundColor(this.activeStockId === row.id ? AppConfig.COLOR_ACCENT : Color.Transparent)
                        Text(row.name)
                          .fontSize(AppConfig.FS_BODY)
                          .fontWeight(this.activeStockId === row.id ? FontWeight.Bold : FontWeight.Normal)
                          .fontColor(AppConfig.COLOR_TEXT)
                          .maxLines(1)
                          .textOverflow({ overflow: TextOverflow.Ellipsis })
                          .layoutWeight(1)
                      }
                      .alignItems(VerticalAlign.Center)
                      .layoutWeight(2.3)

                      Text(row.sharesText)
                        .fontSize(AppConfig.FS_CAPTION)
                        .fontColor(row.direction === 1 ? AppConfig.COLOR_UP
                          : (row.direction === -1 ? AppConfig.COLOR_DOWN : AppConfig.GRAY_TERTIARY))
                        .layoutWeight(1.5)

                      Text(row.priceText)
                        .fontSize(AppConfig.FS_CAPTION)
                        .fontColor(AppConfig.COLOR_TEXT)
                        .textAlign(TextAlign.End)
                        .layoutWeight(1.1)

                      Text(row.pnlText)
                        .fontSize(AppConfig.FS_BODY)
                        .fontWeight(FontWeight.Medium)
                        .fontColor(row.up ? AppConfig.COLOR_UP : AppConfig.COLOR_DOWN)
                        .textAlign(TextAlign.End)
                        .layoutWeight(1.4)
                    }
                    .width('100%')
                    .padding({ left: 6, right: 6, top: 3, bottom: 3 })
                    .borderRadius(AppConfig.RADIUS_SM)
                    .backgroundColor(this.activeStockId === row.id ? AppConfig.FILL_SELECTED : Color.Transparent)
                    .stateStyles({
                      pressed: {
                        .backgroundColor(AppConfig.PRESS_FILL_FLAT)
                        .borderRadius(AppConfig.RADIUS_SM)
                      }
                    })
                    .onClick(() => {
                      this.pickStock(row.id);
                    })
                  }
                }, (row: HoldingRow) => `${row.id}|${row.sharesText}|${row.priceText}|${row.pnlText}|${row.up ? 1 : 0}|${this.activeStockId === row.id ? 1 : 0}`)
              }
              .width('100%')
              // 用 maxHeight 约束而不是写死高度：行高随系统字号放大时不会被裁切
              .constraintSize({ maxHeight: 4 * 44 })
              .margin({ top: 4 })
              .scrollBar(BarState.Auto)
            }

            Row() {
              Text(`现金 ${this.cashText}`)
                .fontSize(AppConfig.FS_CAPTION)
                .fontColor(AppConfig.GRAY_TERTIARY)
              Blank()
              Text(`可卖 ${this.sellableText}`)
                .fontSize(AppConfig.FS_CAPTION)
                .fontColor(AppConfig.GRAY_TERTIARY)
              Blank()
              Text(`本金 ${this.debtPrincipalText}`)
                .fontSize(AppConfig.FS_CAPTION)
                .fontColor(AppConfig.GRAY_TERTIARY)
            }
            .width('100%')
            .margin({ top: 8 })
          }
          .width('100%')
          .padding(12)
          .margin({ top: 10 })
          .backgroundColor(AppConfig.LIGHT_CARD)
          .borderRadius(AppConfig.RADIUS_LG)
          .border({ width: 1, color: AppConfig.LIGHT_LINE })
          .alignItems(HorizontalAlign.Start)
        } else {
          // 历史现场：事件累积保留，可滑动回看；无事件时显示剧本简介
          Column() {
            Row() {
              Text('历史现场')
                .fontSize(AppConfig.FS_CAPTION)
                .fontColor(AppConfig.LIGHT_ACCENT)
              Blank()
              Text(this.eventList.length > 0 ? `${this.eventList.length} 条 · 上下滑动回看` : '等待历史事件')
                .fontSize(AppConfig.FS_CAPTION)
                .fontColor(this.eventList.length > 0 ? AppConfig.GRAY_SECONDARY : AppConfig.GRAY_TERTIARY)
            }
            .width('100%')

            List({ scroller: this.eventScroller }) {
              if (this.eventList.length === 0) {
                ListItem() {
                  Text(this.introText)
                    .fontSize(AppConfig.FS_CAPTION)
                    .fontColor(AppConfig.GRAY_TERTIARY)
                    .lineHeight(17)
                    .width('100%')
                }
              } else {
                ForEach(this.eventList, (item: ScenarioEvent) => {
                  ListItem() {
                    Column() {
                      Row() {
                        Text(item.date)
                          .fontSize(AppConfig.FS_CAPTION)
                          .fontColor(AppConfig.GRAY_SECONDARY)
                        Blank()
                        Text(item.title)
                          .fontSize(AppConfig.FS_BODY)
                          .fontWeight(FontWeight.Medium)
                          .fontColor(AppConfig.LIGHT_ACCENT)
                      }
                      .width('100%')
                      Text(item.desc)
                        .fontSize(AppConfig.FS_CAPTION)
                        .fontColor(AppConfig.GRAY_SECONDARY)
                        .lineHeight(16)
                        .maxLines(4)
                        .margin({ top: 3 })
                        .width('100%')
                    }
                    .width('100%')
                    .padding({ top: 6, bottom: 6 })
                    .alignItems(HorizontalAlign.Start)
                  }
                }, (item: ScenarioEvent) => item.cardId)
              }
            }
            .width('100%')
            .layoutWeight(1)
            .margin({ top: 4 })
            .scrollBar(BarState.Auto)
          }
          .width('100%')
          .height(98)
          .padding({ left: 14, right: 14, top: 8, bottom: 4 })
          .margin({ top: 10 })
          .backgroundColor(AppConfig.LIGHT_CARD)
          .borderRadius(AppConfig.RADIUS_LG)
          .border({ width: 1, color: this.eventList.length > 0 ? AppConfig.LIGHT_GOLD_LINE : AppConfig.LINE })
          .alignItems(HorizontalAlign.Start)
        }

        if (this.mode !== 'random') {
          // 账户栏（历史剧本）：一行四列 + 资金入口
          Column() {
            Row() {
              Column() {
                Text('现金')
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(AppConfig.COLOR_SUB)
                Text(this.cashText)
                  .fontSize(AppConfig.FS_BODY)
                  .fontColor(AppConfig.COLOR_TEXT)
                  .margin({ top: 3 })
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)

              Column() {
                Text('持仓')
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(AppConfig.COLOR_SUB)
                Text(this.sharesText)
                  .fontSize(AppConfig.FS_BODY)
                  .fontColor(AppConfig.COLOR_TEXT)
                  .margin({ top: 3 })
              }
              .alignItems(HorizontalAlign.Center)
              .layoutWeight(1)

              Column() {
                Text('浮盈')
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(AppConfig.COLOR_SUB)
                Text(this.pnlText)
                  .fontSize(AppConfig.FS_BODY)
                  .fontColor(this.pnlUp ? AppConfig.COLOR_UP : AppConfig.COLOR_DOWN)
                  .margin({ top: 3 })
              }
              .alignItems(HorizontalAlign.Center)
              .layoutWeight(1)

              Column() {
                Text('净资产')
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(AppConfig.COLOR_SUB)
                Text(this.netText)
                  .fontSize(AppConfig.FS_BODY)
                  .fontColor((this.liquidated || this.nearCall) ? AppConfig.WARN : AppConfig.COLOR_TEXT)
                  .margin({ top: 3 })
              }
              .alignItems(HorizontalAlign.End)
              .layoutWeight(1)
            }
            .width('100%')

            Text(`负债 ${this.debtText}（息 ${this.debtInterestText}）· 手续费 ${this.feeText} · 可卖 ${this.sellableText}`)
              .fontSize(AppConfig.FS_CAPTION)
              .fontColor(AppConfig.GRAY_TERTIARY)
              .margin({ top: 6 })
              .width('100%')
          }
          .width('100%')
          .padding({ left: AppConfig.SPACE_MD, right: AppConfig.SPACE_MD, top: AppConfig.SPACE_XS })
        }

        // 结算入口：剧本播完或爆仓后可查看复盘
        if (this.finished || this.bankrupt) {
          Button('查看结算复盘')
            .width('100%')
            .height(38)
            .fontSize(AppConfig.FS_BODY)
            .backgroundColor(AppConfig.BTN_NEUTRAL)
            .fontColor(AppConfig.LIGHT_ACCENT)
            .margin({ bottom: AppConfig.SPACE_XS })
            .onClick(() => {
              this.stopPlay();
              this.onFinish();
            })
        }

        // 资金卡（周转小金库 / 还款入口）
        // 允许借款的档位始终显示；禁止借款的档位（困难）只在有负债时显示。
        // 困难档关掉的是「周转借款」，杠杆融资照样会记负债并按日计息，
        // 把这些全部藏起来，借了杠杆的玩家就再也进不了面板，只能等平仓或被强平。
        if (this.diff.loanAllowed || this.hasDebt) {
          Row() {
            Column() {
              Text(this.diff.loanAllowed ? '周转资金' : '融资负债')
                .fontSize(AppConfig.FS_BODY)
                .fontWeight(FontWeight.Medium)
                .fontColor(AppConfig.COLOR_TEXT)
              Text(this.diff.loanAllowed
                ? `可借额度 ${this.loanAvailText} · 年化 ${Math.round(this.diff.annualRate * 100)}% 复利`
                : `待还 ${this.debtText} · 本档不开放借款`)
                .fontSize(AppConfig.FS_CAPTION)
                .fontColor(this.diff.loanAllowed ? AppConfig.GRAY_TERTIARY : AppConfig.DEBT)
                .margin({ top: 2 })
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
            Blank()
            Text(this.diff.loanAllowed ? '借款 / 还款 ›' : '还款 ›')
              .fontSize(AppConfig.FS_CAPTION)
              .fontColor(AppConfig.LIGHT_ACCENT)
              .padding({ left: 10, right: 6, top: 8, bottom: 8 })
              .stateStyles({
                pressed: {
                  .backgroundColor(AppConfig.PRESS_FILL_FLAT)
                  .borderRadius(AppConfig.RADIUS_SM)
                }
              })
              .onClick(() => {
                this.openLoan();
              })
          }
          .width('100%')
          .padding({ left: 14, right: 14, top: 10, bottom: 10 })
          .margin({ top: 10 })
          .backgroundColor(AppConfig.LIGHT_CARD)
          .borderRadius(AppConfig.RADIUS_LG)
          .border({ width: 1, color: AppConfig.LINE })
        }

        Text('这是模拟游戏，不构成任何投资建议。')
          .fontSize(AppConfig.FS_CAPTION)
          .fontColor(AppConfig.GRAY_TERTIARY)
          .margin({ top: AppConfig.SPACE_SM, bottom: 4 })
        }
        .width('100%')
        .padding({ bottom: AppConfig.SPACE_SM })
          }
          .width('100%')
          .padding({ left: AppConfig.SPACE_MD, right: AppConfig.SPACE_MD })
          .layoutWeight(1)
          .scrollBar(BarState.Auto)
          .edgeEffect(EdgeEffect.Spring)
        }
        .width('100%')
        .height('100%')

      // ===== 贷款面板 =====
      // 内容包在 Scroll 里并开启键盘避让，避免键盘弹出时「借入 / 还款」被顶出屏幕
      if (this.showLoan) {
        Column() {
          Scroll() {
            Column() {
            Row() {
              Text('资金与贷款')
                .fontSize(AppConfig.FS_NUM)
                .fontWeight(FontWeight.Bold)
                .fontColor(AppConfig.COLOR_TEXT)
              Blank()
              Text('✕')
                .fontSize(AppConfig.FS_BODY)
                .fontColor(AppConfig.COLOR_SUB)
                .padding(4)
                .stateStyles({
                  pressed: {
                    .backgroundColor(AppConfig.PRESS_FILL_FLAT)
                    .borderRadius(AppConfig.RADIUS_SM)
                  }
                })
                .onClick(() => {
                  this.showLoan = false;
                })
            }
            .width('100%')

            Row() {
              Column() {
                Text('可用现金')
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(AppConfig.COLOR_SUB)
                Text(this.cashText)
                  .fontSize(AppConfig.FS_BODY)
                  .fontColor(AppConfig.COLOR_TEXT)
                  .margin({ top: 4 })
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)

              Column() {
                Text('当前负债')
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(AppConfig.COLOR_SUB)
                Text(this.debtText)
                  .fontSize(AppConfig.FS_BODY)
                  .fontColor(AppConfig.DEBT)
                  .margin({ top: 4 })
                Text(`本金 ${this.debtPrincipalText} + 息 ${this.debtInterestText}`)
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(AppConfig.DEBT)
                  .margin({ top: 2 })
              }
              .alignItems(HorizontalAlign.Center)
              .layoutWeight(1)

              Column() {
                Text('可借额度')
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(AppConfig.COLOR_SUB)
                Text(this.diff.loanAllowed ? this.loanAvailText : '不开放')
                  .fontSize(AppConfig.FS_BODY)
                  .fontColor(this.diff.loanAllowed ? AppConfig.COLOR_TEXT : AppConfig.GRAY_TERTIARY)
                  .margin({ top: 4 })
              }
              .alignItems(HorizontalAlign.End)
              .layoutWeight(1)
            }
            .width('100%')
            .margin({ top: 16 })

            Row() {
              Text(this.diff.loanAllowed
                ? `日息 ${(this.diff.annualRate / 250 * 100).toFixed(3)}% · 年化 ${Math.round(this.diff.annualRate * 100)}% · 每个交易日复利`
                : '本档不开放借款，已有利息仍按日计提')
                .fontSize(AppConfig.FS_CAPTION)
                .fontColor(AppConfig.GRAY_TERTIARY)
              Blank()
              Text(`每天约 +${this.dailyInterestText}`)
                .fontSize(AppConfig.FS_CAPTION)
                .fontColor(this.dailyInterestText === '0' ? AppConfig.GRAY_TERTIARY : AppConfig.DEBT)
            }
            .width('100%')
            .margin({ top: 10 })

            if (this.diff.loanAllowed) {
              Row() {
                TextInput({ text: this.loanAmountText, placeholder: '金额（元）' })
                  .type(InputType.Number)
                  .layoutWeight(1)
                  .height(44)
                  .fontSize(AppConfig.FS_TITLE)
                  .fontColor(AppConfig.COLOR_TEXT)
                  .placeholderColor(AppConfig.GRAY_TERTIARY)
                  .backgroundColor(AppConfig.FILL)
                  .borderRadius(AppConfig.RADIUS_SM)
                  .onChange((v: string) => {
                    this.loanAmountText = v;
                    this.updateLoanPreview();
                  })
                Text('元')
                  .fontSize(AppConfig.FS_BODY)
                  .fontColor(AppConfig.COLOR_SUB)
                  .margin({ left: 8 })
              }
              .width('100%')
              .margin({ top: 12 })

              if (this.loanPreviewText !== '') {
                Text(this.loanPreviewText)
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(AppConfig.DEBT)
                  .lineHeight(15)
                  .width('100%')
                  .margin({ top: 6 })
              }

              Row({ space: 8 }) {
                // 快捷金额按本金的 10% / 20% / 50% 取整，避免小本金档位
                // 里点「50万」直接超出可借额度这类错位
                Button(this.quickLoanText(0.1))
                  .layoutWeight(1)
                  .height(34)
                  .fontSize(AppConfig.FS_BODY)
                  .backgroundColor(AppConfig.FILL)
                  .fontColor(AppConfig.GRAY_SECONDARY)
                  .onClick(() => {
                    this.fillLoan(this.quickLoanValue(0.1));
                  })
                Button(this.quickLoanText(0.2))
                  .layoutWeight(1)
                  .height(34)
                  .fontSize(AppConfig.FS_BODY)
                  .backgroundColor(AppConfig.FILL)
                  .fontColor(AppConfig.GRAY_SECONDARY)
                  .onClick(() => {
                    this.fillLoan(this.quickLoanValue(0.2));
                  })
                Button(this.quickLoanText(0.5))
                  .layoutWeight(1)
                  .height(34)
                  .fontSize(AppConfig.FS_BODY)
                  .backgroundColor(AppConfig.FILL)
                  .fontColor(AppConfig.GRAY_SECONDARY)
                  .onClick(() => {
                    this.fillLoan(this.quickLoanValue(0.5));
                  })
                Button('用完额度')
                  .layoutWeight(1.4)
                  .height(34)
                  .fontSize(AppConfig.FS_BODY)
                  .backgroundColor(AppConfig.FILL)
                  .fontColor(AppConfig.LIGHT_ACCENT)
                  .onClick(() => {
                    this.fillLoanMax();
                  })
              }
              .width('100%')
              .margin({ top: 10 })
            } else {
              // 禁止借款档位：把输入框和快捷金额整块换成说明，
              // 避免留一堆点了没反应的按钮
              Column() {
                Text('本档只给自有资金')
                  .fontSize(AppConfig.FS_BODY)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(AppConfig.DEBT)
                Text('困难难度关闭周转借款，加仓只能用自有资金或融资杠杆。已产生的负债（含融资）随时可结清。')
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(AppConfig.GRAY_TERTIARY)
                  .lineHeight(17)
                  .margin({ top: 6 })
              }
              .width('100%')
              .alignItems(HorizontalAlign.Start)
              .padding(12)
              .margin({ top: 12 })
              .backgroundColor(AppConfig.FILL)
              .borderRadius(AppConfig.RADIUS_SM)
            }

            if (this.loanTip !== '') {
              Text(this.loanTip)
                .fontSize(AppConfig.FS_CAPTION)
                .fontColor(AppConfig.COLOR_UP)
                .margin({ top: 8 })
            }

            if (this.diff.loanAllowed) {
              Row({ space: 10 }) {
                Button('借入')
                  .layoutWeight(1)
                  .height(46)
                  .fontSize(AppConfig.FS_TITLE)
                  .backgroundColor(AppConfig.COLOR_ACCENT)
                  .fontColor(AppConfig.COLOR_TEXT)
                  .onClick(() => {
                    this.confirmBorrow();
                  })
                Button('还款')
                  .layoutWeight(1)
                  .height(46)
                  .fontSize(AppConfig.FS_TITLE)
                  .backgroundColor(AppConfig.BTN_NEUTRAL)
                  .fontColor(AppConfig.COLOR_TEXT)
                  .onClick(() => {
                    this.confirmRepay();
                  })
              }
              .width('100%')
              .margin({ top: 16 })
            } else {
              // 只留还款：还款金额直接按负债总额给满，少一步输入
              Button('结清负债')
                .width('100%')
                .height(46)
                .fontSize(AppConfig.FS_TITLE)
                .backgroundColor(AppConfig.BTN_NEUTRAL)
                .fontColor(AppConfig.COLOR_TEXT)
                .margin({ top: 16 })
                .onClick(() => {
                  this.loanAmountText = `${Math.ceil(AppContext.getTrading().debt)}`;
                  this.confirmRepay();
                })
            }
          }
          .width('100%')
          .padding({ left: 20, right: 20, top: 20, bottom: 20 })
          .backgroundColor(AppConfig.LIGHT_CARD)
          .borderRadius({ topLeft: AppConfig.RADIUS_LG, topRight: AppConfig.RADIUS_LG })
          .alignItems(HorizontalAlign.Start)
          }
          .width('100%')
          .constraintSize({ maxHeight: '86%' })
          .scrollBar(BarState.Off)
          .edgeEffect(EdgeEffect.None)
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.End)
        .backgroundColor('rgba(20,24,30,0.32)')
        .onClick(() => {
          this.showLoan = false;
        })
      }

      // ===== 平仓结果弹窗 =====
      // 按盈亏分两套文案：赚钱就恭喜，亏钱就安慰。玩家平完仓第一眼
      // 想看的是「这单赚了还是亏了」，一个 toast 撑不起这个信息量。
      if (this.showCloseResult) {
        Column() {
          Column() {
            // 顶部圆形图标：赚=绿勾，亏=红叹号
            Text(this.closePnl >= 0 ? '✓' : '!')
              .fontSize(34)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.closePnl >= 0 ? AppConfig.DOWN_TEXT : AppConfig.UP_TEXT)
              .width(72)
              .height(72)
              .textAlign(TextAlign.Center)
              .borderRadius(36)
              .backgroundColor(this.closePnl >= 0 ? AppConfig.DOWN_SOFT : AppConfig.UP_SOFT)

            Text(this.closePnl > 0 ? '平仓成功，漂亮！'
              : (this.closePnl === 0 ? '平仓成功，不赚不赔' : '平仓完成，别灰心'))
              .fontSize(AppConfig.FS_TITLE + 4)
              .fontWeight(FontWeight.Bold)
              .fontColor(AppConfig.COLOR_TEXT)
              .margin({ top: 16 })

            Text(`${this.closeDesc}，盈亏计入可用余额。`)
              .fontSize(AppConfig.FS_CAPTION)
              .fontColor(AppConfig.GRAY_SECONDARY)
              .textAlign(TextAlign.Center)
              .margin({ top: 8 })
              .padding({ left: 8, right: 8 })

            // 盈亏数字块
            Column() {
              Text('本次交易盈亏')
                .fontSize(AppConfig.FS_CAPTION)
                .fontColor(AppConfig.GRAY_SECONDARY)
              Text(`${this.closePnl < 0 ? '-' : (this.closePnl > 0 ? '+' : '')}¥${this.formatMoney(Math.abs(this.closePnl))}`)
                .fontSize(AppConfig.FS_DISPLAY)
                .fontWeight(FontWeight.Bold)
                .fontColor(this.closePnl >= 0 ? AppConfig.DOWN_TEXT : AppConfig.UP_TEXT)
                .margin({ top: 6 })
              Text(`${this.closeQty} 股`)
                .fontSize(AppConfig.FS_CAPTION)
                .fontColor(AppConfig.GRAY_TERTIARY)
                .margin({ top: 4 })
            }
            .width('100%')
            .padding({ top: 16, bottom: 16 })
            .margin({ top: 18 })
            .borderRadius(AppConfig.RADIUS_MD)
            .backgroundColor(this.closePnl >= 0 ? AppConfig.DOWN_SOFT : AppConfig.UP_SOFT)
            .alignItems(HorizontalAlign.Center)

            Button('知道了')
              .width('100%')
              .height(48)
              .fontSize(AppConfig.FS_TITLE)
              .fontWeight(FontWeight.Medium)
              .backgroundColor(this.closePnl >= 0 ? AppConfig.COLOR_DOWN : AppConfig.COLOR_UP)
              .fontColor(AppConfig.LIGHT_CARD)
              .borderRadius(AppConfig.RADIUS_MD)
              .margin({ top: 20 })
              .onClick(() => {
                this.dismissCloseResult();
              })
          }
          .width(320)
          .padding(24)
          .backgroundColor(AppConfig.LIGHT_CARD)
          .borderRadius(AppConfig.RADIUS_LG)
          .alignItems(HorizontalAlign.Center)
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .backgroundColor('rgba(20,24,30,0.42)')
        .onClick(() => {
          this.dismissCloseResult();
        })
      }

      // ===== 融资确认弹窗 =====
      // 杠杆不是参数，是借钱。所以点买入先停在这里：
      // 借多少、每天多少利息、借完总负债和担保比例到多少，全部摆明，确认才成交。
      if (this.showBorrowConfirm) {
        Column() {
          Column() {
            Text('融资买入')
              .fontSize(AppConfig.FS_TITLE + 4)
              .fontWeight(FontWeight.Bold)
              .fontColor(AppConfig.COLOR_TEXT)

            Text('自有资金不足，需要向系统融资。这笔钱会计入负债并按日计息。')
              .fontSize(AppConfig.FS_CAPTION)
              .fontColor(AppConfig.GRAY_SECONDARY)
              .textAlign(TextAlign.Center)
              .lineHeight(19)
              .margin({ top: 8 })
              .padding({ left: 2, right: 2 })

            Column() {
              Row() {
                Text('本次融资')
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(AppConfig.GRAY_SECONDARY)
                Blank()
                Text(`¥${this.formatMoney(this.borrowConfirmAmount)}`)
                  .fontSize(AppConfig.FS_NUM)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(AppConfig.WARN)
              }
              .width('100%')

              Row() {
                Text(`日息（年化 ${(this.borrowConfirmRate * 100).toFixed(0)}%）`)
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(AppConfig.GRAY_SECONDARY)
                Blank()
                Text(`¥${this.formatMoney(this.borrowConfirmDaily)}`)
                  .fontSize(AppConfig.FS_BODY)
                  .fontColor(AppConfig.COLOR_TEXT)
              }
              .width('100%')
              .margin({ top: 8 })

              Divider()
                .color(AppConfig.LIGHT_LINE)
                .margin({ top: 10, bottom: 10 })

              Row() {
                Text('成交后总负债')
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(AppConfig.GRAY_SECONDARY)
                Blank()
                Text(`¥${this.formatMoney(this.borrowConfirmTotalDebt)}`)
                  .fontSize(AppConfig.FS_BODY)
                  .fontColor(AppConfig.COLOR_TEXT)
              }
              .width('100%')

              Row() {
                Text('维持担保比例')
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(AppConfig.GRAY_SECONDARY)
                Blank()
                Text(this.borrowConfirmRatio > 0
                  ? `${(this.borrowConfirmRatio * 100).toFixed(0)}%`
                  : '—')
                  .fontSize(AppConfig.FS_BODY)
                  .fontColor(this.borrowConfirmRatio > 0 && this.borrowConfirmRatio < 1.3
                    ? AppConfig.COLOR_UP
                    : AppConfig.COLOR_TEXT)
              }
              .width('100%')
              .margin({ top: 8 })
            }
            .width('100%')
            .padding(14)
            .margin({ top: 16 })
            .backgroundColor(AppConfig.FILL_SOFT)
            .borderRadius(AppConfig.RADIUS_MD)
            .alignItems(HorizontalAlign.Start)

            Button(`确认借入并买入`)
              .width('100%')
              .height(46)
              .fontSize(AppConfig.FS_TITLE)
              .fontWeight(FontWeight.Medium)
              .backgroundColor(AppConfig.COLOR_ACCENT)
              .fontColor(AppConfig.COLOR_TEXT)
              .borderRadius(AppConfig.RADIUS_MD)
              .margin({ top: 18 })
              .onClick(() => {
                this.confirmBorrowAndBuy();
              })

            Button('取消')
              .width('100%')
              .height(42)
              .fontSize(AppConfig.FS_BODY)
              .backgroundColor(Color.Transparent)
              .fontColor(AppConfig.GRAY_SECONDARY)
              .margin({ top: 6 })
              .onClick(() => {
                this.cancelBorrowConfirm();
              })
          }
          .width(320)
          .padding(22)
          .backgroundColor(AppConfig.LIGHT_CARD)
          .borderRadius(AppConfig.RADIUS_LG)
          .alignItems(HorizontalAlign.Center)
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .backgroundColor('rgba(20,24,30,0.42)')
      }

      // ===== 追缴保证金弹窗 =====
      // 净资产逼近强平线时自动暂停并询问。补的钱从可用余额划走，
      // 现金和债务同时减少…… 不行，那样净资产不变。
      // 所以这里是「外部注资」：直接加现金、不记负债，净资产真的会上升。
      if (this.showMarginCall) {
        Column() {
          Column() {
            Text('!')
              .fontSize(32)
              .fontWeight(FontWeight.Bold)
              .fontColor(AppConfig.WARN)
              .width(64)
              .height(64)
              .textAlign(TextAlign.Center)
              .borderRadius(32)
              .backgroundColor(AppConfig.FILL_SELECTED)

            Text('保证金不足')
              .fontSize(AppConfig.FS_TITLE + 4)
              .fontWeight(FontWeight.Bold)
              .fontColor(AppConfig.COLOR_TEXT)
              .margin({ top: 14 })

            Text('净资产已接近强制平仓线，行情已暂停。')
              .fontSize(AppConfig.FS_CAPTION)
              .fontColor(AppConfig.GRAY_SECONDARY)
              .textAlign(TextAlign.Center)
              .margin({ top: 6 })
              .padding({ left: 4, right: 4 })

            Text('追加的钱从场外注入，不计入负债、不产生利息')
              .fontSize(AppConfig.FS_CAPTION)
              .fontColor(AppConfig.GRAY_TERTIARY)
              .textAlign(TextAlign.Center)
              .margin({ top: 4 })
              .padding({ left: 4, right: 4 })

            // 三条关键数字
            Column() {
              Row() {
                Text('当前净资产')
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(AppConfig.GRAY_SECONDARY)
                Blank()
                Text(`¥${this.formatMoney(this.marginCallNet)}`)
                  .fontSize(AppConfig.FS_BODY)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(AppConfig.COLOR_TEXT)
              }
              .width('100%')

              Row() {
                Text('强制平仓线')
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(AppConfig.GRAY_SECONDARY)
                Blank()
                Text(`¥${this.formatMoney(this.marginCallLine)}`)
                  .fontSize(AppConfig.FS_BODY)
                  .fontColor(AppConfig.COLOR_UP)
              }
              .width('100%')
              .margin({ top: 8 })

              Divider()
                .color(AppConfig.LIGHT_LINE)
                .margin({ top: 10, bottom: 10 })

              Row() {
                Text('需补足')
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(AppConfig.GRAY_SECONDARY)
                Blank()
                Text(`¥${this.formatMoney(this.marginCallNeed)}`)
                  .fontSize(AppConfig.FS_NUM)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(AppConfig.WARN)
              }
              .width('100%')
            }
            .width('100%')
            .padding(14)
            .margin({ top: 16 })
            .backgroundColor(AppConfig.FILL_SOFT)
            .borderRadius(AppConfig.RADIUS_MD)
            .alignItems(HorizontalAlign.Start)

            if (this.marginCallShortage !== '') {
              Row() {
                Text('!')
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontWeight(FontWeight.Bold)
                  .fontColor('#FFFFFF')
                  .width(16)
                  .height(16)
                  .textAlign(TextAlign.Center)
                  .borderRadius(8)
                  .backgroundColor(AppConfig.COLOR_UP)
                Text(this.marginCallShortage)
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(AppConfig.COLOR_UP)
                  .margin({ left: 6 })
                  .layoutWeight(1)
              }
              .width('100%')
              .padding({ left: 10, right: 10, top: 8, bottom: 8 })
              .margin({ top: 10 })
              .borderRadius(AppConfig.RADIUS_SM)
              .backgroundColor('#FDF0F0')
              .alignItems(VerticalAlign.Center)
            }

            Button(this.marginCallShortage === ''
              ? `追加 ¥${this.formatMoney(this.marginCallNeed)}`
              : '暂时无法追加')
              .width('100%')
              .height(46)
              .fontSize(AppConfig.FS_TITLE)
              .fontWeight(FontWeight.Medium)
              .backgroundColor(this.marginCallShortage === '' ? AppConfig.COLOR_ACCENT : AppConfig.FILL)
              .fontColor(this.marginCallShortage === '' ? AppConfig.COLOR_TEXT : AppConfig.GRAY_TERTIARY)
              .borderRadius(AppConfig.RADIUS_MD)
              .margin({ top: 18 })
              .enabled(this.marginCallShortage === '')
              .onClick(() => {
                this.confirmMarginCall();
              })

            Button('放弃，继续交易')
              .width('100%')
              .height(42)
              .fontSize(AppConfig.FS_BODY)
              .backgroundColor(Color.Transparent)
              .fontColor(AppConfig.GRAY_SECONDARY)
              .margin({ top: 6 })
              .onClick(() => {
                this.dismissMarginCall(false);
              })
          }
          .width(320)
          .padding(22)
          .backgroundColor(AppConfig.LIGHT_CARD)
          .borderRadius(AppConfig.RADIUS_LG)
          .alignItems(HorizontalAlign.Center)
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .backgroundColor('rgba(20,24,30,0.42)')
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(AppConfig.LIGHT_BG)
  }
}