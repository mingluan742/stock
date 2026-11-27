import { AppConfig } from '../config/AppConfig';
import { DIFFICULTIES, DifficultyConfig } from '../models/Difficulty';

/**
 * 难度选择面板（可内嵌、可浮层）。
 *
 * 两种用法：
 * 1. **主页内嵌**：`Embedded=false`（默认），只渲染三档胶囊 + 参数明细 + 说明，
 *    外面自己套卡片。主页用它做「全局难度设置」。
 * 2. **浮层**：`Embedded=true`，额外画半透明遮罩、底部圆角、取消/确认按钮。
 *    历史剧本单独开局时可用（目前主页统一设置，暂未启用）。
 *
 * 核心交互：点胶囊立即回调 onPick，不确认就直接生效 ——
 * 难度是「全局偏好」，改完马上能在下方参数明细里看到结果，比多一步确认更直接。
 */
@Component
export struct DifficultyPanel {
  /** 当前选中档位（由父组件传入并持有，便于双向同步） */
  @Prop selected: number = 1;
  /** 是否作为浮层显示（带遮罩与底部圆角） */
  @Prop embedded: boolean = false;
  /** 选择回调：参数为档位序号 */
  onPick: (index: number) => void = () => {};

  /** 百分比展示：0.25 → 25% */
  private pct(v: number): string {
    return `${Math.round(v * 100)}%`;
  }

  /** 金额按万展示：1000000 → 100 万、500000 → 50 万 */
  private wan(v: number): string {
    const w: number = v / 10000;
    return w % 1 === 0 ? `${w} 万` : `${w.toFixed(1)} 万`;
  }

  /** 节奏用人话描述：每秒走几天 */
  private speedText(ms: number): string {
    const days: number = 1000 / ms;
    return days >= 1 ? `每秒 ${days.toFixed(1)} 天` : `每 ${(ms / 1000).toFixed(1)} 秒一天`;
  }

  /** 当前档位配置 */
  private cur(): DifficultyConfig {
    return DIFFICULTIES[this.selected];
  }

  /** 参数行：左标签右数值 */
  @Builder
  ParamRow(label: string, value: string, tone: string) {
    Row() {
      Text(label)
        .fontSize(AppConfig.FS_CAPTION)
        .fontColor(AppConfig.LIGHT_SUB)
      Blank()
      Text(value)
        .fontSize(AppConfig.FS_CAPTION)
        .fontWeight(FontWeight.Medium)
        .fontColor(tone)
    }
    .width('100%')
    .padding({ top: 6, bottom: 6 })
  }

  build() {
    Column() {
      // 三档胶囊
      Row({ space: 8 }) {
        ForEach(DIFFICULTIES, (d: DifficultyConfig, i: number) => {
          Column() {
            Text(d.name)
              .fontSize(AppConfig.FS_BODY)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.selected === i ? '#FFFFFF' : AppConfig.LIGHT_TEXT)
            Text(d.tagline)
              .fontSize(10)
              .fontColor(this.selected === i ? 'rgba(255,255,255,0.85)' : AppConfig.GRAY_TERTIARY)
              .margin({ top: 2 })
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .layoutWeight(1)
          .height(52)
          .justifyContent(FlexAlign.Center)
          .borderRadius(AppConfig.RADIUS_MD)
          .border({
            width: 1,
            color: this.selected === i ? AppConfig.COLOR_ACCENT : AppConfig.LIGHT_LINE
          })
          .backgroundColor(this.selected === i ? AppConfig.COLOR_ACCENT : AppConfig.LIGHT_CARD)
          .onClick(() => {
            this.onPick(i);
          })
        }, (d: DifficultyConfig) => d.id)
      }
      .width('100%')

      // 参数明细：跟着选中档位实时换
      Column() {
        this.ParamRow('行情节奏', this.speedText(this.cur().tickMs), AppConfig.LIGHT_TEXT)
        Divider().color(AppConfig.LIGHT_LINE)
        this.ParamRow('初始本金', this.wan(this.cur().initCash), AppConfig.LIGHT_TEXT)
        Divider().color(AppConfig.LIGHT_LINE)
        this.ParamRow('杠杆上限', `${this.cur().maxLeverage}×`, AppConfig.LIGHT_ACCENT)
        Divider().color(AppConfig.LIGHT_LINE)
        this.ParamRow('强平线', `净资产跌破 ${this.pct(this.cur().liquidateRatio)}`, AppConfig.COLOR_UP)
        Divider().color(AppConfig.LIGHT_LINE)
        this.ParamRow('融资年化', this.pct(this.cur().annualRate), AppConfig.DEBT)
      }
      .width('100%')
      .padding({ left: 12, right: 12, top: 2, bottom: 2 })
      .margin({ top: 12 })
      .backgroundColor(AppConfig.FILL)
      .borderRadius(AppConfig.RADIUS_MD)

      // 一句说明：讲清这一档到底难在哪
      Text(this.selected === 0
        ? '行情一秒走不到一天，够你看清 K 线再决定；强平线低，亏得慢。'
        : (this.selected === 1
          ? '一秒一个多交易日，本金减半，容错空间被压缩。'
          : '一秒走两天，来不及算仓位；强平线 40%，反向 1% 就可能被扫出场。'))
        .fontSize(AppConfig.FS_CAPTION)
        .fontColor(AppConfig.LIGHT_SUB)
        .lineHeight(17)
        .width('100%')
        .margin({ top: 10 })
    }
    .width('100%')
  }
}
