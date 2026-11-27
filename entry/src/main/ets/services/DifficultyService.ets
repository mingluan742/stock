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
  /** 当前生效的档位，默认标准档（老存档、首次启动都落在这里） */
  private static current: number = DIFF_NORMAL;

  /** 切换档位；越界自动回落到标准档 */
  static setIndex(index: number): void {
    if (index < 0 || index >= DIFFICULTIES.length) {
      DifficultyService.current = DIFF_NORMAL;
      return;
    }
    DifficultyService.current = index;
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
}
