/**
 * 交易流水：每笔成交记录，用于结算复盘
 */
export interface TradeRecord {
  /** 成交交易日 */
  date: string;
  /** '买' / '卖' */
  side: string;
  /** 成交价 */
  price: number;
  /** 成交股数 */
  qty: number;
  /** 手续费 */
  fee: number;
  /** 成交金额（price × qty） */
  amount: number;
  /** 本笔已实现盈亏（平仓时相对均价；开仓为 0） */
  realized: number;
  /**
   * 成交标的 id（单标的剧本为空串）。
   *
   * 随机模拟是多标的：所有股票的成交都堆在同一条流水里，
   * 复盘页按日期在「当前这只股票」的曲线上打点，不区分标的就会
   * 把 B 股的成交画到 A 股的曲线上。旧存档没有这个字段，按空串处理。
   */
  stockId?: string;
}