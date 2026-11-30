import { ReviewInput } from './AiService';

/**
 * 离线规则点评。
 *
 * 为什么需要它：
 * - 结算页在未配置 API Key 时，原先行只显示「去设置 API Key」，一个字的点评都没有；
 * - 设置页帮助文案与 README 都承诺过「未填 Key 时仍会显示本地生成的点评」，需要兑现；
 * - 答辩演示时若没有网络或没有 Key，也要能展示「本局有个针对性结论」。
 *
 * 它到底是什么：
 * - 不联网、不调用任何模型，只是按收益率、回撤、胜率、杠杆、换手、负债这几个指标分档，
 *   挑出最突出的一个问题拼成一段话；
 * - 因此界面上必须标注「离线规则点评」，不能当成 AI 生成——这是事实边界，答辩时要讲清。
 *
 * 输出约束与模型提示词保持一致：不超过 180 字、不分点、不加标题、不使用 emoji。
 */
export class LocalReview {
  /** 百分比，保留一位小数 */
  private static pct(v: number): string {
    return `${(v * 100).toFixed(1)}%`;
  }

  /** 金额，超过一万折算成「x.x 万」，避免长数字挤满一行 */
  private static money(v: number): string {
    const n: number = Math.round(Math.abs(v));
    if (n >= 10000) {
      return `${(n / 10000).toFixed(1)} 万`;
    }
    return `${n}`;
  }

  /** 生成一段点评。同一局数据多次调用结果稳定，便于答辩复现。 */
  static build(input: ReviewInput): string {
    const ret: number = input.returnPct;
    const bench: number = input.benchPct;
    const diff: number = ret - bench;

    // 第一句：收益与同期标的的对比，这是全局结论
    let text: string = `${input.scenarioName}这一局你${ret >= 0 ? '赚了' : '亏了'} ` +
      `${LocalReview.pct(Math.abs(ret))}，同期标的${bench >= 0 ? '涨' : '跌'} ` +
      `${LocalReview.pct(Math.abs(bench))}，${diff >= 0 ? '跑赢' : '跑输'} ` +
      `${LocalReview.pct(Math.abs(diff))}。`;

    // 第二、三句：只挑一个最突出的问题，再给一条能执行的建议
    let issue: string = '';
    let advice: string = '';

    if (input.bankrupt) {
      issue = '中途被强制平仓，说明仓位规模已经超出账户能承受的边界。';
      advice = '下次开仓前先算清最坏情况亏多少，把单笔风险压到本金的一成以内。';
    } else if (input.maxDrawdown >= 0.35) {
      issue = `最大回撤 ${LocalReview.pct(input.maxDrawdown)}，中途几乎把浮盈全数还了回去。`;
      advice = '回撤扩大时先减仓再观察，不要用加仓去摊低成本。';
    } else if (input.maxLeverage >= 3) {
      issue = `最高用到 ${input.maxLeverage} 倍杠杆，融资把波动同比例放大了。`;
      advice = '杠杆只在自己扛得住反向波动时使用，并留足维持担保比例。';
    } else if (input.tradeCount >= 30) {
      issue = `一局成交 ${input.tradeCount} 笔，换手偏高，手续费累计 ${LocalReview.money(input.feeTotal)} 元。`;
      advice = '减少没有依据的进出，把交易次数留给最有把握的那几次。';
    } else if (input.tradeCount >= 5 && input.winRate < 0.4) {
      issue = `胜率只有 ${LocalReview.pct(input.winRate)}，说明进场时点还判断不稳。`;
      advice = '下单前先写下买入理由，理由不成立就不动手。';
    } else if (input.debt > 0) {
      issue = `收工时仍有 ${LocalReview.money(input.debt)} 元融资没还，负债是按日计息的。`;
      advice = '盈利后先把融资还清，别带着负债进入下一局。';
    } else if (ret > 0 && input.maxDrawdown < 0.15) {
      issue = `回撤控制在 ${LocalReview.pct(input.maxDrawdown)} 以内，整体节奏比较稳。`;
      advice = '保持这个仓位节奏，把精力放在选时而不是加大仓位。';
    } else {
      issue = `最大回撤 ${LocalReview.pct(input.maxDrawdown)}，波动控制还有余量。`;
      advice = '给每笔交易设一个明确的止损位，触线就执行，不要临场改主意。';
    }

    text += issue + advice;
    text += '以上为离线规则点评，仅作学习参考。';
    return text;
  }
}
