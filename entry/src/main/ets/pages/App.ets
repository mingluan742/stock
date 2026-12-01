import { AppConfig } from '../config/AppConfig';
import { KeyboardAvoidMode } from '@kit.ArkUI';
import { SaveService, SaveSnapshot } from '../core/SaveService';
import { DifficultyService } from '../services/DifficultyService';
import { TutorialService } from '../services/TutorialService';
import { AchievementView } from '../views/AchievementView';
import { HelpView } from '../views/HelpView';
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
 * 返回键存档信号。
 * App 页拦截到返回键后写入当前时间戳，TradeView 的 @Watch 收到就落盘并弹确认框。
 *
 * 为什么用信号而不是直接调方法：App 页拿不到 TradeView 实例，
 * 而行情游标、账户、随机盘生成器状态都只在 TradeView 里。
 * 为什么值用 number 而不是 boolean：见 onBackPress 里的说明。
 */
const KEY_RETURN_PENDING: string = 'return_pending';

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
   * 手机物理返回键。
   *
   * 返回 true = 本次已处理，系统不再往下走（不退出应用）；
   * 返回 false = 交给系统默认行为（退出）。
   *
   * 为什么必须在这里拦：
   * - 交易页：直接退出会丢掉没落盘的进度，必须先让 TradeView 存档再问一句
   * - 二级页面（历史列表 / 成就 / 战绩 / 设置等）：退回主页，而不是把整个 App 关掉
   * - 主页 / 结算页：走系统默认，正常退出
   *
   * 注意：App 页**没有**能力直接保存交易进度 —— 行情游标、账户、随机盘的
   * 生成器状态全在 TradeView 里。所以这里只发一个信号（return_pending），
   * 由 TradeView 的 @Watch 收到后落盘，然后自己弹退出确认框。
   */
  onBackPress(): boolean {
    if (this.view === 'trade') {
      /*
       * 用时间戳而不是 true/false 当信号值。
       *
       * 原因：如果写成「先置 false 再置 true」，两次写入发生在同一个 tick 里，
       * 状态管理可能把它们合并成「还是 true」而不触发 @Watch —— 玩家按了第二次
       * 返回键就没反应。用时间戳保证每次的值都不同，@Watch 每次都能收到。
       */
      AppStorage.setOrCreate<number>(KEY_RETURN_PENDING, Date.now());
      return true;
    }
    if (this.view === 'settings') {
      // 设置页要回到进来时那个页面，不能一律甩回主页
      this.view = this.settingsFrom;
      return true;
    }
    /*
     * 结算页：返回键回主页，而不是交给系统退出。
     *
     * 结算页是「一局刚打完」的位置，玩家按返回的意图几乎一定是
     * 「回去再来一局」；直接 false 会让整个 App 被关掉，
     * 刚才那一局的复盘还没看就被弹出去了。
     */
    if (this.view === 'result') {
      this.view = 'home';
      return true;
    }
    if (this.view !== 'home' && this.view !== 'welcome') {
      // 其余二级页面统一退回主页
      this.view = 'home';
      return true;
    }
    // 主页 / 欢迎页：交给系统，正常退出
    return false;
  }

  /**
   * 首次启动先问是不是新手；选了新手但没看完的，下次接着看。
   *
   * 注意：判断依据只能用「是否已经做过引导选择」这一个事实，
   * 不能拿 PREVIEW_MODE 之类的构建开关来短路 —— 那会把真机的新手引导一并关掉。
   */
  aboutToAppear(): void {
    /*
     * 键盘避让模式：RESIZE 让页面在键盘弹起时**压缩**可用高度，
     * 而不是默认的 OFFSET（整页上抬）。
     *
     * 交易页的输入框在页面中下部（下单金额、贷款金额、股数），
     * 默认上抬会把顶部的价格、持仓卡片整块顶出屏幕，
     * 玩家填金额时看不到自己在什么价位操作，很容易填错。
     * 压缩模式下这些内容还在原位，只是可视区域变短。
     */
    try {
      this.getUIContext().setKeyboardAvoidMode(KeyboardAvoidMode.RESIZE);
    } catch (err) {
      const e = err as Error;
      console.info(`[StockLab] 设置键盘避让模式失败: ${e.message}`);
    }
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
            /*
             * 必须把剧本 id 切成随机盘。
             *
             * 这个字段不是只给历史剧本用的：TradeView 按它查
             * lotsForScenario() 决定本局给几手，存档也按它记 scenarioId。
             * 从 2020 疫情（万点级，3/2/2 手）退出来直接点随机模拟，
             * 随机盘会沿用「3 手」和疫情剧本的 id —— 本金凭空少一半，
             * 战绩里也会多出一条挂错名字的记录。
             */
            this.tradeId = 'random-live';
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
          },
          onGoHelp: () => {
            this.view = 'help';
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
      } else if (this.view === 'help') {
        HelpView({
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