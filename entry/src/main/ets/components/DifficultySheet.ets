import { AppConfig } from '../config/AppConfig';
import { DIFFICULTIES, DifficultyConfig } from '../models/Difficulty';

/**
 * 开局前的难度选择弹层。
 *
 * 交互：点「三档胶囊」选中，下方实时跟着换成本档的具体参数预览，
 * 让玩家在**按下开始之前**就看清 5 个关键差异（节奏 / 本金 / 杠杆 / 强平 / 利息），
 * 而不是进去之后才发现「怎么这么快」。
 *
 * 不用 Tabs / 弹窗组件，纯 Stack 浮层实现 —— 与项目里其它弹层保持一致，
 * 预览器里也能正常点。
 */
@Component
export struct DifficultySheet {
  /** 剧本名（标题里带上，让玩家知道在给哪个剧本选难度） */
  @Prop scenarioName: string = '';
  /** 取消 */
  onCancel: () => void = () => {};
  /** 确认：回传档位序号（0/1/2） */
  onConfirm: (index: number) => void = () => {};

  /** 当前选中的档位，默认标准档 */
  @State selected: number = 1;

  /** 百分比展示：0.25 → 25% */
  private pct(v: number): string {
    return `${Math.round(v * 100)}%`;
  }

  /** 金额按万展示：1000000 → 100 万、500000 → 50 万、200000 → 20 万 */
  private wan(v: number): string {
    const w: number = v / 10000;
    // 不用 Number.isInteger：ArkTS 严格模式下对全局对象方法支持不稳，
    // 用取余判断整数更保险
    return w % 1 === 0 ? `${w} 万` : `${w.toFixed(1)} 万`;
  }

  /** 节奏用人话描述：一秒走几天 */
  private speedText(ms: number): string {
    const days: number = 1000 / ms;
    return days >= 1 ? `每秒 ${days.toFixed(1)} 天` : `每 ${(ms / 1000).toFixed(1)} 秒一天`;
  }

  /** 当前档位配置 */
  private cur(): DifficultyConfig {
    return DIFFICULTIES[this.selected];
  }

  /** 参数预览行：一行一个指标，左标签右数值 */
  @Builder
  ParamRow(label: string, value: string, tone: string) {
    Row() {
      Text(label)
        .fontSize(AppConfig.FS_BODY)
        .fontColor(AppConfig.LIGHT_SUB)
      Blank()
      Text(value)
        .fontSize(AppConfig.FS_BODY)
        .fontWeight(FontWeight.Medium)
        .fontColor(tone)
    }
    .width('100%')
    .padding({ top: 7, bottom: 7 })
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      // 半透明遮罩：点击空白处取消
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('rgba(16,24,40,0.42)')
        .onClick(() => {
          this.onCancel();
        })

      // 底部弹层
      Column() {
        // 拖拽提示条
        Column()
          .width(36)
          .height(4)
          .borderRadius(2)
          .backgroundColor(AppConfig.LINE)
          .margin({ top: 8, bottom: 12 })

        Text('选择难度')
          .fontSize(AppConfig.FS_NUM)
          .fontWeight(FontWeight.Bold)
          .fontColor(AppConfig.LIGHT_TEXT)
        Text(this.scenarioName)
          .fontSize(AppConfig.FS_CAPTION)
          .fontColor(AppConfig.LIGHT_SUB)
          .margin({ top: 4 })

        // 三档胶囊
        Row({ space: 8 }) {
          ForEach(DIFFICULTIES, (d: DifficultyConfig, i: number) => {
            Column() {
              Text(d.name)
                .fontSize(AppConfig.FS_TITLE)
                .fontWeight(FontWeight.Bold)
                .fontColor(this.selected === i ? '#FFFFFF' : AppConfig.LIGHT_TEXT)
              Text(d.tagline)
                .fontSize(10)
                .fontColor(this.selected === i ? 'rgba(255,255,255,0.85)' : AppConfig.GRAY_TERTIARY)
                .margin({ top: 3 })
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            .layoutWeight(1)
            .height(58)
            .justifyContent(FlexAlign.Center)
            .borderRadius(AppConfig.RADIUS_MD)
            .border({
              width: 1,
              color: this.selected === i ? AppConfig.COLOR_ACCENT : AppConfig.LIGHT_LINE
            })
            .backgroundColor(this.selected === i ? AppConfig.COLOR_ACCENT : AppConfig.LIGHT_CARD)
            .onClick(() => {
              this.selected = i;
            })
          }, (d: DifficultyConfig) => d.id)
        }
        .width('100%')
        .margin({ top: 16 })

        // 参数预览卡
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
        .padding({ left: 14, right: 14, top: 4, bottom: 4 })
        .margin({ top: 14 })
        .backgroundColor(AppConfig.FILL)
        .borderRadius(AppConfig.RADIUS_MD)

        // 一句提示：讲清这一档到底「难在哪」，避免只看到数字变小
        Text(this.selected === 0
          ? '行情一秒走不到一天，够你看清 K 线再决定；强平线低，亏得慢。'
          : (this.selected === 1
            ? '标准节奏：一秒一个多交易日，本金减半，容错空间被压缩。'
            : '一秒走两天，来不及算仓位；强平线 40%，反向 1% 就可能被扫出场。'))
          .fontSize(AppConfig.FS_CAPTION)
          .fontColor(AppConfig.LIGHT_SUB)
          .lineHeight(17)
          .width('100%')
          .margin({ top: 12 })

        // 按钮
        Row({ space: 10 }) {
          Button('取消')
            .layoutWeight(1)
            .height(46)
            .fontSize(AppConfig.FS_TITLE)
            .backgroundColor(AppConfig.FILL)
            .fontColor(AppConfig.GRAY_SECONDARY)
            .onClick(() => {
              this.onCancel();
            })
          Button(`以「${this.cur().name}」开始`)
            .layoutWeight(1.7)
            .height(46)
            .fontSize(AppConfig.FS_TITLE)
            .backgroundColor(AppConfig.COLOR_ACCENT)
            .fontColor('#FFFFFF')
            .onClick(() => {
              this.onConfirm(this.selected);
            })
        }
        .width('100%')
        .margin({ top: 18 })
      }
      .width('100%')
      .padding({ left: 20, right: 20, bottom: 28 })
      .backgroundColor(AppConfig.LIGHT_CARD)
      .borderRadius({ topLeft: AppConfig.RADIUS_LG, topRight: AppConfig.RADIUS_LG })
    }
    .width('100%')
    .height('100%')
  }
}
