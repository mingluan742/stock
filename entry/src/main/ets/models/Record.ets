/**
 * 一局战绩（历史战绩 / 战绩收藏的持久化单元）
 *
 * 设计原则：**战绩是历史，必须冻结在记录那一刻**。
 * 场景名、难度名都冗余存中文，不能只存 id 靠实时查表 ——
 * 一旦以后改了名字（比如「硬核」改「困难」），老记录会跟着变，
 * 玩家会觉得自己的战绩被动过手脚。
 */
export interface RoundRecord {
  /** 唯一 id：时间戳 + 随机后缀。不用自增，存档恢复后自增会撞 */
  id: string;
  /** 结束时间戳（毫秒），列表排序与展示日期都靠它 */
  finishedAt: number;

  // ---- 本局身份 ----
  /** 'history' 历史剧本 / 'random' 随机模拟 */
  mode: string;
  scenarioId: string;
  /** 场景中文名，冗余存储 */
  scenarioName: string;
  /** 'easy' | 'normal' | 'hard' */
  difficultyId: string;
  /** 难度中文名，冗余存储 */
  difficultyName: string;

  // ---- 结果 ----
  /** 本局初始本金：三档差 5 倍，不算收益率就没法横向比较 */
  initCash: number;
  netAsset: number;
  /** 收益率，正负都存，展示时按红涨绿跌上色 */
  returnRate: number;
  maxDrawdown: number;
  /** 结算页那句评价（结构化规则生成，非 AI） */
  verdict: string;
  /** AI 复盘点评原文。空串表示这一局没有生成过 */
  aiComment: string;
  /** 跑赢还是跑输同期标的（百分点，正为跑赢） */
  benchDiff: number;

  // ---- 过程 ----
  tradeCount: number;
  winRate: number;
  maxLeverage: number;
  totalBorrowed: number;
  dayIndex: number;
  totalDays: number;
  /** 爆仓 */
  bankrupt: boolean;

  // ---- 收藏 ----
  pinned: boolean;
  /** 收藏时间戳，收藏分区内排序用；未收藏为 0 */
  pinnedAt: number;
}

/** 战绩汇总（从记录实时算出，不单独持久化） */
export interface RecordSummary {
  /** 非收藏战绩条数（最近 N 局，滚动淘汰） */
  recentCount: number;
  /** 收藏条数 */
  pinnedCount: number;
  /** 最高收益 */
  bestRate: number;
  /** 最高收益那一局的标题，没有记录时为空串 */
  bestTitle: string;
  /** 最大亏损 */
  worstRate: number;
  worstTitle: string;
}
