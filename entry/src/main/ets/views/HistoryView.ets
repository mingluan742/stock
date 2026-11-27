import { AppConfig } from '../config/AppConfig';
import { AppContext } from '../core/AppContext';
import { MarketRuleConfig, ScenarioMeta } from '../models/Scenario';
import { DIFFICULTIES } from '../models/Difficulty';
import { DifficultyService } from '../services/DifficultyService';

/** 剧本列表条目 */
interface ScenarioItem {
  id: string;
  name: string;
  era: string;
  benchmark: string;
  eventCount: number;
  ruleText: string;
}

/**
 * 历史剧本列表页（明亮主题）：
 * 列出内置的历史市场，点击直接进入实时盯盘。
 *
 * 难度**不在这里选** —— 统一在主页设置，三个模拟共用同一档。
 * 这样玩家只需要在首页配置一次，切剧本时不会被反复打断。
 */
@Component
export struct HistoryView {
  /** 返回主界面 */
  onBack: () => void = () => {};
  /** 选中剧本（参数为剧本 id；难度取主页设置） */
  onSelect: (id: string) => void = () => {};
  @State items: ScenarioItem[] = [];
  @State loading: boolean = true;
  /** 主页设置的难度序号，只用于顶部提示，不在这里改 */
  @State diffName: string = '';

  aboutToAppear(): void {
    const host = this.getUIContext().getHostContext();
    if (host !== undefined) {
      AppContext.init(host.resourceManager);
    }
    DifficultyService.load();
    this.diffName = DIFFICULTIES[DifficultyService.getIndex()].name;
    this.loadList();
  }

  async loadList(): Promise<void> {
    try {
      const market = AppContext.getMarket();
      const metas: ScenarioMeta[] = await market.listScenarios();
      const list: ScenarioItem[] = [];
      for (const m of metas) {
        await market.load(m.id);
        const rules: MarketRuleConfig | null = market.rules;
        list.push({
          id: m.id,
          name: m.name,
          era: m.era,
          benchmark: m.benchmark,
          eventCount: market.eventCount,
          ruleText: rules === null ? '' : this.ruleText(rules)
        });
      }
      this.items = list;
    } catch (err) {
      const e = err as Error;
      console.error(`[StockLab] 剧本列表加载失败: ${e.message}`);
      this.items = [];
    }
    this.loading = false;
  }

  ruleText(rules: MarketRuleConfig): string {
    const parts: string[] = [];
    parts.push(rules.priceLimit > 0 ? `±${Math.round(rules.priceLimit * 100)}% 涨跌停` : '无涨跌停');
    parts.push(rules.tPlus === 1 ? 'T+1' : 'T+0');
    if (rules.shortSell) {
      parts.push('可做空');
    }
    return parts.join(' · ');
  }

  enter(id: string): void {
    this.onSelect(id);
  }

  build() {
    Column() {
      // 顶栏：返回 + 标题
      Row() {
        Text('‹')
          .fontSize(AppConfig.FS_DISPLAY)
          .fontColor(AppConfig.GRAY_SECONDARY)
          .width(26)
          .textAlign(TextAlign.Center)
          .onClick(() => {
            this.onBack();
          })
        Text('历史剧本')
          .fontSize(AppConfig.FS_NUM)
          .fontWeight(FontWeight.Bold)
          .fontColor(AppConfig.LIGHT_TEXT)
          .margin({ left: 4 })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 16 })

        Text('真实发生过的市场，重来一遍，看看当年的人经历了什么')
          .fontSize(AppConfig.FS_CAPTION)
          .fontColor(AppConfig.LIGHT_SUB)
          .width('100%')
          .padding({ left: 20, right: 20, top: 8 })

        // 难度提示：不在这里改，只告诉玩家现在按哪一档开
        Row() {
          Text(`当前难度 · ${this.diffName}`)
            .fontSize(AppConfig.FS_CAPTION)
            .fontColor(AppConfig.LIGHT_ACCENT)
          Blank()
          Text('回主页可调整')
            .fontSize(AppConfig.FS_CAPTION)
            .fontColor(AppConfig.GRAY_TERTIARY)
        }
        .width('100%')
        .padding({ left: 20, right: 20, top: 10 })

      if (this.loading) {
        Text('剧本加载中…')
          .fontSize(AppConfig.FS_BODY)
          .fontColor(AppConfig.LIGHT_SUB)
          .margin({ top: 24, left: 20 })
          .width('100%')
      }

      List() {
        ForEach(this.items, (item: ScenarioItem) => {
          ListItem() {
            Column() {
              Row() {
                Text(item.name)
                  .fontSize(AppConfig.FS_TITLE)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(AppConfig.LIGHT_TEXT)
                Blank()
                Text(`${item.eventCount} 个历史事件`)
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(AppConfig.LIGHT_ACCENT)
              }
              .width('100%')

              Text(`${item.era} · ${item.benchmark}`)
                .fontSize(AppConfig.FS_CAPTION)
                .fontColor(AppConfig.LIGHT_SUB)
                .margin({ top: 6 })

              Text(item.ruleText)
                .fontSize(AppConfig.FS_CAPTION)
                .fontColor(AppConfig.GRAY_TERTIARY)
                .margin({ top: 4 })
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
            .padding(16)
            .backgroundColor(AppConfig.LIGHT_CARD)
            .borderRadius(AppConfig.RADIUS_MD)
            .shadow({ radius: 12, color: 'rgba(16,24,40,0.05)', offsetX: 0, offsetY: 3 })
            .onClick(() => {
              this.enter(item.id);
            })
          }
          .margin({ bottom: 12 })
        }, (item: ScenarioItem) => item.id)
      }
      .width('100%')
      .layoutWeight(1)
      .padding({ left: 20, right: 20, top: 16 })
      .scrollBar(BarState.Off)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(AppConfig.LIGHT_BG)
  }
}
