import { AppConfig } from '../config/AppConfig';
import { DIFFICULTIES, DifficultyConfig } from '../models/Difficulty';

/**
 * 难度选择面板（主页内嵌）。
 *
 * 核心交互：点胶囊立即回调 onPick，不确认就直接生效 ——
 * 难度是「全局偏好」，改完马上能在下方参数明细里看到结果，比多一步确认更直接。
 *
 * 胶囊上**只放档位名**（休闲 / 标准 / 硬核）。原先下面那行 tagline
 * （「慢慢看，慢慢想」「来不及算，只能凭盘感」）在三分之一屏宽里必然被省略号截断，
 * 而且参数表已经把这一档的实际差异全列出来了，重复且占地方，故移除。
 * tagline 字段仍保留在 DIFFICULTIES 表里，供别处（如结算页）使用。
 *
 * ===== ArkTS 状态刷新规则（这里踩过坑，必须记住）=====
 * `@Builder` 方法收到的是**值拷贝**，不是响应式绑定。父组件的 @State 变了，
 * builder 里那几行**不会**跟着重绘。
 * 症状：三档胶囊高亮、底部说明句都正确切换了，唯独中间那张参数表纹丝不动，
 *       看起来像「三档参数写得一模一样」。
 *
 * 结论：任何需要随状态更新的数值文案，都不能通过 @Builder 的参数传入，
 *       必须在 build() 里**内联成表达式**（`this.pct(this.cur())` 这类直接写在属性里），
 *       让它落在真正的属性赋值位置，才会被纳入依赖收集。
 *       真要复用结构，就传**已经格式化好的字符串**也救不回来 —— 值拷贝那一步就已经定格了。
 */
@Component
export struct DifficultyPanel {
  /** 当前选中档位（由父组件传入并持有，便于双向同步） */
  @Prop selected: number = 1;
  /** 选择回调：参数为档位序号 */
  onPick: (index: number) => void = () => {};

  /**
   * 面板内部独立维护一份选中值。
   * 只依赖 @Prop selected 时，父组件若没把新值回传（或回传时机晚一拍），
   * 面板会停在旧档位。内部先自更新，再通知父组件，两头都不会滞后。
   */
  @State local: number = 1;

  aboutToAppear(): void {
    this.local = this.selected;
  }

  /** @Prop 从外部被改动时的同步入口（App 恢复存档等场景） */
  onDidBuild(): void {
    if (this.local !== this.selected) {
      this.local = this.selected;
    }
  }

  /** 百分比展示：0.25 → 25% */
  pct(v: number): string {
    return `${Math.round(v * 100)}%`;
  }

  /** 金额按万展示：1000000 → 100 万、500000 → 50 万 */
  wan(v: number): string {
    const w: number = v / 10000;
    return w % 1 === 0 ? `${w} 万` : `${w.toFixed(1)} 万`;
  }

  /** 节奏用人话描述：每秒走几天 */
  speedText(ms: number): string {
    const days: number = 1000 / ms;
    return days >= 1 ? `每秒 ${days.toFixed(1)} 天` : `每 ${(ms / 1000).toFixed(1)} 秒一天`;
  }

  /** 当前档位配置（读 local，不读 @Prop，保证和胶囊高亮永远一致） */
  cur(): DifficultyConfig {
    return DIFFICULTIES[this.local];
  }

  pick(index: number): void {
    this.local = index;
    this.onPick(index);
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
              .fontColor(this.local === i ? '#FFFFFF' : AppConfig.LIGHT_TEXT)
          }
          .layoutWeight(1)
          .height(44)
          .justifyContent(FlexAlign.Center)
          .borderRadius(AppConfig.RADIUS_MD)
          .border({
            width: this.local === i ? 0 : 1,
            color: AppConfig.LIGHT_LINE
          })
          .backgroundColor(this.local === i ? AppConfig.COLOR_ACCENT : AppConfig.LIGHT_CARD)
          .onClick(() => {
            this.pick(i);
          })
        }, (d: DifficultyConfig) => d.id)
      }
      .width('100%')

      // 参数明细：全部内联取值，不走 @Builder（@Builder 参数是值拷贝，不会随状态刷新）
      Column() {
        Row() {
          Text('行情节奏').fontSize(AppConfig.FS_CAPTION).fontColor(AppConfig.LIGHT_SUB)
          Blank()
          Text(this.speedText(this.cur().tickMs))
            .fontSize(AppConfig.FS_CAPTION).fontWeight(FontWeight.Medium)
            .fontColor(AppConfig.LIGHT_TEXT)
        }
        .width('100%').height(30)

        Divider().color(AppConfig.LIGHT_LINE)

        Row() {
          Text('初始本金').fontSize(AppConfig.FS_CAPTION).fontColor(AppConfig.LIGHT_SUB)
          Blank()
          // 本金按剧本起点价 × 手数算：1929 道指 381 点只要 38 万，
          // 2020 疫情 29551 点要 886 万，固定写「100 万」进局就对不上
          Text(`约 ${this.cur().initLots} 手`)
            .fontSize(AppConfig.FS_CAPTION).fontWeight(FontWeight.Medium)
            .fontColor(AppConfig.LIGHT_TEXT)
        }
        .width('100%').height(30)

        Divider().color(AppConfig.LIGHT_LINE)

        Row() {
          Text('杠杆上限').fontSize(AppConfig.FS_CAPTION).fontColor(AppConfig.LIGHT_SUB)
          Blank()
          Text(`${this.cur().maxLeverage}×`)
            .fontSize(AppConfig.FS_CAPTION).fontWeight(FontWeight.Medium)
            .fontColor(AppConfig.LIGHT_ACCENT)
        }
        .width('100%').height(30)

        Divider().color(AppConfig.LIGHT_LINE)

        Row() {
          Text('强平线').fontSize(AppConfig.FS_CAPTION).fontColor(AppConfig.LIGHT_SUB)
          Blank()
          Text(`净资产跌破 ${this.pct(this.cur().liquidateRatio)}`)
            .fontSize(AppConfig.FS_CAPTION).fontWeight(FontWeight.Medium)
            .fontColor(AppConfig.COLOR_UP)
        }
        .width('100%').height(30)

        Divider().color(AppConfig.LIGHT_LINE)

        Row() {
          Text('融资年化').fontSize(AppConfig.FS_CAPTION).fontColor(AppConfig.LIGHT_SUB)
          Blank()
          Text(this.pct(this.cur().annualRate))
            .fontSize(AppConfig.FS_CAPTION).fontWeight(FontWeight.Medium)
            .fontColor(AppConfig.DEBT)
        }
        .width('100%').height(30)

        Divider().color(AppConfig.LIGHT_LINE)

        // 借款开关：困难档这一行会变成红色的「禁止」，是这一档最直观的区别之一
        Row() {
          Text('周转借款').fontSize(AppConfig.FS_CAPTION).fontColor(AppConfig.LIGHT_SUB)
          Blank()
          Text(this.cur().loanAllowed ? `可借本金的 ${this.cur().maxLoanMultiple} 倍` : '禁止')
            .fontSize(AppConfig.FS_CAPTION).fontWeight(FontWeight.Medium)
            .fontColor(this.cur().loanAllowed ? AppConfig.LIGHT_TEXT : AppConfig.COLOR_UP)
        }
        .width('100%').height(30)
      }
      .width('100%')
      .padding({ left: 12, right: 12, top: 2, bottom: 2 })
      .margin({ top: 12 })
      .backgroundColor(AppConfig.FILL)
      .borderRadius(AppConfig.RADIUS_MD)
    }
    .width('100%')
  }
}
