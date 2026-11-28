import { AppConfig } from '../config/AppConfig';
import { AppContext } from '../core/AppContext';
import { RecordSummary, RoundRecord } from '../models/Record';
import { RecordService } from '../services/RecordService';

/**
 * 战绩页（明亮主题）
 *
 * 两条独立容量线的展示：
 * - 收藏战绩：最多 10 条，玩家自己钉住的，不会被新对局挤掉
 * - 最近战绩：最多 10 条，滚动淘汰，第 11 局进来时最老的一局消失
 *
 * 每条显示：难度 · 场景名、收益率（红涨绿跌）、天数 / 笔数 / 回撤，
 * 以及结算时的评价与 AI 点评（有就显示）。
 */
@Component
export struct RecordView {
  onBack: () => void = () => {};

  /** 'all' 全部 / 'pinned' 只看收藏 / 'recent' 只看最近 */
  @State filter: string = 'all';
  @State pinned: RoundRecord[] = [];
  @State recent: RoundRecord[] = [];
  @State pinnedCount: number = 0;
  @State recentCount: number = 0;
  @State bestText: string = '';
  @State worstText: string = '';
  /** 展开查看 AI 点评的记录 id（同时只展开一条） */
  @State expandedId: string = '';
  /** 待确认删除的记录 id（非空即弹确认框，防误触一删就没） */
  @State pendingDeleteId: string = '';

  aboutToAppear(): void {
    this.loadData();
  }

  loadData(): void {
    const svc = AppContext.getRecords();
    this.pinned = svc.pinnedList();
    this.recent = svc.recentList();
    this.pinnedCount = this.pinned.length;
    this.recentCount = this.recent.length;
    const sum: RecordSummary = svc.summary();
    if (this.pinnedCount + this.recentCount === 0) {
      this.bestText = '';
      this.worstText = '';
    } else {
      this.bestText = `${this.pct(sum.bestRate)} · ${sum.bestTitle}`;
      this.worstText = `${this.pct(sum.worstRate)} · ${sum.worstTitle}`;
    }
  }

  /** 百分比文案（带正负号） */
  pct(v: number): string {
    return `${v >= 0 ? '+' : ''}${(v * 100).toFixed(2)}%`;
  }

  /** 收益配色：红涨绿跌（A 股习惯） */
  pctColor(v: number): string {
    return v >= 0 ? AppConfig.UP_TEXT : AppConfig.DOWN_TEXT;
  }

  /** 金额（万为单位，战绩里本金都是万级） */
  wanText(v: number): string {
    const w: number = v / 10000;
    return `${w.toFixed(1)} 万`;
  }

  /** 两位补零（不用 padStart：ArkTS 的 ES2017 lib 支持不完整） */
  private pad2(v: number): string {
    return v < 10 ? `0${v}` : `${v}`;
  }

  /** 结束时间：月-日 时:分 */
  dateText(ts: number): string {
    if (ts <= 0) {
      return '--';
    }
    const d = new Date(ts);
    return `${this.pad2(d.getMonth() + 1)}-${this.pad2(d.getDate())} ${this.pad2(d.getHours())}:${this.pad2(d.getMinutes())}`;
  }

  /** 收藏 / 取消收藏 */
  togglePinId(id: string): void {
    const res: string = AppContext.getRecords().togglePin(id);
    if (res === 'full') {
      this.showTip(`收藏已满 ${RecordService.PINNED_LIMIT} 条，先取消一条再收藏`);
      return;
    }
    if (res === 'unpinned') {
      this.expandedId = '';
    }
    this.loadData();
  }

  /**
   * 删除一条。
   * 不直接删 —— 先弹确认框。战绩是玩家攒下来的东西，
   * 「删除」这个小字放在卡片右下角，手指一滑就容易误触，
   * 误删之后没有任何撤销入口（数据只在本机），所以必须二次确认。
   */
  removeId(id: string): void {
    this.pendingDeleteId = id;
  }

  /** 确认框里点「删除」 */
  confirmDelete(): void {
    const id: string = this.pendingDeleteId;
    this.pendingDeleteId = '';
    if (id === '') {
      return;
    }
    AppContext.getRecords().remove(id);
    if (this.expandedId === id) {
      this.expandedId = '';
    }
    this.loadData();
    this.showTip('已删除这条战绩');
  }

  /** 按 id 取记录（收藏池与最近池各查一遍） */
  private pick(id: string): RoundRecord | null {
    for (const r of this.pinned) {
      if (r.id === id) {
        return r;
      }
    }
    for (const r of this.recent) {
      if (r.id === id) {
        return r;
      }
    }
    return null;
  }

  private isPinnedId(id: string): boolean {
    const r: RoundRecord | null = this.pick(id);
    return r !== null && r.pinned;
  }

  private diffNameOf(id: string): string {
    const r: RoundRecord | null = this.pick(id);
    return r === null ? '' : r.difficultyName;
  }

  private scenarioOf(id: string): string {
    const r: RoundRecord | null = this.pick(id);
    return r === null ? '' : r.scenarioName;
  }

  private bankruptOf(id: string): boolean {
    const r: RoundRecord | null = this.pick(id);
    return r !== null && r.bankrupt;
  }

  private pctOf(id: string): string {
    const r: RoundRecord | null = this.pick(id);
    return r === null ? '--' : this.pct(r.returnRate);
  }

  private pctColorOf(id: string): string {
    const r: RoundRecord | null = this.pick(id);
    return r === null ? AppConfig.LIGHT_SUB : this.pctColor(r.returnRate);
  }

  private initCashOf(id: string): number {
    const r: RoundRecord | null = this.pick(id);
    return r === null ? 0 : r.initCash;
  }

  private dayTextOf(id: string): string {
    const r: RoundRecord | null = this.pick(id);
    return r === null ? '' : `${r.dayIndex + 1} / ${r.totalDays} 天`;
  }

  private tradeTextOf(id: string): string {
    const r: RoundRecord | null = this.pick(id);
    return r === null ? '' : `${r.tradeCount} 笔`;
  }

  private drawdownTextOf(id: string): string {
    const r: RoundRecord | null = this.pick(id);
    return r === null ? '' : `回撤 ${(r.maxDrawdown * 100).toFixed(0)}%`;
  }

  private finishedAtOf(id: string): number {
    const r: RoundRecord | null = this.pick(id);
    return r === null ? 0 : r.finishedAt;
  }

  private verdictOf(id: string): string {
    const r: RoundRecord | null = this.pick(id);
    return r === null ? '' : r.verdict;
  }

  private aiOf(id: string): string {
    const r: RoundRecord | null = this.pick(id);
    return r === null ? '' : r.aiComment;
  }

  showTip(msg: string): void {
    this.getUIContext().getPromptAction().showToast({ message: msg, duration: 2000 });
  }

  build() {
    // Stack 而非 Column：删除确认弹窗要浮在列表之上，不能挤进布局流
    Stack() {
      Column() {
      // 顶栏
      Row() {
        Text('‹')
          .fontSize(AppConfig.FS_DISPLAY)
          .fontColor(AppConfig.GRAY_SECONDARY)
          .width(26)
          .textAlign(TextAlign.Center)
          .onClick(() => {
            this.onBack();
          })
        Text('战绩')
          .fontSize(AppConfig.FS_NUM)
          .fontWeight(FontWeight.Bold)
          .fontColor(AppConfig.LIGHT_TEXT)
          .margin({ left: 4 })
        Blank()
        Text(`收藏 ${this.pinnedCount} / 10`)
          .fontSize(AppConfig.FS_CAPTION)
          .fontColor(AppConfig.LIGHT_ACCENT)
      }
      .width('100%')
      .padding({ left: 16, right: 20, top: 16 })

      // 汇总条
      Row() {
        this.sumCell('最近', `${this.recentCount}`, '局')
        this.sumCell('收藏', `${this.pinnedCount}`, '局')
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 14 })

      if (this.bestText !== '') {
        Column() {
          Row() {
            Text('最高')
              .fontSize(AppConfig.FS_CAPTION)
              .fontColor(AppConfig.LIGHT_SUB)
              .width(28)
            Text(this.bestText)
              .fontSize(AppConfig.FS_CAPTION)
              .fontColor(AppConfig.UP_TEXT)
              .layoutWeight(1)
          }
          .width('100%')
          Row() {
            Text('最低')
              .fontSize(AppConfig.FS_CAPTION)
              .fontColor(AppConfig.LIGHT_SUB)
              .width(28)
            Text(this.worstText)
              .fontSize(AppConfig.FS_CAPTION)
              .fontColor(AppConfig.DOWN_TEXT)
              .layoutWeight(1)
          }
          .width('100%')
          .margin({ top: 4 })
        }
        .width('100%')
        .padding(12)
        .margin({ left: 20, right: 20, top: 10 })
        .backgroundColor(AppConfig.LIGHT_CARD)
        .borderRadius(AppConfig.RADIUS_MD)
        .border({ width: 1, color: AppConfig.LIGHT_LINE })
      }

      // 筛选
      Row({ space: 8 }) {
        this.chip('全部', 'all')
        this.chip('收藏', 'pinned')
        this.chip('最近', 'recent')
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 12, bottom: 4 })

      // 列表
      List({ space: 10 }) {
        if (this.filter === 'all' || this.filter === 'pinned') {
          if (this.pinnedCount > 0) {
            ListItem() {
              this.sectionTitle('收藏战绩')
            }
            ForEach(this.pinned, (r: RoundRecord) => {
              ListItem() {
                this.recordCard(r.id)
              }
            }, (r: RoundRecord) => r.id)
          }
        }

        if (this.filter === 'all' || this.filter === 'recent') {
          if (this.recentCount > 0) {
            ListItem() {
              this.sectionTitle('最近战绩')
            }
            ForEach(this.recent, (r: RoundRecord) => {
              ListItem() {
                this.recordCard(r.id)
              }
            }, (r: RoundRecord) => r.id)
          }
        }

        if (this.pinnedCount + this.recentCount === 0) {
          ListItem() {
            Column() {
              Text('还没有战绩')
                .fontSize(AppConfig.FS_BODY)
                .fontColor(AppConfig.LIGHT_TEXT)
              Text('走完一局（或手动结束）就会记在这里')
                .fontSize(AppConfig.FS_CAPTION)
                .fontColor(AppConfig.GRAY_TERTIARY)
                .margin({ top: 6 })
            }
            .width('100%')
            .padding({ top: 60 })
            .alignItems(HorizontalAlign.Center)
          }
        }
      }
      .layoutWeight(1)
      .width('100%')
      .padding({ left: 20, right: 20, top: 4, bottom: 16 })
      .scrollBar(BarState.Off)

      Text('战绩保存在本机，卸载应用后清空')
        .fontSize(AppConfig.FS_CAPTION)
        .fontColor(AppConfig.GRAY_TERTIARY)
        .margin({ bottom: 24 })
      }
      .width('100%')
      .height('100%')
      .backgroundColor(AppConfig.LIGHT_BG)

      // ===== 删除确认弹窗 =====
      // 战绩只存在本机、删了没法恢复，所以这里必须二次确认。
      if (this.pendingDeleteId !== '') {
        Column() {
          Column() {
            Text('删除这条战绩？')
              .fontSize(AppConfig.FS_TITLE + 2)
              .fontWeight(FontWeight.Bold)
              .fontColor(AppConfig.LIGHT_TEXT)

            Text(`${this.scenarioOf(this.pendingDeleteId)} · ${this.pctOf(this.pendingDeleteId)}`)
              .fontSize(AppConfig.FS_BODY)
              .fontColor(AppConfig.LIGHT_SUB)
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .textAlign(TextAlign.Center)
              .width('100%')
              .margin({ top: 10 })

            Text('删除后无法恢复，这条记录会从收藏与最近里一起消失。')
              .fontSize(AppConfig.FS_CAPTION)
              .fontColor(AppConfig.GRAY_TERTIARY)
              .textAlign(TextAlign.Center)
              .width('100%')
              .margin({ top: 10 })

            Row({ space: 10 }) {
              Button('取消')
                .layoutWeight(1)
                .height(44)
                .fontSize(AppConfig.FS_BODY)
                .backgroundColor(AppConfig.FILL)
                .fontColor(AppConfig.GRAY_SECONDARY)
                .borderRadius(AppConfig.RADIUS_MD)
                .onClick(() => {
                  this.pendingDeleteId = '';
                })

              Button('删除')
                .layoutWeight(1)
                .height(44)
                .fontSize(AppConfig.FS_BODY)
                .fontWeight(FontWeight.Medium)
                .backgroundColor(AppConfig.COLOR_UP)
                .fontColor('#FFFFFF')
                .borderRadius(AppConfig.RADIUS_MD)
                .onClick(() => {
                  this.confirmDelete();
                })
            }
            .width('100%')
            .margin({ top: 20 })
          }
          .width(300)
          .padding(22)
          .backgroundColor(AppConfig.LIGHT_CARD)
          .borderRadius(AppConfig.RADIUS_LG)
          .alignItems(HorizontalAlign.Center)
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .backgroundColor('rgba(20,24,30,0.42)')
        // 点遮罩关闭，不误删
        .onClick(() => {
          this.pendingDeleteId = '';
        })
      }
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  sumCell(label: string, value: string, unit: string) {
    Column() {
      Row() {
        Text(value)
          .fontSize(AppConfig.FS_TITLE)
          .fontWeight(FontWeight.Bold)
          .fontColor(AppConfig.LIGHT_TEXT)
        Text(unit)
          .fontSize(AppConfig.FS_CAPTION)
          .fontColor(AppConfig.LIGHT_SUB)
          .margin({ left: 3 })
      }
      Text(label)
        .fontSize(AppConfig.FS_CAPTION)
        .fontColor(AppConfig.LIGHT_SUB)
        .margin({ top: 2 })
    }
    .layoutWeight(1)
    .alignItems(HorizontalAlign.Start)
  }

  /**
   * 分区标题。
   * 提示文案不在参数里传：@Builder 参数是值拷贝、不参与依赖收集，
   * 传 this.recentCount 拼出来的字符串在条数变化时不会刷新。
   * 统一在内部按 title 现算。
   */
  @Builder
  sectionTitle(title: string) {
    Row() {
      Text(title)
        .fontSize(AppConfig.FS_CAPTION)
        .fontColor(AppConfig.LIGHT_ACCENT)
      Blank()
      Text(title === '收藏战绩' ? '不会被新对局挤掉' : `最多 ${RecordService.RECENT_LIMIT} 局，再玩会挤掉最老的一局`)
        .fontSize(AppConfig.FS_CAPTION)
        .fontColor(AppConfig.GRAY_TERTIARY)
    }
    .width('100%')
    .padding({ top: 8, bottom: 2 })
  }

  @Builder
  chip(label: string, key: string) {
    Text(label)
      .fontSize(AppConfig.FS_CAPTION)
      .fontColor(this.filter === key ? '#FFFFFF' : AppConfig.LIGHT_SUB)
      .backgroundColor(this.filter === key ? AppConfig.COLOR_ACCENT : AppConfig.LIGHT_CARD)
      .border({ width: this.filter === key ? 0 : 1, color: AppConfig.LIGHT_LINE })
      .borderRadius(AppConfig.RADIUS_SM)
      .padding({ left: 14, right: 14, top: 6, bottom: 6 })
      .onClick(() => {
        this.filter = key;
      })
  }

  /**
   * 单条战绩卡。
   *
   * ⚠️ 这里刻意用「返回索引 → 从 @State 数组取值」的方式而不是传对象：
   * @Builder 的参数是值拷贝，不参与依赖收集。收藏/展开状态一变，
   * 传进去的旧对象不会重算，星标和 AI 点评展开按钮都会卡住不动。
   * 改成传下标、在 builder 里现取 this.pinned / this.recent 的值，
   * 才能跟着 @State 一起刷新（本项目在难度面板上踩过同样的坑）。
   */
  @Builder
  recordCard(id: string) {
    Column() {
      // 第一行：星标 + 难度 + 场景名 + 收益
      Row() {
        Text(this.isPinnedId(id) ? '★' : '☆')
          .fontSize(AppConfig.FS_TITLE)
          .fontColor(this.isPinnedId(id) ? AppConfig.COLOR_ACCENT : AppConfig.GRAY_TERTIARY)
          .width(24)
          .onClick(() => {
            this.togglePinId(id);
          })
        Column() {
          Row() {
            Text(this.diffNameOf(id))
              .fontSize(AppConfig.FS_CAPTION)
              .fontColor(AppConfig.LIGHT_ACCENT)
              .backgroundColor(AppConfig.LIGHT_GOLD_BG)
              .borderRadius(AppConfig.RADIUS_SM)
              .padding({ left: 5, right: 5, top: 1, bottom: 1 })
            if (this.bankruptOf(id)) {
              Text('爆仓')
                .fontSize(AppConfig.FS_CAPTION)
                .fontColor(AppConfig.DOWN_TEXT)
                .backgroundColor(AppConfig.DOWN_BG)
                .borderRadius(AppConfig.RADIUS_SM)
                .padding({ left: 5, right: 5, top: 1, bottom: 1 })
                .margin({ left: 5 })
            }
            Blank()
          }
          .width('100%')
          Text(this.scenarioOf(id))
            .fontSize(AppConfig.FS_BODY)
            .fontWeight(FontWeight.Medium)
            .fontColor(AppConfig.LIGHT_TEXT)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .margin({ top: 3 })
            .width('100%')
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        Column() {
          Text(this.pctOf(id))
            .fontSize(AppConfig.FS_TITLE)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.pctColorOf(id))
          Text(this.wanText(this.initCashOf(id)))
            .fontSize(AppConfig.FS_CAPTION)
            .fontColor(AppConfig.GRAY_TERTIARY)
            .margin({ top: 2 })
        }
        .alignItems(HorizontalAlign.End)
      }
      .width('100%')
      .alignItems(VerticalAlign.Top)

      // 第二行：过程指标
      Row() {
        Text(this.dayTextOf(id))
          .fontSize(AppConfig.FS_CAPTION)
          .fontColor(AppConfig.LIGHT_SUB)
        Text('·').fontSize(AppConfig.FS_CAPTION).fontColor(AppConfig.LIGHT_LINE).margin({ left: 6, right: 6 })
        Text(this.tradeTextOf(id))
          .fontSize(AppConfig.FS_CAPTION)
          .fontColor(AppConfig.LIGHT_SUB)
        Text('·').fontSize(AppConfig.FS_CAPTION).fontColor(AppConfig.LIGHT_LINE).margin({ left: 6, right: 6 })
        Text(this.drawdownTextOf(id))
          .fontSize(AppConfig.FS_CAPTION)
          .fontColor(AppConfig.LIGHT_SUB)
        Blank()
        Text(this.dateText(this.finishedAtOf(id)))
          .fontSize(AppConfig.FS_CAPTION)
          .fontColor(AppConfig.GRAY_TERTIARY)
      }
      .width('100%')
      .margin({ top: 8 })

      // 评价（结算页那句结构化点评）
      if (this.verdictOf(id) !== '') {
        Text(this.verdictOf(id))
          .fontSize(AppConfig.FS_CAPTION)
          .fontColor(AppConfig.GRAY_TERTIARY)
          .lineHeight(16)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
          .margin({ top: 6 })
      }

      // AI 点评
      if (this.aiOf(id) !== '') {
        if (this.expandedId === id) {
          Text(this.aiOf(id))
            .fontSize(AppConfig.FS_CAPTION)
            .fontColor(AppConfig.GRAY_TERTIARY)
            .lineHeight(18)
            .width('100%')
            .padding(10)
            .margin({ top: 8 })
            .backgroundColor(AppConfig.FILL)
            .borderRadius(AppConfig.RADIUS_SM)
        }
        Text(this.expandedId === id ? '收起 AI 点评 ⌃' : '查看 AI 点评 ⌄')
          .fontSize(AppConfig.FS_CAPTION)
          .fontColor(AppConfig.LIGHT_ACCENT)
          .margin({ top: 6 })
          .onClick(() => {
            this.expandedId = this.expandedId === id ? '' : id;
          })
      }

      // 底部操作：删除
      Row() {
        Blank()
        Text('删除')
          .fontSize(AppConfig.FS_CAPTION)
          .fontColor(AppConfig.GRAY_TERTIARY)
          .onClick(() => {
            this.removeId(id);
          })
      }
      .width('100%')
      .margin({ top: 6 })
    }
    .width('100%')
    .padding(12)
    .backgroundColor(AppConfig.LIGHT_CARD)
    .borderRadius(AppConfig.RADIUS_MD)
    .border({ width: 1, color: this.isPinnedId(id) ? AppConfig.LIGHT_GOLD_LINE : AppConfig.LIGHT_LINE })
    .alignItems(HorizontalAlign.Start)
  }
}
