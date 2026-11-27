import { AppConfig } from '../config/AppConfig';
import { AppContext } from '../core/AppContext';
import { DifficultySheet } from '../components/DifficultySheet';
import { MarketRuleConfig, ScenarioMeta } from '../models/Scenario';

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
 * 列出内置的历史市场，点击进入实时盯盘
 */
@Component
export struct HistoryView {
  /** 返回主界面 */
  onBack: () => void = () => {};
  /** 选中剧本（参数为剧本 id，第二个参数为本局难度序号） */
  onSelect: (id: string, difficulty: number) => void = () => {};
  @State items: ScenarioItem[] = [];
  @State loading: boolean = true;
  /** 难度弹层：非空表示正在给这个剧本选难度 */
  @State pendingId: string = '';
  @State pendingName: string = '';

  aboutToAppear(): void {
    const host = this.getUIContext().getHostContext();
    if (host !== undefined) {
      AppContext.init(host.resourceManager);
    }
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

  /**
   * 点条目：先弹难度选择，确认后才真正进入。
   * 不在这里直接 onSelect —— 难度是本局的核心参数（本金、节奏、强平线都依赖它），
   * 让玩家「无感知地」落进标准档会让另外两档形同虚设。
   */
  enter(item: ScenarioItem): void {
    this.pendingId = item.id;
    this.pendingName = item.name;
  }

  build() {
    // 单一根节点：列表铺底、难度弹层浮在上面。
    // build() 只能有一个根组件，弹层必须嵌在这个 Stack 里，
    // 不能和列表 Column 平级并列，否则编译报 10905210。
    Stack({ alignContent: Alignment.TopStart }) {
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
                this.enter(item);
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

      // 难度弹层：铺满整页盖在列表上
      if (this.pendingId !== '') {
        DifficultySheet({
          scenarioName: this.pendingName,
          onCancel: () => {
            this.pendingId = '';
            this.pendingName = '';
          },
          onConfirm: (index: number) => {
            const id: string = this.pendingId;
            this.pendingId = '';
            this.pendingName = '';
            this.onSelect(id, index);
          }
        })
      }
    }
    .width('100%')
    .height('100%')
  }
}
