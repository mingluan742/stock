import { AbilityConstant, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import { AppContext } from '../core/AppContext';
import { DifficultyService } from '../services/DifficultyService';
import { RecordService } from '../services/RecordService';

const DOMAIN = 0x0000;

/**
 * 应用是否在前台。
 *
 * 为什么需要这个标志：手机按 Home、接电话、锁屏时**不会**触发组件的
 * aboutToDisappear —— 组件还在，只是不可见。TradeView 里的 setInterval
 * 会继续推进行情，玩家切出去三十秒再回来，标准档已经走完近 40 个交易日，
 * 满仓的话回来直接爆仓。所以必须有一个全局的前后台信号，让行情能主动暂停。
 */
export const KEY_FOREGROUND: string = 'app_foreground';

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    // 前后台标志：默认前台（onCreate 时应用一定是可见的）
    AppStorage.setOrCreate<boolean>(KEY_FOREGROUND, true);
    /*
     * 返回键存档信号，初始 0。
     * 必须在这里建好 key：TradeView 用的是 @StorageLink('return_pending')，
     * 如果 AppStorage 里压根没有这个键，绑定会失败（进页面就报找不到属性）。
     * 存 number 而不是 boolean，理由见 App.ets 的 onBackPress。
     */
    AppStorage.setOrCreate<number>('return_pending', 0);
    try {
      this.context.getApplicationContext().setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET);
    } catch (err) {
      hilog.error(DOMAIN, 'testTag', 'Failed to set colorMode. Cause: %{public}s', JSON.stringify(err));
    }
    // 装配全局服务（数据源 → 服务），后续页面直接从 AppContext 取
    AppContext.init(this.context.resourceManager);
    // 绑定存档键到磁盘：AppStorage 中的变更会自动持久化
    try {
      PersistentStorage.persistProp('stock_snapshot', '');
      PersistentStorage.persistProp('stock_achievements', '');
      // 历史战绩 + 收藏（最近 10 局 / 收藏 10 局）——漏了这行不会报错，只会静默丢数据
      PersistentStorage.persistProp(RecordService.KEY, '');
      PersistentStorage.persistProp('stock_tutorial', '');
      // 主页选择的难度档位（0 休闲 / 1 标准 / 2 硬核），三个模拟共用
      PersistentStorage.persistProp(DifficultyService.STORAGE_KEY, 1);
      // 大模型配置（仅存本机）
      PersistentStorage.persistProp('ai_base_url', '');
      PersistentStorage.persistProp('ai_model', '');
      PersistentStorage.persistProp('ai_api_key', '');
    } catch (err) {
      hilog.error(DOMAIN, 'testTag', 'Failed to persist prop. Cause: %{public}s', JSON.stringify(err));
    }
    // 持久化绑定完成后立刻恢复难度，保证任何页面第一次读到的都不是默认值
    DifficultyService.load();
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onCreate');
  }

  onDestroy(): void {
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onDestroy');
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    // Main window is created, set main page for this ability
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onWindowStageCreate');

    windowStage.loadContent('pages/App', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, 'testTag', 'Failed to load the content. Cause: %{public}s', JSON.stringify(err));
        return;
      }
      hilog.info(DOMAIN, 'testTag', 'Succeeded in loading the content.');
    });
  }

  onWindowStageDestroy(): void {
    // Main window is destroyed, release UI related resources
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onWindowStageDestroy');
  }

  onForeground(): void {
    AppStorage.setOrCreate<boolean>(KEY_FOREGROUND, true);
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onForeground');
  }

  onBackground(): void {
    // 切后台只置标志，真正的暂停由 TradeView 自己监听后处理：
    // 这里拿不到页面状态，也不该由 Ability 去碰 UI
    AppStorage.setOrCreate<boolean>(KEY_FOREGROUND, false);
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onBackground');
  }
}