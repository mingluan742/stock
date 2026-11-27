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
   * 刻意写上了汇率这一档的本金：玩家改完难度能立刻对上数字，
   * 不用先点进汇率页才发现本金变了。
   */
  sharedHint(): string {
    const cash: number = DIFFICULTIES[this.difficultyIndex].initCash;
    const wan: number = cash / 10000;
    const cashText: string = wan % 1 === 0 ? `${wan} 万` : `${wan.toFixed(1)} 万`;
    return `历史剧本 · 随机模拟 · 汇率走势共用这一档，本金 ${cashText}`;
  }

  /** 读取存档摘要（主界面每次重新显示都会刷新） */
  loadResumeInfo(): void {
    const snap: SaveSnapshot | null = SaveService.load();
    if (snap === null || snap.cursor >= snap.totalDays - 1) {
      this.hasResume = false;
      return;
    }
    this.hasResume = true;
    this.resumeTitle = snap.scenarioName;
    this.resumeInfo = `第 ${snap.cursor + 1} / ${snap.totalDays} 交易日`;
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
    Column() {
      // 品牌区
      Column() {
        Text(AppConfig.APP_NAME)
          .fontSize(AppConfig.FS_DISPLAY)
          .fontWeight(FontWeight.Bold)
          .fontColor(AppConfig.LIGHT_TEXT)
        Text('在历史的风浪里，练习你的判断')
          .fontSize(AppConfig.FS_BODY)
          .fontColor(AppConfig.LIGHT_SUB)
          .margin({ top: 10 })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .margin({ top: 40 })

      // 继续上一局（存在未完成存档时显示）
      if (this.hasResume) {
        Column() {
          Row() {
            Column() {
              Text('继续上一局')
                .fontSize(AppConfig.FS_BODY)
                .fontColor(AppConfig.LIGHT_ACCENT)
              Text(`${this.resumeTitle} · ${this.resumeInfo}`)
                .fontSize(AppConfig.FS_CAPTION)
                .fontColor(AppConfig.LIGHT_SUB)
                .margin({ top: 4 })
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
        .padding(14)
        .margin({ top: 24 })
        .backgroundColor(AppConfig.LIGHT_GOLD_BG)
        .borderRadius(AppConfig.RADIUS_MD)
        .border({ width: 1, color: AppConfig.LIGHT_GOLD_LINE })
        .onClick(() => {
          this.resumeGame();
        })
      }

      Blank()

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
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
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
            .margin({ top: 12 })
            // 面板内部有 @State，档位一变就必须重建，否则会沿用上一次的渲染结果
            .id(`diff-panel-${this.difficultyIndex}`)
        } else {
          Text(this.sharedHint())
            .fontSize(AppConfig.FS_CAPTION)
            .fontColor(AppConfig.LIGHT_SUB)
            .width('100%')
            .margin({ top: 6 })
        }
      }
      .width('100%')
      .padding(16)
      .margin({ top: 14 })
      .backgroundColor(AppConfig.LIGHT_CARD)
      .borderRadius(AppConfig.RADIUS_MD)
      .border({ width: 1, color: AppConfig.LIGHT_LINE })

      // 入口 1：历史剧本
      Row() {
        Column() {
          Text('历史经典案例')
            .fontSize(AppConfig.FS_NUM)
            .fontWeight(FontWeight.Medium)
            .fontColor(AppConfig.LIGHT_TEXT)
          Text('真实发生过的市场，重来一遍')
            .fontSize(AppConfig.FS_CAPTION)
            .fontColor(AppConfig.LIGHT_SUB)
            .margin({ top: 6 })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Text('›')
          .fontSize(AppConfig.FS_NUM)
          .fontColor(AppConfig.GRAY_TERTIARY)
      }
      .width('100%')
      .padding(20)
      .backgroundColor(AppConfig.LIGHT_CARD)
      .borderRadius(AppConfig.RADIUS_LG)
      .shadow({ radius: 16, color: 'rgba(16,24,40,0.06)', offsetX: 0, offsetY: 4 })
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
          Text('算法即时生成一段未知行情')
            .fontSize(AppConfig.FS_CAPTION)
            .fontColor(AppConfig.GRAY_SECONDARY)
            .margin({ top: 6 })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Text('›')
          .fontSize(AppConfig.FS_NUM)
          .fontColor(AppConfig.COLOR_ACCENT)
      }
      .width('100%')
      .padding(20)
      .margin({ top: 14 })
      .backgroundColor(AppConfig.LIGHT_GOLD_BG)
      .borderRadius(AppConfig.RADIUS_LG)
      .border({ width: 1, color: AppConfig.LIGHT_GOLD_LINE })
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
          Text('欧洲央行现实汇率')
            .fontSize(AppConfig.FS_CAPTION)
            .fontColor(AppConfig.LIGHT_SUB)
            .margin({ top: 6 })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Text('›')
          .fontSize(AppConfig.FS_NUM)
          .fontColor(AppConfig.GRAY_TERTIARY)
      }
      .width('100%')
      .padding(20)
      .margin({ top: 14 })
      .backgroundColor(AppConfig.LIGHT_CARD)
      .borderRadius(AppConfig.RADIUS_LG)
      .shadow({ radius: 16, color: 'rgba(16,24,40,0.06)', offsetX: 0, offsetY: 4 })
      .onClick(() => {
        this.onGoRate();
      })

      // 入口 4：成就（细条）
      Row() {
        Text('★')
          .fontSize(AppConfig.FS_TITLE)
          .fontColor(AppConfig.LIGHT_ACCENT)
        Text('成就')
          .fontSize(AppConfig.FS_BODY)
          .fontColor(AppConfig.LIGHT_TEXT)
          .margin({ left: 8 })
        Blank()
        Text(this.achText)
          .fontSize(AppConfig.FS_CAPTION)
          .fontColor(AppConfig.LIGHT_SUB)
        Text('›')
          .fontSize(AppConfig.FS_NUM)
          .fontColor(AppConfig.GRAY_TERTIARY)
          .margin({ left: 6 })
      }
      .width('100%')
      .height(52)
      .padding({ left: 16, right: 14 })
      .margin({ top: 14 })
      .backgroundColor(AppConfig.LIGHT_CARD)
      .borderRadius(AppConfig.RADIUS_MD)
      .onClick(() => {
        this.onGoAchievement();
      })

      // 入口 5：战绩（细条）
      Row() {
        Text('≡')
          .fontSize(AppConfig.FS_TITLE)
          .fontColor(AppConfig.LIGHT_ACCENT)
        Text('战绩')
          .fontSize(AppConfig.FS_BODY)
          .fontColor(AppConfig.LIGHT_TEXT)
          .margin({ left: 8 })
        Blank()
        Text(this.recordText)
          .fontSize(AppConfig.FS_CAPTION)
          .fontColor(AppConfig.LIGHT_SUB)
        Text('›')
          .fontSize(AppConfig.FS_NUM)
          .fontColor(AppConfig.GRAY_TERTIARY)
          .margin({ left: 6 })
      }
      .width('100%')
      .height(52)
      .padding({ left: 16, right: 14 })
      .margin({ top: 10 })
      .backgroundColor(AppConfig.LIGHT_CARD)
      .borderRadius(AppConfig.RADIUS_MD)
      .onClick(() => {
        this.onGoRecord();
      })

      Row({ space: 18 }) {
        Text('新手教程 ›')
          .fontSize(AppConfig.FS_CAPTION)
          .fontColor(AppConfig.GRAY_TERTIARY)
          .padding({ top: 10, bottom: 4 })
          .onClick(() => {
            this.onGoTutorial();
          })
        Text('模型设置 ›')
          .fontSize(AppConfig.FS_CAPTION)
          .fontColor(AppConfig.GRAY_TERTIARY)
          .padding({ top: 10, bottom: 4 })
          .onClick(() => {
            this.onGoSettings();
          })
      }
      .width('100%')
      .justifyContent(FlexAlign.Center)

      Blank()

      Text('数据为教学演示，非精确历史行情')
        .fontSize(AppConfig.FS_CAPTION)
        .fontColor(AppConfig.GRAY_TERTIARY)
        .margin({ bottom: 28 })
    }
    .width('100%')
    .height('100%')
    .padding({ left: 24, right: 24 })
    .backgroundColor(AppConfig.LIGHT_BG)
  }
}