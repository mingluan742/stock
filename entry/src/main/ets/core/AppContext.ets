import { resourceManager } from '@kit.LocalizationKit';
import { BuiltinScenarioSource } from '../repository/BuiltinScenarioSource';
import { AchievementService } from '../services/AchievementService';
import { MarketService } from '../services/MarketService';
import { RandomScenarioService } from '../services/RandomScenarioService';
import { RecordService } from '../services/RecordService';
import { TradingService } from '../services/TradingService';

/**
 * 服务定位器：全局单例的装配与获取入口
 * 换数据源只改这里一行（例如将来 new RemoteScenarioSource(...)）
 */
export class AppContext {
  private static marketService: MarketService | null = null;
  private static tradingService: TradingService | null = null;
  private static randomService: RandomScenarioService | null = null;
  private static achievementService: AchievementService | null = null;
  private static recordService: RecordService | null = null;

  /** 应用启动时调用一次；重复调用安全 */
  static init(rm: resourceManager.ResourceManager): void {
    if (AppContext.marketService === null) {
      const source = new BuiltinScenarioSource(rm);
      AppContext.marketService = new MarketService(source);
    }
    if (AppContext.tradingService === null) {
      AppContext.tradingService = new TradingService();
    }
  }

  static getMarket(): MarketService {
    if (AppContext.marketService === null) {
      throw new Error('AppContext 尚未初始化，请先在 EntryAbility.onCreate 中调用 init');
    }
    return AppContext.marketService;
  }

  static getTrading(): TradingService {
    if (AppContext.tradingService === null) {
      throw new Error('AppContext 尚未初始化，请先在 EntryAbility.onCreate 中调用 init');
    }
    return AppContext.tradingService;
  }

  static getRandom(): RandomScenarioService {
    if (AppContext.randomService === null) {
      AppContext.randomService = new RandomScenarioService();
    }
    return AppContext.randomService;
  }

  static getAchievements(): AchievementService {
    if (AppContext.achievementService === null) {
      AppContext.achievementService = new AchievementService();
    }
    return AppContext.achievementService;
  }

  /** 历史战绩与收藏（最近 10 局 + 收藏 10 局，两条独立容量线） */
  static getRecords(): RecordService {
    if (AppContext.recordService === null) {
      AppContext.recordService = new RecordService();
    }
    return AppContext.recordService;
  }
}