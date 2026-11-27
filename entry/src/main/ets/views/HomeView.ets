import { AppConfig } from '../config/AppConfig';
import { AppContext } from '../core/AppContext';
import { SaveService, SaveSnapshot } from '../core/SaveService';

/**
 * 主界面（明亮主题）：两个入口 + 可选的“继续上一局”
 * - 历史剧本 → 剧本列表页（History）
 * - 随机模拟 → 直接生成一局陌生行情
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

  aboutToAppear(): void {
    const host = this.getUIContext().getHostContext();
    if (host !== undefined) {
      AppContext.init(host.resourceManager);
    }
    this.loadResumeInfo();
    const svc = AppContext.getAchievements();
    this.achText = `${svc.unlockedCount} / ${svc.totalCount}`;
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
        .margin({ bottom: 28 })    }
    .width('100%')
    .height('100%')
    .padding({ left: 24, right: 24 })
    .backgroundColor(AppConfig.LIGHT_BG)
  }
}