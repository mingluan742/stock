import { AppConfig } from '../config/AppConfig';

/** 走势图高度（与 PriceChart 的 CHART_H 完全一致，切换时不跳） */
const SIMPLE_H: number = 176;

/** 绘图区留白，与 PriceChart 的 padL / padR / padT / padB 对齐 */
const PAD_L: number = 6;
const PAD_R: number = 44;
const PAD_T: number = 8;
const PAD_B: number = 8;

/** 绘图区高度：176 - padT - padB */
const PLOT_H: number = SIMPLE_H - PAD_T - PAD_B;
/** 绘图区宽度基准：预览器按 360vp 屏宽估算（卡片左右各 12 padding） */
const PLOT_W: number = 360 - 24 - PAD_L - PAD_R;

/** 分时模式最多同时显示的样本数（与 PriceChart 的 MAX_POINTS 一致） */
const MAX_POINTS: number = 60;
/** K线视口显示的蜡烛根数（与 PriceChart 的 CANDLE_POINTS 一致） */
const CANDLE_POINTS: number = 42;
/**
 * K线实体宽度。
 * 槽宽 slot = PLOT_W / 42 ≈ 6.9vp，实体取槽宽的 0.62 ≈ 4.3vp，
 * 与 Canvas 版 bodyW = Math.max(2.5, slot * 0.62) 完全同一套算法，
 * 之前写死 11vp 会宽到相邻蜡烛连成一片。
 */
const BODY_W: number = Math.max(2.5, (PLOT_W / CANDLE_POINTS) * 0.62);

/** 网格线颜色（与 Canvas 版一致） */
const GRID_COLOR: string = '#E6E9EF';
/** 刻度文字颜色 / 大小（与 Canvas 版 drawAxis 一致：9px、右对齐、w-3） */
const AXIS_COLOR: string = '#9AA0A9';
const AXIS_SIZE: number = 9;
/** 时间轴提示色 */
const HINT_COLOR: string = '#B4B9C0';

/**
 * 预览器专用走势图（分时折线 / K线蜡烛）。
 *
 * DevEco Previewer 对「自定义组件 + Canvas」支持不稳定，行情卡里嵌 PriceChart 会让
 * 整页预览失败。这里用纯布局实现，但**版面与视觉参数严格照抄 PriceChart 最初版本**：
 * 176vp 高，日期在左上浮层、绘图区留白 padL=6 / padR=44 / padT=8 / padB=8，
 * 刻度 9px 右对齐贴在画布右边 3vp 处，白底无渐变面积、无最新价参考线。
 *
 * 模式切换器（分时 / K线）**不在这里** —— 它在 TradeView 卡片标题行右侧，
 * 图表内部只有画布和日期，避免右上角刻度被胶囊压住、也避免出现两份切换器。
 *
 * 关键点：曲线本体一律用 offset / height 做绝对定位，**不参与 Row/Column 流式排布**。
 * 一旦放进 Row 用 margin 排布，60 根柱子的宽度叠加就会撑破绘图区、溢出到刻度上
 * ——那正是上一版「红块糊成一片、压住刻度」的原因。
 *
 * 真机 / 模拟器仍然使用完整的 Canvas 版 PriceChart（见 AppConfig.PREVIEW_MODE）。
 */
@Component
export struct SimpleChart {
  /**
   * 价格序列（升序，最后一个是当前价）。
   * ArkTS 规定 @Prop 数组必须由父组件传入，不能带初始值，故这里只声明类型。
   */
  @Prop prices: number[];
  /** 涨跌方向，决定折线配色 */
  @Prop up: boolean = true;
  /** 模式：0 = 分时折线，1 = K线蜡烛 */
  @Prop chartMode: number = 0;
  /** 顶部进度文字 */
  @Prop progressText: string = '';
  /** 顶部年代文字（可为空） */
  @Prop eraText: string = '';
  /** 切换模式回调（与父组件共用同一个 chartMode 状态） */
  onModeChange: (mode: number) => void = () => {};

  /** 确定性小抖动（0~1），保证同一根蜡烛重绘时高低点不变，公式与 PriceChart 一致 */
  jitter(i: number): number {
    const v: number = Math.sin((i + 1) * 12.9898) * 43758.5453;
    return v - Math.floor(v);
  }

  /** 源价格序列，未传入时返回空数组 */
  private src(): number[] {
    return this.prices === undefined ? [] : this.prices;
  }

  /** 取最近 n 个样本（与 Canvas 版 slice 逻辑一致） */
  private tail(n: number): number[] {
    const s: number[] = this.src();
    return s.length > n ? s.slice(s.length - n) : s;
  }

  /** 分时模式的样本点 */
  private linePoints(): number[] {
    return this.tail(MAX_POINTS);
  }

  /** 最后一个样本的价格（分时模式） */
  private lastPrice(): number {
    const pts: number[] = this.linePoints();
    return pts.length === 0 ? 0 : pts[pts.length - 1];
  }

  /** K线数据：[开盘, 收盘, 最高, 最低]，开盘 = 上一根收盘，高低由波动 + 抖动决定 */
  private candles(): number[][] {
    const pts: number[] = this.tail(CANDLE_POINTS);
    const out: number[][] = [];
    for (let i = 0; i < pts.length; i++) {
      const close: number = pts[i];
      const open: number = i === 0 ? close : pts[i - 1];
      const amp: number = Math.abs(close - open);
      const extra: number = Math.max(amp * 0.35, close * 0.0012);
      const high: number = Math.max(open, close) + extra * (0.4 + this.jitter(i));
      const low: number = Math.min(open, close) - extra * (0.4 + this.jitter(i + 31));
      out.push([open, close, high, low]);
    }
    return out;
  }

  /** 当前模式下的价格上下界 [min, max]（余量与 Canvas 版一致：分时 12%、K线 8%） */
  private bounds(): number[] {
    if (this.chartMode === 0) {
      const pts: number[] = this.linePoints();
      if (pts.length === 0) {
        return [0, 1];
      }
      let lo: number = pts[0];
      let hi: number = pts[0];
      for (const p of pts) {
        if (p < lo) {
          lo = p;
        }
        if (p > hi) {
          hi = p;
        }
      }
      let range: number = hi - lo;
      if (range < hi * 0.001) {
        range = Math.max(0.01, hi * 0.001);
      }
      return [lo - range * 0.12, hi + range * 0.12];
    }
    const cs: number[][] = this.candles();
    if (cs.length === 0) {
      return [0, 1];
    }
    let lo: number = cs[0][3];
    let hi: number = cs[0][2];
    for (const c of cs) {
      if (c[3] < lo) {
        lo = c[3];
      }
      if (c[2] > hi) {
        hi = c[2];
      }
    }
    let range: number = hi - lo;
    if (range < hi * 0.001) {
      range = Math.max(0.01, hi * 0.001);
    }
    return [lo - range * 0.08, hi + range * 0.08];
  }

  /** 价格 → 距绘图区顶部的距离（vp） */
  private yOf(price: number): number {
    const b: number[] = this.bounds();
    const span: number = Math.max(0.0001, b[1] - b[0]);
    const r: number = ((b[1] - price) / span) * PLOT_H;
    return Math.min(PLOT_H, Math.max(0, r));
  }

  /** 第 i 个样本点的横向位置（vp）；分时按 stepX、K 线按 slot 中心 */
  private xOfLine(i: number): number {
    return (i * PLOT_W) / Math.max(1, MAX_POINTS - 1);
  }

  private xOfCandle(i: number): number {
    const slot: number = PLOT_W / CANDLE_POINTS;
    return i * slot + slot / 2 - BODY_W / 2;
  }

  /** 右侧价格刻度：五等分，自上而下（与 Canvas 版完全一致） */
  private axisLabels(): string[] {
    const b: number[] = this.bounds();
    const out: string[] = [];
    for (let i = 0; i <= 4; i++) {
      out.push((b[1] - ((b[1] - b[0]) * i) / 4).toFixed(2));
    }
    return out;
  }

  build() {
    // 与 PriceChart 完全一致的浮层布局
    Stack({ alignContent: Alignment.TopEnd }) {
      // ===== 底层：白色画布底 + 网格 + 曲线 + 刻度 =====
      Stack({ alignContent: Alignment.TopStart }) {
        // 4 条水平网格线
        Column() {
          ForEach([0, 1, 2, 3, 4], (g: number) => {
            Column()
              .width('100%')
              .height(1)
              .backgroundColor(GRID_COLOR)
          }, (g: number) => `grid-${g}`)
        }
        .width('100%')
        .height('100%')
        .padding({ left: PAD_L, right: PAD_R, top: PAD_T, bottom: PAD_B })
        .justifyContent(FlexAlign.SpaceBetween)

        // 曲线本体：限定在绘图区容器内绝对定位
        // 注意：容器里只能挂 LineChart / CandleChart 两个 @Builder；
        // 任何多余节点（例如曾经残留的模式切换器）都会被叠进绘图区里，
        // 预览器上就会看到「图表里又多出一个 分时/K线 胶囊」。
        Stack({ alignContent: Alignment.TopStart }) {
          if (this.chartMode === 0) {
            this.LineChart()
          } else {
            this.CandleChart()
          }
        }
        .width(PLOT_W)
        .height(PLOT_H)
        .position({ x: PAD_L, y: PAD_T })
        .clip(true)

        // 右侧价格刻度：上端与网格首线对齐，下端与网格末线对齐
        Column() {
          ForEach(this.axisLabels(), (t: string, i: number) => {
            Text(t)
              .fontSize(AXIS_SIZE)
              .fontColor(AXIS_COLOR)
              .width('100%')
              .textAlign(TextAlign.End)
          }, (t: string, i: number) => `ax-${i}-${t}`)
        }
        .width('100%')
        .height('100%')
        .padding({ right: 3, top: PAD_T - 5, bottom: PAD_B - 5 })
        .justifyContent(FlexAlign.SpaceBetween)
        .hitTestBehavior(HitTestMode.None)
      }
      .width('100%')
      .height('100%')
      .backgroundColor('#FFFFFF')
      .borderRadius(12)
      .border({ width: 1, color: '#E9EBF0' })

      // ===== 左上角：只留日期（浮层，不挡手势）=====
      // 整个组件内不再叠放任何切换器控件：分时 / K线 的入口统一放在
      // TradeView 的卡片标题行右侧，图表本体只负责画图 + 日期。
      Row() {
        Text(this.progressText)
          .fontSize(9)
          .fontColor(AXIS_COLOR)
          .maxLines(1)
      }
      .alignItems(VerticalAlign.Center)
      .width('100%')
      .padding({ left: 10, top: 6 })
      .hitTestBehavior(HitTestMode.None)
    }
    .width('100%')
    .height(SIMPLE_H)
  }

  /**
   * 分时折线（线性图）。
   *
   * 只保留折线与最新价圆点：不铺渐变面积，也不画最新价参考线 ——
   * 背景保持画布本身的白色，避免大面积色块在预览器里糊成一片。
   *
   * Polyline 的 points 以所在容器为参照系，所以给它一个「绘图区大小 + 左上角 (0,0)」的
   * 容器，points 直接用 (xOfLine, yOf) 的局部坐标即可，既不用换算百分比，
   * 也不会像柱子那样因为累计宽度撑破绘图区。
   */
  @Builder
  LineChart() {
    Stack({ alignContent: Alignment.TopStart }) {
      // 折线本体：2vp 线宽，红涨绿跌
      // points 的类型是 Array<Array<number>>，即 [[x0,y0], [x1,y1], ...]，不能传字符串
      Polyline()
        .width(PLOT_W)
        .height(PLOT_H)
        .points(this.linePolygon())
        .fill(Color.Transparent)
        .stroke(this.up ? AppConfig.COLOR_UP : AppConfig.COLOR_DOWN)
        .strokeWidth(2)
        .strokeLineJoin(LineJoinStyle.Round)
        .position({ x: 0, y: 0 })

      // 最新价圆点（与 Canvas 版 arc(r=3.5) 一致）
      Column()
        .width(7)
        .height(7)
        .borderRadius(4)
        .backgroundColor(this.up ? AppConfig.COLOR_UP : AppConfig.COLOR_DOWN)
        .position({ x: this.xOfLine(this.linePoints().length - 1) - 3.5,
                    y: this.yOf(this.lastPrice()) - 3.5 })
    }
    .width(PLOT_W)
    .height(PLOT_H)
    .alignContent(Alignment.TopStart)
  }

  /**
   * 折线顶点坐标，形如 [[x0, y0], [x1, y1], ...]。
   *
   * Polyline.points 的参数类型是 Array<Array<number>>（每个元素是 [x, y] 二元组），
   * 传 "x y x y" 这种字符串会直接报 10505001 'string' is not assignable to 'any[]'。
   * 坐标以容器左上角为原点，所以直接用 xOfLine / yOf 的返回值。
   */
  private linePolygon(): number[][] {
    const pts: number[] = this.linePoints();
    const out: number[][] = [];
    for (let i = 0; i < pts.length; i++) {
      out.push([this.xOfLine(i), this.yOf(pts[i])]);
    }
    return out;
  }

  /**
   * K线蜡烛：每根由「影线 + 实体」组成，统一按「距绘图区顶部多少 vp」定位，
   * 影线和实体共用同一个 yOf 坐标系，绝不会出现两套坐标打架。
   */
  @Builder
  CandleChart() {
    Stack({ alignContent: Alignment.TopStart }) {
      ForEach(this.candles(), (c: number[], i: number) => {
        Stack({ alignContent: Alignment.TopStart }) {
          // 影线：从最高价到最低价
          Column()
            .width(1)
            .height(Math.max(1.5, Math.abs(this.yOf(c[2]) - this.yOf(c[3]))))
            .backgroundColor(c[1] >= c[0] ? AppConfig.COLOR_UP : AppConfig.COLOR_DOWN)
            .position({ x: BODY_W / 2 - 0.5, y: this.yOf(c[2]) })

          // 实体：开盘价与收盘价之间
          Column()
            .width(BODY_W)
            .height(Math.max(1.5, Math.abs(this.yOf(Math.max(c[0], c[1])) - this.yOf(Math.min(c[0], c[1])))))
            .backgroundColor(c[1] >= c[0] ? AppConfig.COLOR_UP : AppConfig.COLOR_DOWN)
            .position({ x: 0, y: this.yOf(Math.max(c[0], c[1])) })
        }
        .width(BODY_W)
        .height(PLOT_H)
        .position({ x: this.xOfCandle(i), y: 0 })
      }, (c: number[], i: number) => `cd-${i}-${c[0]}-${c[1]}`)
    }
    .width(PLOT_W)
    .height(PLOT_H)
    .alignContent(Alignment.TopStart)
  }
}
