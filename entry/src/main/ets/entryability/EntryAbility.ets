import { AbilityConstant, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import { AppContext } from '../core/AppContext';
import { DifficultyService } from '../services/DifficultyService';
import { RecordService } from '../services/RecordService';

const DOMAIN = 0x0000;

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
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
    // Ability has brought to foreground
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onForeground');
  }

  onBackground(): void {
    // Ability has back to background
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onBackground');
  }
}