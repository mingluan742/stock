import { DIFF_NORMAL, DIFFICULTIES, DifficultyConfig, difficultyAt } from '../models/Difficulty';

/**
 * 难度服务（全局单例门面）。
 *
 * 为什么要有这一层，而不是让各页面直接读 DIFFICULTIES：
 * - TradingService 是**单例**，它的取钱、算利息、判强平都需要知道本局难度；
 *   如果每处都要把 difficulty 当参数传下去，签名会一路炸开。
 * - TradeView / ResultView 都要读同一份配置，必须保证它们读到的是同一档
 *   （否则会出现「页面显示 50 万本金、结算按 100 万算」这类错位）。
 *
 * 用法约定：
 * - 进入新一局前调一次 setIndex()，之后全工程只读 get()。
 * - 从存档恢复时先恢复 SaveSnapshot.difficulty，再动账户，顺序不能反。
 *
 * ArkTS 两条硬规则（都踩过）：
 * 1. 静态方法里**不能用 `this`**（arkts-no-standalone-this）→ 一律写 `DifficultyService.current`
 * 2. 静态属性/静态取值器**不能叫 `name`**，与 Function.name 冲突（10505001）
 *    → 展示名改用 `displayName`
 */
export class DifficultyService {
  /** 持久化键名（EntryAbility.onCreate 里已 persistProp） */
  static readonly STORAGE_KEY: string = 'difficulty_index';

  /** 当前生效的档位，默认标准档（老存档、首次启动都落在这里） */
  private static current: number = DIFF_NORMAL;
  /** 是否已经从持久化里读过一次，避免每次 get 都读一遍 */
  private static loaded: boolean = false;

  /**
   * 从持久化恢复主页选择的难度。
   * EntryAbility 里 persistProp 之后调用一次；重复调用无副作用。
   */
  static load(): void {
    if (DifficultyService.loaded) {
      return;
    }
    DifficultyService.loaded = true;
    const raw: number | undefined = AppStorage.get<number>(DifficultyService.STORAGE_KEY);
    if (raw !== undefined) {
      DifficultyService.setIndex(raw);
    }
  }

  /**
   * 切换档位并写入持久化；越界自动回落到标准档。
   * 主页改难度、进入新一局前都用它，保证「改了就记住」。
   */
  static setIndex(index: number): void {
    const v: number = (index < 0 || index >= DIFFICULTIES.length) ? DIFF_NORMAL : index;
    DifficultyService.current = v;
    DifficultyService.loaded = true;
    AppStorage.setOrCreate<number>(DifficultyService.STORAGE_KEY, v);
  }

  /** 当前档位序号（0 休闲 / 1 标准 / 2 硬核） */
  static getIndex(): number {
    return DifficultyService.current;
  }

  /** 当前档位配置 */
  static get(): DifficultyConfig {
    return difficultyAt(DifficultyService.current);
  }

  /**
   * 当前档位展示名，用于盯盘页标题、结算页小标签。
   * 注意不能命名为 `name` —— ArkTS 会报与 Function.name 冲突。
   */
  static get displayName(): string {
    return DifficultyService.get().name;
  }

  /** 按 id 反查序号（存档只存 id，避免以后插档导致序号错位） */
  static indexOfId(id: string): number {
    for (let i = 0; i < DIFFICULTIES.length; i++) {
      if (DIFFICULTIES[i].id === id) {
        return i;
      }
    }
    return DIFF_NORMAL;
  }

  /**
   * 按 id 切换档位（从存档恢复时用）。
   * 找不到该 id 时回落标准档，不会把 current 置成 -1 之类的非法值。
   */
  static setId(id: string): void {
    DifficultyService.setIndex(DifficultyService.indexOfId(id));
  }
}
