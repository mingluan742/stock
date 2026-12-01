/**
 * 全局配置常量
 * 所有"魔法数字"集中在这里，改配置只动这一个文件
 */
export class AppConfig {
  /** 应用名 */
  static readonly APP_NAME: string = '涨跌实验室';
  /** 初始虚拟本金（**默认档位**的本金，实际数值见 models/Difficulty.ets） */
  static readonly INIT_CASH: number = 1000000;
  /** 默认难度序号（1 = 标准档），三档参数见 models/Difficulty.ets */
  static readonly DEFAULT_DIFFICULTY: number = 1;
  /** 默认加载的剧本 */
  static readonly DEFAULT_SCENARIO: string = 'crash-1929';
  /** 借款额度上限（等于初始本金） */
  static readonly MAX_LOAN: number = 1000000;
  /** 杠杆倍数上限 */
  static readonly MAX_LEVERAGE: number = 50;
  /** 总债务上限（含杠杆融资） */
  static readonly MAX_DEBT: number = 50000000;
  /** 爆仓预警线：净资产 ≤ 初始本金 × 该比例时预警并自动暂停 */
  static readonly WARN_NET_RATIO: number = 0.25;
  /** 维护保证金强平线：净资产 ≤ 初始本金 × 该比例时强制平仓 */
  static readonly LIQUIDATE_NET_RATIO: number = 0.1;
  /** 贷款年化利率 */
  static readonly ANNUAL_LOAN_RATE: number = 0.08;
  /** 贷款日利率：年化 8%，按每学期 250 个交易日折算 */
  static readonly DAILY_LOAN_RATE: number = AppConfig.ANNUAL_LOAN_RATE / 250;

  /** ===== 汇率回放（RateView）=====
   * 汇率页是独立的保证金账户，与股市页共用难度档（本金、杠杆上限、年化利率），
   * 但**不共用**交易服务：汇率的持仓单位是外币，与股票股数不能混算。
   */
  /** 单边手续费率（0.05%），按名义仓位收取，开平各一次 */
  static readonly FX_FEE_RATE: number = 0.0005;
  /** 回放节奏：一个 tick 推进一个交易日（不加插值，一下就是一天） */
  static readonly FX_TICK_MS: number = 1000;

  /** 涨（中国配色：红涨） */
  static readonly COLOR_UP: string = '#E64545';
  /** 跌（绿跌） */
  static readonly COLOR_DOWN: string = '#2E9E5B';
  /** 页面背景（v2.6 起统一亮色） */
  static readonly COLOR_BG: string = '#F6F7F9';
  /** 卡片背景 */
  static readonly COLOR_CARD: string = '#FFFFFF';
  /** 主文字 */
  static readonly COLOR_TEXT: string = '#16181D';
  /** 次要文字 */
  static readonly COLOR_SUB: string = '#7A808B';
  /** 强调色（金，填充用；文字请用 LIGHT_ACCENT） */
  static readonly COLOR_ACCENT: string = '#D4A34B';

  /** ===== 明亮主题（主界面 / 列表页） ===== */
  /** 页面背景 */
  static readonly LIGHT_BG: string = '#F6F7F9';
  /** 卡片背景 */
  static readonly LIGHT_CARD: string = '#FFFFFF';
  /** 主文字 */
  static readonly LIGHT_TEXT: string = '#16181D';
  /** 次要文字 */
  static readonly LIGHT_SUB: string = '#7A808B';
  /** 分割线 / 卡片描边 */
  static readonly LIGHT_LINE: string = '#E9EBF0';
  /** 强调色（深一档的金，浅底上更清晰） */
  static readonly LIGHT_ACCENT: string = '#B7791F';
  /** 强调卡片背景 */
  static readonly LIGHT_GOLD_BG: string = '#FDF8EC';
  /** 强调卡片描边 */
  static readonly LIGHT_GOLD_LINE: string = '#F0E3C4';

  /** ===== 设计变量（字号 / 圆角 / 间距 / 灰度） =====
   * 全项目只允许使用这一层 token，新增界面不要再写字面量，否则规范会重新失控。
   */

  /** 字号：只保留 5 档，相邻档位差距足够大才看得出层级 */
  /** 脚注 / 标签（原 8~10px 统一提到 11） */
  static readonly FS_CAPTION: number = 11;
  /** 正文 / 列表项 */
  static readonly FS_BODY: number = 13;
  /** 卡片标题 / 按钮 */
  static readonly FS_TITLE: number = 15;
  /** 关键数值（账户权益、价格） */
  static readonly FS_NUM: number = 22;
  /** 首屏主数值 */
  static readonly FS_DISPLAY: number = 30;

  /** 圆角：只保留 3 档 */
  /** 小元件：标签、色条、内联胶囊 */
  static readonly RADIUS_SM: number = 8;
  /** 卡片、按钮 */
  static readonly RADIUS_MD: number = 12;
  /** 大卡片、弹出面板 */
  static readonly RADIUS_LG: number = 16;

  /** 间距：只保留 4 档（4 的倍数，保证视觉节奏） */
  static readonly SPACE_XS: number = 8;
  static readonly SPACE_SM: number = 12;
  static readonly SPACE_MD: number = 16;
  static readonly SPACE_LG: number = 24;

  /** 灰度：只保留 2 档（白底对比度分别约 4.3:1 / 7.4:1） */
  /** 次要文字 */
  static readonly GRAY_SECONDARY: string = '#7A808B';
  /** 三级文字 / 说明（原 #9AA0A9 等 5 个值统一到此） */
  static readonly GRAY_TERTIARY: string = '#5F636B';

  /** ===== 语义色（避免各页面重复写字面量） ===== */
  /** 卡片描边 / 分割线（同 LIGHT_LINE） */
  static readonly LINE: string = '#E9EBF0';
  /** 输入框 / 次级填充 */
  static readonly FILL: string = '#F2F4F7';
  /** 同级浅填充（指标块、按钮底） */
  static readonly FILL_SOFT: string = '#F3F7F4';
  /** 选中行底色 */
  static readonly FILL_SELECTED: string = '#FBF4E5';
  /** 涨色浅底（标签、按钮） */
  static readonly UP_BG: string = '#FDECEC';
  /** 跌色浅底 */
  static readonly DOWN_BG: string = '#E9F6EF';
  /** 涨色按钮底 / 文字 */
  static readonly UP_SOFT: string = '#FBE4E4';
  static readonly UP_TEXT: string = '#B73333';
  /** 跌色按钮底 / 文字 */
  static readonly DOWN_SOFT: string = '#E2F2E8';
  static readonly DOWN_TEXT: string = '#1F6B45';
  /** 警示（接近爆仓 / 利息） */
  static readonly WARN: string = '#C9770F';
  /** 负债文字 */
  static readonly DEBT: string = '#A9701A';
  /** 中性按钮底 */
  static readonly BTN_NEUTRAL: string = '#EFF1F5';

  /** ===== 交互反馈（按压态）=====
   * 只做两层：缩放 + 底色压深一档。**不要**用位移 / 改阴影 / 改字号做按压，
   * 前两者会触发重排或每帧重算模糊，字号变化会让整行文字重新排版。
   *
   * 缩放比例随面积反比：整块卡片 2% 已经足够，按钮 3%，小胶囊才用到 6%。
   * 面积越大比例越要小，否则看起来像整页在抖。
   */
  /** 大卡（历史 / 随机 / 汇率 / 继续上一局） */
  static readonly PRESS_SCALE_CARD: number = 0.98;
  /** 按钮（买入 / 卖出 / 确认） */
  static readonly PRESS_SCALE_BUTTON: number = 0.97;
  /** 列表细条（成就 / 战绩）—— 整行缩放太明显，只压 1% */
  static readonly PRESS_SCALE_ROW: number = 0.99;
  /** 小胶囊 / 标签 */
  static readonly PRESS_SCALE_CHIP: number = 0.94;
  /** 白卡按下后的底色（原 #FFFFFF，压深一档但不脏） */
  static readonly PRESS_FILL_CARD: string = '#F4F6F9';
  /** 金卡按下后的底色（原 #FDF8EC） */
  static readonly PRESS_FILL_GOLD: string = '#F7EDD5';
  /** 无底色元素（纯文字链、难度卡标题行）按下时的浅填充 */
  static readonly PRESS_FILL_FLAT: string = '#F2F4F7';

  /** ===== 预览器开关 =====
   * Previewer 有几条硬限制，真机上完全正常、但预览器里会白屏或崩溃：
   * 1. 自定义组件里嵌套 Canvas（行情图）渲染失败 → 预览时换纯布局的 SimpleChart
   * 2. 不执行 aboutToAppear，也不走 EntryAbility 的初始化 → 预览停在首页
   * 3. 拿不到 resourceManager → TradeView 加载剧本会抛错，退回时用仿真数据兜底
   *
   * 这个开关**只控制图表渲染与数据兜底**，不参与任何业务逻辑分支，
   * 更不能用来跳过新手引导之类的流程 —— 否则真机会跟着一起坏。
   * 真机 / 模拟器上把这里改成 false 即可恢复完整 Canvas 图表。
   */
  /**
   * 【上架前必须改成 false】
   *
   * 这是**构建期**常量，DevEco 编译时会做常量折叠：值为 true 时，
   * `SimpleChart` / `PriceChart` 的分支和 `mockFill()` 会被一起打进产物，
   * 导致正式包里出现「示例剧本（预览）」这类假数据界面。
   * 发布 Release 包前请改为 false，让真机走完整 Canvas 图表与真实剧本数据。
   *
   * 开发期需要看图表结构时再改回 true 即可。
   */
  static readonly PREVIEW_MODE: boolean = false;
}