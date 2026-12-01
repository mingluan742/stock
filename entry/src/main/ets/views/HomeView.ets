import { AppConfig } from '../config/AppConfig';
import { AppContext } from '../core/AppContext';
import { SaveService, SaveSnapshot } from '../core/SaveService';
import { DifficultyPanel } from '../components/DifficultyPanel';
import { DIFFICULTIES } from '../models/Difficulty';
import { DifficultyService } from '../services/DifficultyService';
import { RecordService } from '../services/RecordService';

/**
 * 主界面（明亮主题）：
 * - 难度设置：全局统一，改一次三个模拟一起生效
 * - 历史剧本 → 剧本列表页（History）
 * - 随机模拟 → 直接生成一局陌生行情
 * - 汇率走势 → 现实汇率 + 模拟交易
 *
 * 版式约定（v4.5 重排）：
 * 1. 整页放进 Scroll —— 小屏 / 大字号下不会再被挤到出框，也不会压扁卡片
 * 2. 卡片内的标题与说明留 8vp 呼吸位，说明字号用正文（13）而不是脚注（11），
 *    避免 22vp 大标题下面贴一行小字造成的紧缩感
 * 3. 卡片内边距 22、卡片间距 16、分组间距 26，靠间距而不是靠描边区分层级
 */
@Component
export struct HomeView {
  /** 进入历史剧本列表 */
  onGoHistory: () => void = () => {};
  /** 进入随机模拟 */
  onGoRandom: () => void = () => {};
  /** 继续未完成的存档 */
  onResume: () => void = () => {};
  /** 进入成就页 */
  onGoAchievement: () => void = () => {};
  /** 进入战绩页 */
  onGoRecord: () => void = () => {};
  /** 重看新手教程 */
  onGoTutorial: () => void = () => {};
  /** 模型设置 */
  onGoSettings: () => void = () => {};
  /** 汇率走势 */
  onGoRate: () => void = () => {};
  /** 帮助页（规则对照 + 机制说明） */
  onGoHelp: () => void = () => {};

  @State hasResume: boolean = false;
  @State resumeTitle: string = '';
  @State resumeInfo: string = '';
  @State achText: string = '';
  /** 战绩摘要，如「最近 6 · 收藏 2」 */
  @State recordText: string = '';
  /** 当前选中的难度档位（0 休闲 / 1 标准 / 2 硬核） */
  @State difficultyIndex: number = 1;
  /** 难度面板是否展开 */
  @State difficultyExpanded: boolean = false;

  aboutToAppear(): void {
    const host = this.getUIContext().getHostContext();
    if (host !== undefined) {
      AppContext.init(host.resourceManager);
    }
    // 从持久化恢复上次选的档位（这三个模拟共用）
    DifficultyService.load();
    this.difficultyIndex = DifficultyService.getIndex();
    this.loadResumeInfo();
    const svc = AppContext.getAchievements();
    this.achText = `${svc.unlockedCount} / ${svc.totalCount}`;
    const rec: RecordService = AppContext.getRecords();
    const rc: number = rec.recentCount;
    const pc: number = rec.pinnedCount;
    this.recordText = rc + pc === 0 ? '暂无战绩' : `最近 ${rc} · 收藏 ${pc}`;
  }

  /** 选择难度：立即写入全局 + 持久化，三个模拟下次进入都按这一档 */
  pickDifficulty(index: number): void {
    this.difficultyIndex = index;
    DifficultyService.setIndex(index);
  }

  /** 难度标签配色：休闲绿 / 标准金 / 硬核红 */
  difficultyColor(): string {
    if (this.difficultyIndex === 0) {
      return AppConfig.DOWN_TEXT;
    }
    if (this.difficultyIndex === 2) {
      return AppConfig.UP_TEXT;
    }
    return AppConfig.LIGHT_ACCENT;
  }

  difficultyBg(): string {
    if (this.difficultyIndex === 0) {
      return AppConfig.DOWN_BG;
    }
    if (this.difficultyIndex === 2) {
      return AppConfig.UP_BG;
    }
    return AppConfig.LIGHT_GOLD_BG;
  }

  /**
   * 难度卡片里那句「共用」说明。
   * 本金不再是一个固定数：剧本点位不同，同样「几手」对应的钱差几十倍，
   * 所以这里只说手数，具体金额进局后按起点价算。
   */
  sharedHint(): string {
    const lots: number = DIFFICULTIES[this.difficultyIndex].initLots;
    return `历史剧本 · 随机模拟共用这一档，本金按剧本起点价给 ${lots} 手`;
  }

  /** 读取存档摘要（主界面每次重新显示都会刷新） */
  loadResumeInfo(): void {
    const snap: SaveSnapshot | null = SaveService.load();
    if (snap === null) {
      this.hasResume = false;
      return;
    }
    /*
     * 「存档是否还能继续」不能只用 cursor 判断。
     *
     * 随机盘是活市场（无限延续）：它永远停在最后一根 K 线上，
     * cursor === totalDays - 1 是常态而不是「已打完」。
     * 套用历史剧本的判定，随机盘的存档会永远被当成已结束，
     * 「继续上一局」再也不出现 —— 存档写了却点不到。
     * 随机盘只要存档还在（结束时 SaveService.clear 会清掉）就该显示。
     */
    if (snap.mode !== 'random' && snap.cursor >= snap.totalDays - 1) {
      this.hasResume = false;
      return;
    }
    this.hasResume = true;
    this.resumeTitle = snap.scenarioName;
    this.resumeInfo = snap.mode === 'random'
      ? `第 ${snap.cursor + 1} 个交易日 · 无限延续`
      : `第 ${snap.cursor + 1} / ${snap.totalDays} 交易日`;
  }

  goHistory(): void {
    this.onGoHistory();
  }

  goRandom(): void {
    this.onGoRandom();
  }

  resumeGame(): void {
    this.onResume();
  }

  build() {
    Scroll() {
      Column() {
        // ===== 品牌区 =====
        Column() {
          Text(AppConfig.APP_NAME)
            .fontSize(AppConfig.FS_DISPLAY)
            .fontWeight(FontWeight.Bold)
            .fontColor(AppConfig.LIGHT_TEXT)
            .lineHeight(42)
          Text('在历史的风浪里，练习你的判断')
            .fontSize(AppConfig.FS_BODY)
            .fontColor(AppConfig.LIGHT_SUB)
            .lineHeight(20)
            .margin({ top: 10 })
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .margin({ top: 34, bottom: 28 })

        // 继续上一局（存在未完成存档时显示）
        if (this.hasResume) {
          Column() {
            Row() {
              Column() {
                Text('继续上一局')
                  .fontSize(AppConfig.FS_BODY)
                  .fontColor(AppConfig.LIGHT_ACCENT)
                  .lineHeight(20)
                Text(`${this.resumeTitle} · ${this.resumeInfo}`)
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(AppConfig.LIGHT_SUB)
                  .lineHeight(17)
                  .margin({ top: 6 })
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)
              Text('›')
                .fontSize(AppConfig.FS_NUM)
                .fontColor(AppConfig.COLOR_ACCENT)
            }
            .width('100%')
          }
          .width('100%')
          .padding({ left: 20, right: 18, top: 16, bottom: 16 })
          .margin({ bottom: 16 })
          .backgroundColor(AppConfig.LIGHT_GOLD_BG)
          .borderRadius(AppConfig.RADIUS_MD)
          .border({ width: 1, color: AppConfig.LIGHT_GOLD_LINE })
          .stateStyles({
            pressed: {
              .backgroundColor(AppConfig.PRESS_FILL_GOLD)
            }
          })
          .clickEffect({ level: ClickEffectLevel.LIGHT, scale: AppConfig.PRESS_SCALE_CARD })
          .onClick(() => {
            this.resumeGame();
          })
        }

        // ===== 难度设置（全局，三个模拟共用）=====
        Column() {
          // 标题行：点一下展开/收起
          Row() {
            Text('难度')
              .fontSize(AppConfig.FS_BODY)
              .fontWeight(FontWeight.Medium)
              .fontColor(AppConfig.LIGHT_TEXT)
            // 当前档位标签
            Text(DIFFICULTIES[this.difficultyIndex].name)
              .fontSize(AppConfig.FS_CAPTION)
              .fontColor(this.difficultyColor())
              .backgroundColor(this.difficultyBg())
              .borderRadius(AppConfig.RADIUS_SM)
              .padding({ left: 7, right: 7, top: 3, bottom: 3 })
              .margin({ left: 8 })
            Blank()
            Text(this.difficultyExpanded ? '收起' : '调整')
              .fontSize(AppConfig.FS_CAPTION)
              .fontColor(AppConfig.GRAY_TERTIARY)
            Text(this.difficultyExpanded ? '⌃' : '⌄')
              .fontSize(AppConfig.FS_BODY)
              .fontColor(AppConfig.GRAY_TERTIARY)
              .margin({ left: 4 })
          }
        .width('100%')
        .borderRadius(AppConfig.RADIUS_SM)
        .stateStyles({
          pressed: {
            .backgroundColor(AppConfig.PRESS_FILL_FLAT)
          }
        })
        .onClick(() => {
          this.difficultyExpanded = !this.difficultyExpanded;
        })

          if (this.difficultyExpanded) {
            DifficultyPanel({
              selected: this.difficultyIndex,
              onPick: (i: number) => {
                this.pickDifficulty(i);
              }
            })
              .margin({ top: 14 })
              // 面板内部有 @State，档位一变就必须重建，否则会沿用上一次的渲染结果
              .id(`diff-panel-${this.difficultyIndex}`)
          } else {
            Text(this.sharedHint())
              .fontSize(AppConfig.FS_CAPTION)
              .fontColor(AppConfig.LIGHT_SUB)
              .lineHeight(17)
              .width('100%')
              .margin({ top: 9 })
          }
        }
        .width('100%')
        .padding({ left: 20, right: 18, top: 18, bottom: 18 })
        .backgroundColor(AppConfig.LIGHT_CARD)
        .borderRadius(AppConfig.RADIUS_MD)
        .border({ width: 1, color: AppConfig.LIGHT_LINE })

        // 分组说明：把「设置」和「开局入口」分开，避免一整列卡片糊在一起。
        // 上间距刻意给到 40：难度卡是「设置」，下面是「玩法入口」，
        // 两者性质不同，留白要比卡片之间的 16 明显大一截才切得开。
        Text('开始一局')
          .fontSize(AppConfig.FS_CAPTION)
          .fontColor(AppConfig.GRAY_TERTIARY)
          .width('100%')
          .margin({ top: 40, bottom: 14 })

        // 入口 1：历史剧本
        Row() {
          Column() {
            Text('历史经典案例')
              .fontSize(AppConfig.FS_NUM)
              .fontWeight(FontWeight.Medium)
              .fontColor(AppConfig.LIGHT_TEXT)
              .lineHeight(30)
            Text('真实发生过的市场，重来一遍')
              .fontSize(AppConfig.FS_BODY)
              .fontColor(AppConfig.LIGHT_SUB)
              .lineHeight(19)
              .margin({ top: 8 })
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)

          Text('›')
            .fontSize(AppConfig.FS_NUM)
            .fontColor(AppConfig.GRAY_TERTIARY)
            .margin({ left: 12 })
        }
        .width('100%')
        .padding({ left: 22, right: 18, top: 22, bottom: 22 })
        .backgroundColor(AppConfig.LIGHT_CARD)
        .borderRadius(AppConfig.RADIUS_LG)
        .shadow({ radius: 16, color: 'rgba(16,24,40,0.06)', offsetX: 0, offsetY: 4 })
        .stateStyles({
          pressed: {
            .backgroundColor(AppConfig.PRESS_FILL_CARD)
          }
        })
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: AppConfig.PRESS_SCALE_CARD })
        .onClick(() => {
          this.goHistory();
        })

        // 入口 2：随机模拟
        Row() {
          Column() {
            Text('随机模拟股市')
              .fontSize(AppConfig.FS_NUM)
              .fontWeight(FontWeight.Medium)
              .fontColor(AppConfig.LIGHT_TEXT)
              .lineHeight(30)
            Text('算法即时生成一段未知行情')
              .fontSize(AppConfig.FS_BODY)
              .fontColor(AppConfig.LIGHT_SUB)
              .lineHeight(19)
              .margin({ top: 8 })
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)

          Text('›')
            .fontSize(AppConfig.FS_NUM)
            .fontColor(AppConfig.COLOR_ACCENT)
            .margin({ left: 12 })
        }
        .width('100%')
        .padding({ left: 22, right: 18, top: 22, bottom: 22 })
        .margin({ top: 16 })
        .backgroundColor(AppConfig.LIGHT_GOLD_BG)
        .borderRadius(AppConfig.RADIUS_LG)
        .border({ width: 1, color: AppConfig.LIGHT_GOLD_LINE })
        .stateStyles({
          pressed: {
            .backgroundColor(AppConfig.PRESS_FILL_GOLD)
          }
        })
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: AppConfig.PRESS_SCALE_CARD })
        .onClick(() => {
          this.goRandom();
        })

        // 入口 3：汇率走势（与上面两张主卡同规格）
        Row() {
          Column() {
            Text('汇率走势')
              .fontSize(AppConfig.FS_NUM)
              .fontWeight(FontWeight.Medium)
              .fontColor(AppConfig.LIGHT_TEXT)
              .lineHeight(30)
            Text('欧洲央行现实汇率')
              .fontSize(AppConfig.FS_BODY)
              .fontColor(AppConfig.LIGHT_SUB)
              .lineHeight(19)
              .margin({ top: 8 })
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)

          Text('›')
            .fontSize(AppConfig.FS_NUM)
            .fontColor(AppConfig.GRAY_TERTIARY)
            .margin({ left: 12 })
        }
        .width('100%')
        .padding({ left: 22, right: 18, top: 22, bottom: 22 })
        .margin({ top: 16 })
        .backgroundColor(AppConfig.LIGHT_CARD)
        .borderRadius(AppConfig.RADIUS_LG)
        .shadow({ radius: 16, color: 'rgba(16,24,40,0.06)', offsetX: 0, offsetY: 4 })
        .stateStyles({
          pressed: {
            .backgroundColor(AppConfig.PRESS_FILL_CARD)
          }
        })
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: AppConfig.PRESS_SCALE_CARD })
        .onClick(() => {
          this.onGoRate();
        })

        // ===== 我的记录（细条，与上面的开局入口分组）=====
        Text('我的记录')
          .fontSize(AppConfig.FS_CAPTION)
          .fontColor(AppConfig.GRAY_TERTIARY)
          .width('100%')
          .margin({ top: 26, bottom: 10 })

        // 入口 4：成就
        Row() {
          Text('★')
            .fontSize(AppConfig.FS_TITLE)
            .fontColor(AppConfig.LIGHT_ACCENT)
          Text('成就')
            .fontSize(AppConfig.FS_BODY)
            .fontColor(AppConfig.LIGHT_TEXT)
            .margin({ left: 9 })
          Blank()
          Text(this.achText)
            .fontSize(AppConfig.FS_CAPTION)
            .fontColor(AppConfig.LIGHT_SUB)
          Text('›')
            .fontSize(AppConfig.FS_NUM)
            .fontColor(AppConfig.GRAY_TERTIARY)
            .margin({ left: 8 })
        }
        .width('100%')
        .height(56)
        .padding({ left: 20, right: 16 })
        .backgroundColor(AppConfig.LIGHT_CARD)
        .borderRadius(AppConfig.RADIUS_MD)
        .stateStyles({
          pressed: {
            .backgroundColor(AppConfig.PRESS_FILL_CARD)
          }
        })
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: AppConfig.PRESS_SCALE_ROW })
        .onClick(() => {
          this.onGoAchievement();
        })

        // 入口 5：战绩
        Row() {
          Text('≡')
            .fontSize(AppConfig.FS_TITLE)
            .fontColor(AppConfig.LIGHT_ACCENT)
          Text('战绩')
            .fontSize(AppConfig.FS_BODY)
            .fontColor(AppConfig.LIGHT_TEXT)
            .margin({ left: 9 })
          Blank()
          Text(this.recordText)
            .fontSize(AppConfig.FS_CAPTION)
            .fontColor(AppConfig.LIGHT_SUB)
          Text('›')
            .fontSize(AppConfig.FS_NUM)
            .fontColor(AppConfig.GRAY_TERTIARY)
            .margin({ left: 8 })
        }
        .width('100%')
        .height(56)
        .padding({ left: 20, right: 16 })
        .margin({ top: 12 })
        .backgroundColor(AppConfig.LIGHT_CARD)
        .borderRadius(AppConfig.RADIUS_MD)
        .stateStyles({
          pressed: {
            .backgroundColor(AppConfig.PRESS_FILL_CARD)
          }
        })
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: AppConfig.PRESS_SCALE_ROW })
        .onClick(() => {
          this.onGoRecord();
        })

        // ===== 底部链接与声明 =====
        Row({ space: 24 }) {
          Text('新手教程 ›')
            .fontSize(AppConfig.FS_CAPTION)
            .fontColor(AppConfig.GRAY_TERTIARY)
            .padding({ top: 12, bottom: 12 })
            .stateStyles({
              pressed: {
                .fontColor(AppConfig.LIGHT_TEXT)
              }
            })
            .onClick(() => {
              this.onGoTutorial();
            })
          Text('帮助 ›')
            .fontSize(AppConfig.FS_CAPTION)
            .fontColor(AppConfig.GRAY_TERTIARY)
            .padding({ top: 12, bottom: 12 })
            .stateStyles({
              pressed: {
                .fontColor(AppConfig.LIGHT_TEXT)
              }
            })
            .onClick(() => {
              this.onGoHelp();
            })
          Text('模型设置 ›')
            .fontSize(AppConfig.FS_CAPTION)
            .fontColor(AppConfig.GRAY_TERTIARY)
            .padding({ top: 12, bottom: 12 })
            .stateStyles({
              pressed: {
                .fontColor(AppConfig.LIGHT_TEXT)
              }
            })
            .onClick(() => {
              this.onGoSettings();
            })
        }
        .width('100%')
        .justifyContent(FlexAlign.Center)
        .margin({ top: 18 })

        Text('数据为教学演示，非精确历史行情')
          .fontSize(AppConfig.FS_CAPTION)
          .fontColor(AppConfig.GRAY_TERTIARY)
          .textAlign(TextAlign.Center)
          .width('100%')
          .margin({ top: 10, bottom: 26 })
      }
      .width('100%')
      .padding({ left: 24, right: 24 })
    }
    .width('100%')
    .height('100%')
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
    .backgroundColor(AppConfig.LIGHT_BG)
  }
}
