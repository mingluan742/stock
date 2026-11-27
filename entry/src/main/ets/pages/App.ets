import { AppConfig } from '../config/AppConfig';
import { SaveService, SaveSnapshot } from '../core/SaveService';
import { DifficultyService } from '../services/DifficultyService';
import { TutorialService } from '../services/TutorialService';
import { AchievementView } from '../views/AchievementView';
import { HistoryView } from '../views/HistoryView';
import { HomeView } from '../views/HomeView';
import { RateView } from '../views/RateView';
import { RecordView } from '../views/RecordView';
import { ResultView } from '../views/ResultView';
import { SettingsView } from '../views/SettingsView';
import { TradeView } from '../views/TradeView';
import { TutorialView } from '../views/TutorialView';
import { WelcomeView } from '../views/WelcomeView';

/**
 * 应用唯一入口页：用状态机切换四个视图
 * - home：主界面（历史剧本 / 随机模拟 / 继续上一局）
 * - history：历史剧本列表
 * - trade：实时盯盘
 * - result：结算复盘
 * 不使用 router 页面路由，保证在预览器里也能正常点击切换
 */
@Entry
@Component
struct App {
  /**
   * 当前视图，初始为首页。
   * 真机上的跳转完全由 aboutToAppear 的引导判断决定，这里只是初始值。
   */
  @State view: string = 'home';
  @State tradeMode: string = 'history';
  @State tradeId: string = AppConfig.DEFAULT_SCENARIO;
  /** 本局难度序号（0 休闲 / 1 标准 / 2 硬核），首页随机盘沿用上一次选择 */
  @State difficulty: number = AppConfig.DEFAULT_DIFFICULTY;
  /** 下一局是否从存档继续 */
  @State resume: boolean = false;
  /** 从哪个视图进入设置页（返回时回到原处） */
  @State settingsFrom: string = 'home';

  /** 视图切换过渡：淡入 + 轻微上移，避免硬切造成的跳变 */
  pageEffect(): TransitionEffect {
    return TransitionEffect.OPACITY
      .combine(TransitionEffect.translate({ y: 8 }))
      .animation({ duration: 220, curve: Curve.EaseOut });
  }

  /**
   * 首次启动先问是不是新手；选了新手但没看完的，下次接着看。
   *
   * 注意：判断依据只能用「是否已经做过引导选择」这一个事实，
   * 不能拿 PREVIEW_MODE 之类的构建开关来短路 —— 那会把真机的新手引导一并关掉。
   */
  aboutToAppear(): void {
    if (TutorialService.needsWelcome) {
      this.view = 'welcome';
    } else if (TutorialService.pendingTutorial) {
      this.view = 'tutorial';
    }
  }

  /** 从主界面“继续上一局”进入（历史剧本与随机盘都支持） */
  resumeGame(): void {
    const snap: SaveSnapshot | null = SaveService.load();
    if (snap === null) {
      return;
    }
    this.tradeMode = snap.mode === 'random' ? 'random' : 'history';
    this.tradeId = snap.scenarioId;
    // 存档里带着上一局的难度，恢复时按它继续（缺失则沿用当前选择）
    if (snap.difficulty !== undefined) {
      this.difficulty = DifficultyService.indexOfId(snap.difficulty);
    }
    this.resume = true;
    this.view = 'trade';
  }

  build() {
    Stack() {
      if (this.view === 'home') {
        HomeView({
          onGoHistory: () => {
            this.resume = false;
            this.view = 'history';
          },
          onGoRandom: () => {
            this.resume = false;
            this.tradeMode = 'random';
            this.view = 'trade';
          },
          onResume: () => {
            this.resumeGame();
          },
          onGoAchievement: () => {
            this.view = 'achievement';
          },
          onGoRecord: () => {
            this.view = 'record';
          },
          onGoTutorial: () => {
            this.view = 'tutorial';
          },
          onGoSettings: () => {
            this.settingsFrom = 'home';
            this.view = 'settings';
          },
          onGoRate: () => {
            this.view = 'rate';
          }
        })
          .transition(this.pageEffect())
      } else if (this.view === 'history') {
        HistoryView({
          onBack: () => {
            this.view = 'home';
          },
          onSelect: (id: string) => {
            this.resume = false;
            this.tradeMode = 'history';
            this.tradeId = id;
            // 难度统一取主页设置（三个模拟共用同一档）
            this.difficulty = DifficultyService.getIndex();
            this.view = 'trade';
          }
        })
          .transition(this.pageEffect())
      } else if (this.view === 'achievement') {
        AchievementView({
          onBack: () => {
            this.view = 'home';
          }
        })
          .transition(this.pageEffect())
      } else if (this.view === 'record') {
        RecordView({
          onBack: () => {
            this.view = 'home';
          }
        })
          .transition(this.pageEffect())
      } else if (this.view === 'tutorial') {
        TutorialView({
          onDone: () => {
            this.view = 'home';
          }
        })
          .transition(this.pageEffect())
      } else if (this.view === 'welcome') {
        WelcomeView({
          onNewbie: () => {
            TutorialService.chooseNewbie();
            this.view = 'tutorial';
          },
          onExpert: () => {
            TutorialService.chooseExpert();
            this.view = 'home';
          }
        })
          .transition(this.pageEffect())
      } else if (this.view === 'settings') {
        SettingsView({
          onBack: () => {
            this.view = this.settingsFrom;
          }
        })
          .transition(this.pageEffect())
      } else if (this.view === 'rate') {
        RateView({
          onBack: () => {
            this.view = 'home';
          }
        })
          .transition(this.pageEffect())
      } else if (this.view === 'trade') {
        TradeView({
          mode: this.tradeMode,
          scenarioId: this.tradeId,
          resume: this.resume,
          difficulty: this.difficulty,
          onBack: () => {
            this.view = this.tradeMode === 'random' ? 'home' : 'history';
          },
          onFinish: () => {
            this.view = 'result';
          }
        })
          .transition(this.pageEffect())
      } else {
        ResultView({
          mode: this.tradeMode,
          scenarioId: this.tradeId,
          difficulty: this.difficulty,
          onBack: () => {
            this.view = this.tradeMode === 'random' ? 'home' : 'history';
          },
          onReplay: () => {
            this.resume = false;
            this.view = 'trade';
          },
          onGoSettings: () => {
            this.settingsFrom = 'result';
            this.view = 'settings';
          }
        })
          .transition(this.pageEffect())
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(AppConfig.COLOR_BG)
  }
}