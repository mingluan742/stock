/**
 * 难度档位：三档，各档差异全部集中在下面这张表里。
 *
 * 设计原则 —— **难度必须能被玩家当场感知**，不能只是数字调小一点：
 * 1. 节奏：T1 每 1.20 秒走一天，T2 0.78 秒，T3 0.49 秒。
 *    同一份 168 天的剧本，T1 要坐 3 分半、T3 只有 1 分半，
 *    T3 下根本来不及算仓位，只能凭盘感 —— 这才是「难」。
 * 2. 本金：T1 100 万 / T2 50 万 / T3 20 万。本金越小，
 *    1% 的资金管理误差就越致命，仓位必须精确。
 * 3. 杠杆：T1 上限 10 倍，T3 放开到 50 倍。
 *    注意这不代表 T3 更爽 —— 高杠杆同时把强平线抬到 30%，
 *    反向波动 1% 就可能被强平，是「给你刀，也给你绳子」。
 * 4. 预警 / 强平线：T1 净资产跌到 20% 才强制平仓，T3 跌到 40% 就爆。
 * 5. 融资利息：T1 年化 4%，T3 年化 15%。拿杠杆扛整段剧本的成本天差地别。
 * 6. 最大借款：T1 可借 3 倍本金，T2 可借 2 倍；**T3（困难）完全不开放借款**。
 *    困难档只给自有资金 + 杠杆融资，没有「借一笔周转」这条退路，
 *    亏了就是亏了，逼玩家从一开始就把仓位算准。
 *
 * 存档兼容：SaveSnapshot.difficulty 缺省时按 T2（标准）恢复，
 * 老存档继续推进不会报错。
 */

/** 单档难度的全部可调参数 */
export interface DifficultyConfig {
  /** 存档 / 透传用的稳定 id */
  id: string;
  /** 展示名：休闲 / 标准 / 硬核 */
  name: string;
  /** 一句话说明（列表页 / 弹层里显示） */
  tagline: string;
  /** 每推进一个交易日的间隔（毫秒） */
  tickMs: number;
  /** 初始虚拟本金 */
  initCash: number;
  /** 杠杆倍数上限 */
  maxLeverage: number;
  /**
   * 是否开放「周转资金」借款。
   * false 时 borrow() 直接拒绝、可借额度恒为 0、交易页的周转资金卡置灰；
   * 杠杆融资（buy 时按倍数配资）是另一套通道，不受此开关影响。
   */
  loanAllowed: boolean;
  /** 借款额度上限（相对初始本金的倍数） */
  maxLoanMultiple: number;
  /** 总债务上限（相对初始本金的倍数，含杠杆融资） */
  maxDebtMultiple: number;
  /** 爆仓预警线：净资产 ≤ 初始本金 × 该比例时暂停并提示 */
  warnRatio: number;
  /** 维护保证金强平线：净资产 ≤ 初始本金 × 该比例时强制平仓 */
  liquidateRatio: number;
  /** 贷款年化利率 */
  annualRate: number;
}

/** 档位序号（0/1/2 与界面上的三颗按钮一一对应） */
export const DIFF_EASY: number = 0;
export const DIFF_NORMAL: number = 1;
export const DIFF_HARD: number = 2;

/** 三档参数表：改数值只动这里，其余模块一律通过 DifficultyService 取值 */
export const DIFFICULTIES: DifficultyConfig[] = [
  {
    id: 'easy',
    name: '休闲',
    tagline: '慢慢看，慢慢想',
    // 1.2 秒一天：足够看完一根 K 线再决定要不要动手
    tickMs: 1200,
    initCash: 1000000,
    maxLeverage: 10,
    loanAllowed: true,
    maxLoanMultiple: 3,
    maxDebtMultiple: 15,
    warnRatio: 0.2,
    liquidateRatio: 0.05,
    annualRate: 0.04
  },
  {
    id: 'normal',
    name: '标准',
    tagline: '和历史同速',
    // 0.78 秒一天：目前全项目的默认节奏，老存档按这一档恢复
    tickMs: 780,
    initCash: 500000,
    maxLeverage: 20,
    loanAllowed: true,
    maxLoanMultiple: 2,
    maxDebtMultiple: 10,
    warnRatio: 0.25,
    liquidateRatio: 0.1,
    annualRate: 0.08
  },
  {
    id: 'hard',
    name: '困难',
    tagline: '来不及算，只能凭盘感',
    // 0.49 秒一天：一根 K 线在眼前一闪而过，靠预判而不是计算
    tickMs: 490,
    initCash: 200000,
    // 杠杆给到 50 倍，但强平线同时抬到 40%，是一把双刃刀
    maxLeverage: 50,
    // 困难档**禁止借款**：只剩自有资金和杠杆融资两条路。
    // 借款额度与总债务倍数在这里只是形式值（额度已被 loanAllowed 压成 0），
    // 真正约束杠杆融资的是 maxDebtMultiple。
    loanAllowed: false,
    maxLoanMultiple: 0,
    maxDebtMultiple: 5,
    // 两条线都以「初始本金 × 比例」换算成金额，净资产从高往低跌，先碰到金额大的那条，
    // 所以必须 warnRatio > liquidateRatio，否则预警分支永远走不到。
    // 预警线 50%（本金 10 万）→ 强平线 40%（本金 8 万）：中间留 10 个百分点补仓窗口。
    // （早期版本写成 warn 0.35、后来又改成 0.3，两个值都低于 0.4 的强平线，
    //   等于把预警设在了强平之后——困难档实际上从来没有预警过，见报告 3.3 问题 P2。）
    warnRatio: 0.5,
    liquidateRatio: 0.4,
    annualRate: 0.15
  }
];

/** 按序号取配置，越界一律回落到标准档 */
export function difficultyAt(index: number): DifficultyConfig {
  if (index < 0 || index >= DIFFICULTIES.length) {
    return DIFFICULTIES[DIFF_NORMAL];
  }
  return DIFFICULTIES[index];
}
