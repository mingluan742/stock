import { RoundRecord, RecordSummary } from '../models/Record';

/** 持久化结构 */
interface RecordSave {
  items: RoundRecord[];
}

/**
 * 战绩存储服务
 *
 * 两条**互相独立**的容量线，各 10 条：
 * - 最近战绩：滚动淘汰，只留最新 10 局，第 11 局进来时最老的一局被挤掉
 * - 收藏战绩：独立 10 个槽位，不进「最近」池，不会被新对局挤掉；
 *   只有玩家自己取消收藏、或被新收藏挤满 10 条时才消失
 *
 * 收藏时记录会**从最近池搬进收藏池**（同一个对象，只翻 pinned 标志），
 * 这样列表里不会出现「同一条战绩出现两次」。
 *
 * 为什么不在 AchievementSave 里加字段：
 * 那个结构一改就得写迁移逻辑，而且成就和战绩是两条完全不同的生命周期
 * （成就永久累积、战绩滚动淘汰），混在一起以后谁都改不动。
 */
export class RecordService {
  static readonly KEY: string = 'stock_records';
  /** 最近战绩容量 */
  static readonly RECENT_LIMIT: number = 10;
  /** 收藏容量 */
  static readonly PINNED_LIMIT: number = 10;

  private items: RoundRecord[] = [];
  private loaded: boolean = false;

  /** 从 AppStorage 读取（首次访问时调用） */
  load(): void {
    if (this.loaded) {
      return;
    }
    this.loaded = true;
    try {
      const raw: string | undefined = AppStorage.get<string>(RecordService.KEY);
      if (raw === undefined || raw === '') {
        return;
      }
      const data = JSON.parse(raw) as RecordSave;
      if (data.items === undefined) {
        return;
      }
      // 读进来先按容量线裁一遍：防御手工改包、或将来把上限改小的情况
      this.items = RecordService.trim(data.items);
    } catch (err) {
      const e = err as Error;
      console.info(`[StockLab] 战绩读取失败: ${e.message}`);
    }
  }

  private persist(): void {
    try {
      const data: RecordSave = { items: this.items };
      AppStorage.setOrCreate<string>(RecordService.KEY, JSON.stringify(data));
    } catch (err) {
      const e = err as Error;
      console.info(`[StockLab] 战绩写入失败: ${e.message}`);
    }
  }

  /** 按容量线裁剪：收藏最多 10 条、最近最多 10 条 */
  private static trim(list: RoundRecord[]): RoundRecord[] {
    // 收藏优先保留最新的 10 条
    const pinned: RoundRecord[] = list
      .filter((r: RoundRecord) => r.pinned)
      .sort((a: RoundRecord, b: RoundRecord) => b.pinnedAt - a.pinnedAt)
      .slice(0, RecordService.PINNED_LIMIT);
    // 最近战绩保留最新的 10 条
    const recent: RoundRecord[] = list
      .filter((r: RoundRecord) => !r.pinned)
      .sort((a: RoundRecord, b: RoundRecord) => b.finishedAt - a.finishedAt)
      .slice(0, RecordService.RECENT_LIMIT);
    return pinned.concat(recent);
  }

  /**
   * 一局结束写入一条。
   * 调用点必须是 TradeView.finishRound()（roundCounted 闸门内），
   * 不能放结算页 —— 结算页每次进入都会重跑，会重复记账。
   */
  add(r: RoundRecord): void {
    this.load();
    r.pinned = false;
    r.pinnedAt = 0;
    this.items.unshift(r);
    this.items = RecordService.trim(this.items);
    this.persist();
  }

  /** 全部记录：收藏在前（新收藏在上），最近在后（新结束在上） */
  list(): RoundRecord[] {
    this.load();
    const pinned: RoundRecord[] = this.items
      .filter((r: RoundRecord) => r.pinned)
      .sort((a: RoundRecord, b: RoundRecord) => b.pinnedAt - a.pinnedAt);
    const recent: RoundRecord[] = this.items
      .filter((r: RoundRecord) => !r.pinned)
      .sort((a: RoundRecord, b: RoundRecord) => b.finishedAt - a.finishedAt);
    return pinned.concat(recent);
  }

  /** 只看收藏 */
  pinnedList(): RoundRecord[] {
    return this.list().filter((r: RoundRecord) => r.pinned);
  }

  /** 只看最近（未收藏） */
  recentList(): RoundRecord[] {
    return this.list().filter((r: RoundRecord) => !r.pinned);
  }

  find(id: string): RoundRecord | null {
    this.load();
    for (const r of this.items) {
      if (r.id === id) {
        return r;
      }
    }
    return null;
  }

  /**
   * 切换收藏。
   * 返回 true 表示当前已收藏，false 表示已取消。
   * 收藏池满了返回 'full'，由界面提示玩家先取消一条。
   */
  togglePin(id: string): string {
    this.load();
    const target: RoundRecord | null = this.find(id);
    if (target === null) {
      return 'missing';
    }
    if (target.pinned) {
      target.pinned = false;
      target.pinnedAt = 0;
      this.persist();
      return 'unpinned';
    }
    // 收藏池满：不静默替换掉玩家的旧收藏，让人自己决定放弃哪一条
    if (this.pinnedCount >= RecordService.PINNED_LIMIT) {
      return 'full';
    }
    target.pinned = true;
    target.pinnedAt = Date.now();
    this.persist();
    return 'pinned';
  }

  /** 回填结算页的结构化评价（战绩列表直接展示它，不依赖 AI 是否生成） */
  updateVerdict(id: string, text: string): void {
    this.load();
    const target: RoundRecord | null = this.find(id);
    if (target === null) {
      return;
    }
    target.verdict = text;
    this.persist();
  }

  /** 把 AI 点评写回某一条记录（结算页生成完立刻回填） */
  updateAiComment(id: string, text: string): void {
    this.load();
    const target: RoundRecord | null = this.find(id);
    if (target === null) {
      return;
    }
    target.aiComment = text;
    this.persist();
  }

  /** 删除一条（收藏与最近都可以删） */
  remove(id: string): void {
    this.load();
    this.items = this.items.filter((r: RoundRecord) => r.id !== id);
    this.persist();
  }

  get count(): number {
    this.load();
    return this.items.length;
  }

  get pinnedCount(): number {
    this.load();
    return this.items.filter((r: RoundRecord) => r.pinned).length;
  }

  get recentCount(): number {
    this.load();
    return this.items.filter((r: RoundRecord) => !r.pinned).length;
  }

  /** 汇总：最高收益 / 最大亏损，从记录实时算 */
  summary(): RecordSummary {
    const all: RoundRecord[] = this.list();
    const out: RecordSummary = {
      recentCount: 0,
      pinnedCount: 0,
      bestRate: 0,
      bestTitle: '',
      worstRate: 0,
      worstTitle: ''
    };
    if (all.length === 0) {
      return out;
    }
    let best: RoundRecord = all[0];
    let worst: RoundRecord = all[0];
    for (const r of all) {
      if (r.pinned) {
        out.pinnedCount += 1;
      } else {
        out.recentCount += 1;
      }
      if (r.returnRate > best.returnRate) {
        best = r;
      }
      if (r.returnRate < worst.returnRate) {
        worst = r;
      }
    }
    out.bestRate = best.returnRate;
    out.bestTitle = `${best.difficultyName} · ${best.scenarioName}`;
    out.worstRate = worst.returnRate;
    out.worstTitle = `${worst.difficultyName} · ${worst.scenarioName}`;
    return out;
  }
}
