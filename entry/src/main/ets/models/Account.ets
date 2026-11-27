import { AppConfig } from '../config/AppConfig';

/**
 * 账户实体：现金 + 持仓 + 持仓总成本
 * 成本用"总成本"而非"均价"，买入直接累加、卖出按均价扣减，避免浮点误差累积
 *
 * 注意：cash 的初值由调用方传入（跟随难度档位的初始本金），
 * **不要**在字段上写 `= AppConfig.INIT_CASH` —— 字段初始化器会在构造参数
 * 之前执行，把不同难度的本金覆盖回默认值。
 */
export class Account {
  /** 可用现金 */
  cash: number;
  /** 持仓股数 */
  shares: number = 0;
  /** 持仓总成本（股数 × 均价） */
  cost: number = 0;

  constructor(cash: number = AppConfig.INIT_CASH) {
    this.cash = cash;
  }
}