import { AppConfig } from '../config/AppConfig';
import { AppContext } from '../core/AppContext';
import { DIFFICULTIES, DifficultyConfig } from '../models/Difficulty';
import { MarketRuleConfig, ScenarioMeta } from '../models/Scenario';

/** 剧本规则行：名称 + 一句话规则摘要 + 是否可做空 */
interface RuleRow {
  id: string;
  name: string;
  summary: string;
  shortable: boolean;
}

/** 一条问答：问题用玩家原话，解答只讲结论 + 一个数字 */
interface QA {
  q: string;
  a: string;
}

/** 一组问答：按「玩家卡在哪」分组，不按知识体系分类 */
interface QaGroup {
  group: string;
  items: QA[];
}

/** 百分比展示（0.1 -> 10%） */
function pct(v: number): string {
  return `${Math.round(v * 100)}%`;
}

/** 金额按「万」展示（1000000 -> 100 万） */
function wan(v: number): string {
  const w: number = v / 10000;
  return w % 1 === 0 ? `${w} 万` : `${w.toFixed(1)} 万`;
}

/**
 * 常见疑问：全部写成「玩家会怎么问」，而不是「知识怎么分类」。
 *
 * 排序原则 —— 越容易把人卡住的越靠前：
 * 杠杆与借钱在第一组（「我没点借款，负债怎么自己涨」是最高频的困惑），
 * 买卖与持仓次之（点了没反应），规则与结算最后。
 * 涉及数值的都按当前档位的真实参数写，改 Difficulty.ets 时记得回来对一遍。
 */
const QA_GROUPS: QaGroup[] = [
  {
    group: '杠杆与借钱',
    items: [
      {
        q: '10 万本金选 10 倍，凭什么能买 100 万？',
        a: '因为差额是借的。融资买入时你只出保证金（名义金额 ÷ 杠杆），剩下 90 万由系统按融资借给你，当场计入负债栏。所以拖完杠杆点买入会先弹一个确认框，写清这次借多少、每天利息多少——你点头才成交，这笔钱才算借入。'
      },
      {
        q: '我没点过借款，负债怎么会自己涨？',
        a: '两件事容易被误认成「自己涨」：一是拖杠杆下单时确认的那笔融资，它和手动借款是同一种负债；二是已有负债每天都在计息，未还部分按年化滚存，余额会一点点变大。不经过你确认的借款，一笔都不会产生。'
      },
      {
        q: '杠杆多高会爆仓？跌几个点就没了？',
        a: '保证金亏光所需跌幅 = 1 ÷ 杠杆：10 倍跌 10%、20 倍跌 5%、50 倍跌 2%。注意这是「保证金」亏光；净资产真正归零要看仓位占净资产多少——满仓时两者重合，半仓时归零点还要再往后挪。'
      },
      {
        q: '借钱买入，净资产会变多吗？',
        a: '不会。净资产 = 现金 + 持仓市值 − 负债。融资买入时市值和负债同时增加同样的金额，净资产只少了手续费。借钱只放大仓位，不创造财富。'
      },
      {
        q: '利息怎么算，什么时候扣？',
        a: '每个交易日按「年化利率 ÷ 250」对未还负债计息，直接滚进负债，不单独扣现金。三档年化：休闲 4%、标准 8%、困难 15%。标准档扛 30 个交易日，利息约是借款额的 0.96%。'
      }
    ]
  },
  {
    group: '买卖与持仓',
    items: [
      {
        q: '手里没股票，为什么卖出变成了做空？',
        a: '没持仓时卖出就是开空：先卖后买，持仓变负数，等跌下去再买回来赚差价。但如果这个剧本不许做空，这一下会被直接拦掉，按钮写「做空不可用」——A股 两个剧本关掉它，是因为普通账户确实没券可融。'
      },
      {
        q: '做空最多能亏多少？',
        a: '理论上没有上限。股票上涨没有顶，空头亏多少取决于它涨多少，这和多头「套住等回本」完全不同。本作另设了一道敞口上限：做空市值 ≤ 净资产 × 该档杠杆上限。'
      },
      {
        q: '当天买的，为什么当天卖不掉？',
        a: 'T+1。A股 剧本规定当天买入要到下一个交易日才能卖，专门用来拦「当天冲进去、当天就跑」。境外剧本是 T+0，没有这个限制。'
      },
      {
        q: '能只卖一部分吗？',
        a: '能。下单面板里有「平仓股数」：填 3000 就只卖 3000 股，留空等于全部可卖；旁边的 1/4、1/3、1/2、全部 是一键填数。持空头时同一栏改叫「买回股数」，控制平空买回多少。'
      },
      {
        q: '平多和一键平仓有什么区别？',
        a: '平多只平当前这只股票，股数由「平仓股数」决定（可部分平）；一键平仓不看输入，把当前标的持仓一次清空。加多/做空的数量仍由「投入保证金 × 杠杆」折算。'
      },
      {
        q: '点了下单没反应，先查什么？',
        a: '先看面板里那行琥珀色提示，它通常直接写了原因（例如「1 手 = 100 股，至少需要 ¥1,790」）。再依次查：平仓股数是不是不足一手、是不是涨停或跌停封板、当天买的还在 T+1 冻结、这个剧本允不允许做空、现金够不够付手续费。'
      }
    ]
  },
  {
    group: '规则与结算',
    items: [
      {
        q: '为什么有的剧本有涨跌停，有的没有？',
        a: '有涨跌停的两个（2015 股灾、2016 熔断）按 A股 规则走：±10% 封板、T+1、不可做空。其余境外剧本没有涨跌停，一天跌 20% 也可能发生。随机模拟是当场掷的：抽到无涨跌停就允许做空，抽到 ±10% 就把做空一起关掉。'
      },
      {
        q: '涨停了为什么买不进？',
        a: '封板时没人卖，挂单也成交不了，所以直接从规则上拒单。跌停反过来——卖不出。只有 A股 剧本有这条限制。'
      },
      {
        q: '平仓了，为什么还欠着钱？',
        a: '平仓只处理持仓，不动负债。卖掉的钱进了现金，欠的钱还在负债栏，利息继续按天滚。本作不做「卖出自动还款」，要去贷款面板手动还清。'
      },
      {
        q: '强平是怎么触发的？',
        a: '净资产跌到「初始本金 × 该档强平比例」就强制平仓：休闲 5%、标准 10%、困难 40%。基数是初始本金，不是当前净值——困难档本金 20 万，净资产掉到 8 万就爆。预警线在强平线之上，会先弹一次提醒。'
      },
      {
        q: '手续费怎么算？',
        a: '按成交额双边收取，买卖各一次。A股 剧本万五、境外剧本千一，来回一趟分别是 0.1% 和 0.2%。交易越频繁，最大的对手越可能是手续费而不是行情。'
      },
      {
        q: '收益率和最大回撤，看哪个更重要？',
        a: '收益率是终点减起点，最大回撤是中途从最高点掉到最低点的那一段。一个赚 60% 但中途腰斩过的策略，和一个赚 40% 一路平稳的策略——前者数字好看，后者才拿得住。'
      }
    ]
  }
];

/**
 * 帮助页（明亮主题）：规则对照 + 机制说明 + 操作速查。
 *
 * 规则对照表**从剧本数据现读**（rules.priceLimit / tPlus / shortSell），
 * 不手写常量 —— 否则以后改剧本规则，这里会变成一份过期的谎言。
 */
@Component
export struct HelpView {
  /** 返回上一页 */
  onBack: () => void = () => {};

  @State ruleRows: RuleRow[] = [];
  @State loading: boolean = true;
  @State loadFailed: boolean = false;

  aboutToAppear(): void {
    const host = this.getUIContext().getHostContext();
    if (host !== undefined) {
      AppContext.init(host.resourceManager);
    }
    this.loadRules();
  }

  /** 逐条加载剧本，取出规则拼成一行摘要 */
  async loadRules(): Promise<void> {
    try {
      const market = AppContext.getMarket();
      const metas: ScenarioMeta[] = await market.listScenarios();
      const rows: RuleRow[] = [];
      for (const m of metas) {
        await market.load(m.id);
        const rules: MarketRuleConfig | null = market.rules;
        if (rules === null) {
          continue;
        }
        const parts: string[] = [];
        parts.push(rules.priceLimit > 0 ? `±${pct(rules.priceLimit)} 涨跌停` : '无涨跌停');
        parts.push(rules.tPlus === 1 ? 'T+1' : 'T+0');
        rows.push({
          id: m.id,
          name: m.name,
          summary: parts.join(' · '),
          shortable: rules.shortSell
        });
      }
      this.ruleRows = rows;
      this.loadFailed = rows.length === 0;
    } catch (err) {
      const e = err as Error;
      console.error(`[StockLab] 帮助页规则加载失败: ${e.message}`);
      this.loadFailed = true;
    }
    this.loading = false;
  }

  /** 小节标题 */
  @Builder
  SectionTitle(text: string) {
    Text(text)
      .fontSize(AppConfig.FS_CAPTION)
      .fontColor(AppConfig.GRAY_TERTIARY)
      .width('100%')
      .margin({ top: AppConfig.SPACE_LG, bottom: AppConfig.SPACE_SM })
  }

  build() {
    Scroll() {
      Column() {
        // ===== 顶栏 =====
        Row() {
          Text('‹')
            .fontSize(AppConfig.FS_DISPLAY)
            .fontColor(AppConfig.GRAY_SECONDARY)
            .width(26)
            .textAlign(TextAlign.Center)
            .stateStyles({
              pressed: {
                .fontColor(AppConfig.LIGHT_TEXT)
              }
            })
            .onClick(() => {
              this.onBack();
            })
          Text('帮助')
            .fontSize(AppConfig.FS_NUM)
            .fontWeight(FontWeight.Bold)
            .fontColor(AppConfig.LIGHT_TEXT)
            .margin({ left: 4 })
          Blank()
        }
        .width('100%')
        .padding({ left: 14, right: 20, top: 16 })

        Text('规则、常见疑问与难度档位。杠杆怎么算、没持仓为什么能做空、点了为什么没反应——先来这里找答案。')
          .fontSize(AppConfig.FS_CAPTION)
          .fontColor(AppConfig.GRAY_SECONDARY)
          .lineHeight(18)
          .width('100%')
          .padding({ left: 20, right: 20, top: 8 })

        // ===== 1. 交易规则对照 =====
        this.SectionTitle('交易规则对照')

        Column() {
          if (this.loading) {
            Text('正在读取剧本规则…')
              .fontSize(AppConfig.FS_CAPTION)
              .fontColor(AppConfig.GRAY_TERTIARY)
              .width('100%')
              .padding({ left: 18, right: 18, top: 16, bottom: 16 })
          } else if (this.loadFailed) {
            Text('规则读取失败（预览环境可能读不到剧本资源）。')
              .fontSize(AppConfig.FS_CAPTION)
              .fontColor(AppConfig.GRAY_TERTIARY)
              .width('100%')
              .padding({ left: 18, right: 18, top: 16, bottom: 16 })
          } else {
            ForEach(this.ruleRows, (row: RuleRow, idx: number) => {
              Row() {
                Column() {
                  Text(row.name)
                    .fontSize(AppConfig.FS_BODY)
                    .fontColor(AppConfig.LIGHT_TEXT)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                  Text(row.summary)
                    .fontSize(AppConfig.FS_CAPTION)
                    .fontColor(AppConfig.LIGHT_SUB)
                    .margin({ top: 4 })
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)

                Text(row.shortable ? '可做空' : '不可做空')
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(row.shortable ? AppConfig.LIGHT_ACCENT : AppConfig.GRAY_TERTIARY)
                  .backgroundColor(row.shortable ? AppConfig.LIGHT_GOLD_BG : AppConfig.FILL)
                  .borderRadius(AppConfig.RADIUS_SM)
                  .padding({ left: 7, right: 7, top: 3, bottom: 3 })
                  .margin({ left: 10 })
              }
              .width('100%')
              .padding({ left: 18, right: 18, top: 12, bottom: 12 })
              .border(idx === 0 ? { width: 0 } : {
                width: { top: 0.5 },
                color: AppConfig.LIGHT_LINE
              })
            }, (row: RuleRow) => row.id)
          }
        }
        .width('100%')
        .backgroundColor(AppConfig.LIGHT_CARD)
        .borderRadius(AppConfig.RADIUS_MD)

        Text('随机模拟开出的市场是当场掷的：抽到无涨跌停就允许做空，抽到 ±10% 就把做空一起关掉。')
          .fontSize(AppConfig.FS_CAPTION)
          .fontColor(AppConfig.GRAY_TERTIARY)
          .lineHeight(17)
          .width('100%')
          .margin({ top: AppConfig.SPACE_XS })

        // ===== 2. 常见疑问：问在上、答在下，按卡点分组 =====
        this.SectionTitle('常见疑问')

        ForEach(QA_GROUPS, (g: QaGroup) => {
          Column() {
            Text(g.group)
              .fontSize(AppConfig.FS_CAPTION)
              .fontColor(AppConfig.GRAY_TERTIARY)
              .width('100%')
              .margin({ top: AppConfig.SPACE_SM, bottom: AppConfig.SPACE_XS })

            Column() {
              ForEach(g.items, (item: QA, idx: number) => {
                Column() {
                  Row() {
                    Text('问')
                      .fontSize(10)
                      .fontWeight(FontWeight.Bold)
                      .fontColor(AppConfig.LIGHT_ACCENT)
                      .backgroundColor(AppConfig.LIGHT_GOLD_BG)
                      .borderRadius(6)
                      .width(18)
                      .height(18)
                      .lineHeight(18)
                      .textAlign(TextAlign.Center)
                      .margin({ top: 1 })
                    Text(item.q)
                      .fontSize(AppConfig.FS_BODY)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(AppConfig.LIGHT_TEXT)
                      .lineHeight(19)
                      .layoutWeight(1)
                      .margin({ left: 8 })
                  }
                  .width('100%')
                  .alignItems(VerticalAlign.Top)

                  Text(item.a)
                    .fontSize(AppConfig.FS_CAPTION)
                    .fontColor(AppConfig.GRAY_SECONDARY)
                    .lineHeight(19)
                    .width('100%')
                    .margin({ top: 7 })
                }
                .width('100%')
                .alignItems(HorizontalAlign.Start)
                .padding({ left: 18, right: 18, top: 14, bottom: 14 })
                .border(idx === 0 ? { width: 0 } : {
                  width: { top: 0.5 },
                  color: AppConfig.LIGHT_LINE
                })
              }, (item: QA) => `${g.group}-${item.q}`)
            }
            .width('100%')
            .backgroundColor(AppConfig.LIGHT_CARD)
            .borderRadius(AppConfig.RADIUS_MD)
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
        }, (g: QaGroup) => g.group)

        // ===== 3. 难度档位（数值全部现取，避免和 Difficulty.ets 脱节） =====
        this.SectionTitle('难度档位')

        Column() {
          ForEach(DIFFICULTIES, (d: DifficultyConfig, idx: number) => {
            Column() {
              Row() {
                Text(d.name)
                  .fontSize(AppConfig.FS_BODY)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(AppConfig.LIGHT_TEXT)
                Blank()
                Text(`本金约 ${d.initLots} 手`)
                  .fontSize(AppConfig.FS_CAPTION)
                  .fontColor(AppConfig.LIGHT_SUB)
              }
              .width('100%')

              Text(d.loanAllowed
                ? `杠杆上限 ${d.maxLeverage}× · 融资年化 ${pct(d.annualRate)} · 强平 ${pct(d.liquidateRatio)} · 可借款`
                : `杠杆上限 ${d.maxLeverage}× · 融资年化 ${pct(d.annualRate)} · 强平 ${pct(d.liquidateRatio)} · 不开放借款`)
                .fontSize(AppConfig.FS_CAPTION)
                .fontColor(AppConfig.LIGHT_SUB)
                .lineHeight(17)
                .width('100%')
                .margin({ top: 5 })
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
            .padding({ left: 18, right: 18, top: 12, bottom: 12 })
            .border(idx === 0 ? { width: 0 } : {
              width: { top: 0.5 },
              color: AppConfig.LIGHT_LINE
            })
          }, (d: DifficultyConfig) => d.id)
        }
        .width('100%')
        .backgroundColor(AppConfig.LIGHT_CARD)
        .borderRadius(AppConfig.RADIUS_MD)

        // 本金为什么每局不同：剧本点位差几十倍，固定金额必然出现「一手都买不起」
        Text('本金按剧本起点价折算：1 手 = 100 股，点位越高本金越大。1929 道指 381 点约 38 万，2020 疫情 29551 点约 886 万；2008、2020 这类万点级剧本手数减半，避免本金上千万。')
          .fontSize(AppConfig.FS_CAPTION)
          .fontColor(AppConfig.GRAY_TERTIARY)
          .lineHeight(17)
          .width('100%')
          .margin({ top: 8 })

        Text('数据为教学演示，非精确历史行情，也不构成投资建议。')
          .fontSize(AppConfig.FS_CAPTION)
          .fontColor(AppConfig.GRAY_TERTIARY)
          .textAlign(TextAlign.Center)
          .width('100%')
          .margin({ top: AppConfig.SPACE_LG, bottom: AppConfig.SPACE_LG })
      }
      .width('100%')
      .padding({ left: 24, right: 24 })
    }
    .width('100%')
    .height('100%')
    .align(Alignment.Top)
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
    .backgroundColor(AppConfig.LIGHT_BG)
  }
}
