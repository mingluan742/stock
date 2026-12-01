import { AppConfig } from '../config/AppConfig';

/** 图表最多同时显示的样本数（超出后向左滚动） */
const MAX_POINTS: number = 60;
/** K线视口显示的蜡烛根数 */
const CANDLE_POINTS: number = 42;
/** 图表高度：与最初版本保持一致 */
const CHART_H: number = 176;

/**
 * 行情图表：分时折线 / K线蜡烛两种模式（Canvas 绘制）。
 *
 * 视觉与最初版本完全一致，不做任何改动：
 * 176vp 高的画布，进度文字、模式切换器、时间轴提示都是浮在画布上的浮层，
 * 所以画布内部必须留出左右上下的空白（padL / padR / padT / padB），
 * 曲线只画在空出来的区域里，浮层才压不住数据。
 */
@Component
export struct PriceChart {
  /**
   * 价格序列（升序，最后一个是当前价）。
   * 注意：ArkTS 规定 @Prop 的数组 / 对象类型必须由父组件传入，不能写初始值，
   * 否则编译与预览器都会直接报错。这里只声明类型，取值前统一用 pricesOf() 兜底。
   */
  @Prop prices: number[];
  /** 当前涨跌方向，决定折线配色 */
  @Prop up: boolean = true;
  /**
   * 模式：0 = 分时线，1 = K线。
   * 挂 @Watch 的原因见 onChartModeChange()。
   */
  @Prop @Watch('onChartModeChange') chartMode: number = 0;
  /** 顶部进度文字 */
  @Prop progressText: string = '';
  /** 顶部年代文字（可为空） */
  @Prop eraText: string = '';
  /** 切换模式回调 */
  onModeChange: (mode: number) => void = () => {};
  /** 组件就绪后把自己回传给父组件，父组件用它触发重绘 */
  onReady: (ref: PriceChart) => void = () => {};

  private ctx: CanvasRenderingContext2D = new CanvasRenderingContext2D(
    new RenderingContextSettings(true));

  /** 取价格序列，未传入时返回空数组，避免 undefined 上调用 .length 崩溃 */
  private pricesOf(): number[] {
    return this.prices === undefined ? [] : this.prices;
  }

  /** 确定性小抖动（0~1），保证同一根蜡烛重绘时高低点不变 */
  jitter(i: number): number {
    const v: number = Math.sin((i + 1) * 12.9898) * 43758.5453;
    return v - Math.floor(v);
  }

  /**
   * 外部数据更新后由父组件调用重绘。
   * （价格序列是父组件 push 进同一个数组的，引用没变，@Watch 收不到，只能显式调。）
   */
  redraw(): void {
    this.drawChart();
  }

  /**
   * 切换 K线 / 分时后重绘。
   *
   * 不能让父组件写完 chartMode 就地调 redraw()：@Prop 的赋值不会同步落到
   * 子组件实例，那一刻这里读到的还是旧值。行情在跑时看不太出来（下一根
   * K 线会自动重画），但一暂停就暴露了 —— 点「K线」毫无反应。
   * @Watch 在属性真正更新之后才触发，读到的一定是新值。
   */
  onChartModeChange(): void {
    this.drawChart();
  }

  aboutToAppear(): void {
    this.onReady(this);
  }

  /** Canvas 绘制：网格 + 按模式画分时或K线 */
  drawChart(): void {
    const c = this.ctx;
    const w: number = c.width;
    const h: number = c.height;
    if (w <= 0 || h <= 0) {
      return;
    }
    const padL: number = 6;
    const padR: number = 44;
    const padT: number = 8;
    const padB: number = 8;
    const plotW: number = w - padL - padR;
    const plotH: number = h - padT - padB;
    c.clearRect(0, 0, w, h);

    // 网格（两种模式共用）
    c.strokeStyle = '#E6E9EF';
    c.lineWidth = 1;
    for (let i = 0; i <= 4; i++) {
      const gy: number = padT + (plotH * i) / 4;
      c.beginPath();
      c.moveTo(padL, gy);
      c.lineTo(padL + plotW, gy);
      c.stroke();
    }

    if (this.pricesOf().length < 2) {
      return;
    }
    if (this.chartMode === 0) {
      this.drawLineChart(padL, padT, plotW, plotH);
    } else {
      this.drawCandleChart(padL, padT, plotW, plotH);
    }
  }

  /** 右侧价格刻度轴 */
  drawAxis(minP: number, maxP: number, padT: number, plotH: number): void {
    const c = this.ctx;
    const w: number = c.width;
    c.font = '9px sans-serif';
    c.fillStyle = '#9AA0A9';
    c.textAlign = 'right';
    for (let i = 0; i <= 4; i++) {
      const price: number = maxP - ((maxP - minP) * i) / 4;
      const y: number = padT + (plotH * i) / 4;
      c.fillText(price.toFixed(2), w - 3, y + 3);
    }
    c.textAlign = 'left';
  }

  /** 最新价虚线参考线 */
  drawLatestLine(price: number, minP: number, maxP: number, padT: number, plotH: number,
    padL: number, plotW: number): void {
    const c = this.ctx;
    const span: number = maxP - minP;
    if (span <= 0) {
      return;
    }
    const y: number = padT + ((maxP - price) / span) * plotH;
    c.setLineDash([3, 3]);
    c.strokeStyle = 'rgba(212,163,75,0.85)';
    c.lineWidth = 1;
    c.beginPath();
    c.moveTo(padL, y);
    c.lineTo(padL + plotW, y);
    c.stroke();
    c.setLineDash([]);
  }

  /** 分时折线 + 渐变面积 */
  drawLineChart(padL: number, padT: number, plotW: number, plotH: number): void {
    const c = this.ctx;
    const src: number[] = this.pricesOf();
    const n: number = src.length;
    const pts: number[] = n > MAX_POINTS ? src.slice(n - MAX_POINTS) : src;
    const m: number = pts.length;
    let minP: number = pts[0];
    let maxP: number = pts[0];
    for (const p of pts) {
      if (p < minP) {
        minP = p;
      }
      if (p > maxP) {
        maxP = p;
      }
    }
    let range: number = maxP - minP;
    if (range < maxP * 0.001) {
      range = Math.max(0.01, maxP * 0.001);
    }
    minP -= range * 0.12;
    maxP += range * 0.12;
    const span: number = maxP - minP;
    const stepX: number = plotW / (MAX_POINTS - 1);
    this.drawAxis(minP, maxP, padT, plotH);
    this.drawLatestLine(pts[m - 1], minP, maxP, padT, plotH, padL, plotW);
    const up: boolean = this.up;
    const lineColor: string = up ? AppConfig.COLOR_UP : AppConfig.COLOR_DOWN;
    const topColor: string = up ? 'rgba(230,69,69,0.18)' : 'rgba(46,158,91,0.18)';
    const bottomColor: string = up ? 'rgba(230,69,69,0.01)' : 'rgba(46,158,91,0.01)';

    // 面积填充
    c.beginPath();
    for (let i = 0; i < m; i++) {
      const x: number = padL + i * stepX;
      const y: number = padT + ((maxP - pts[i]) / span) * plotH;
      if (i === 0) {
        c.moveTo(x, y);
      } else {
        c.lineTo(x, y);
      }
    }
    c.lineTo(padL + (m - 1) * stepX, padT + plotH);
    c.lineTo(padL, padT + plotH);
    c.closePath();
    const grad: CanvasGradient = c.createLinearGradient(0, padT, 0, padT + plotH);
    grad.addColorStop(0, topColor);
    grad.addColorStop(1, bottomColor);
    c.fillStyle = grad;
    c.fill();

    // 折线
    c.beginPath();
    for (let i = 0; i < m; i++) {
      const x: number = padL + i * stepX;
      const y: number = padT + ((maxP - pts[i]) / span) * plotH;
      if (i === 0) {
        c.moveTo(x, y);
      } else {
        c.lineTo(x, y);
      }
    }
    c.strokeStyle = lineColor;
    c.lineWidth = 2;
    c.stroke();

    // 最新点
    const lx: number = padL + (m - 1) * stepX;
    const ly: number = padT + ((maxP - pts[m - 1]) / span) * plotH;
    c.beginPath();
    c.arc(lx, ly, 3.5, 0, Math.PI * 2);
    c.fillStyle = lineColor;
    c.fill();
  }

  /** K线蜡烛：开盘=上一根收盘，高低点由波动幅度决定 */
  drawCandleChart(padL: number, padT: number, plotW: number, plotH: number): void {
    const c = this.ctx;
    const src: number[] = this.pricesOf();
    const n: number = src.length;
    const pts: number[] = n > CANDLE_POINTS ? src.slice(n - CANDLE_POINTS) : src;
    const m: number = pts.length;
    const opens: number[] = [];
    const closes: number[] = [];
    const highs: number[] = [];
    const lows: number[] = [];
    for (let i = 0; i < m; i++) {
      const close: number = pts[i];
      const open: number = i === 0 ? close : pts[i - 1];
      const amp: number = Math.abs(close - open);
      const extra: number = Math.max(amp * 0.35, close * 0.0012);
      opens.push(open);
      closes.push(close);
      highs.push(Math.max(open, close) + extra * (0.4 + this.jitter(i)));
      lows.push(Math.min(open, close) - extra * (0.4 + this.jitter(i + 31)));
    }
    let minP: number = lows[0];
    let maxP: number = highs[0];
    for (let i = 0; i < m; i++) {
      if (lows[i] < minP) {
        minP = lows[i];
      }
      if (highs[i] > maxP) {
        maxP = highs[i];
      }
    }
    let range: number = maxP - minP;
    if (range < maxP * 0.001) {
      range = Math.max(0.01, maxP * 0.001);
    }
    minP -= range * 0.08;
    maxP += range * 0.08;
    const span: number = maxP - minP;
    this.drawAxis(minP, maxP, padT, plotH);
    this.drawLatestLine(closes[m - 1], minP, maxP, padT, plotH, padL, plotW);
    const slot: number = plotW / CANDLE_POINTS;
    const bodyW: number = Math.max(2.5, slot * 0.62);

    for (let i = 0; i < m; i++) {
      const cx: number = padL + (i + 0.5) * slot;
      const yH: number = padT + ((maxP - highs[i]) / span) * plotH;
      const yL: number = padT + ((maxP - lows[i]) / span) * plotH;
      const yO: number = padT + ((maxP - opens[i]) / span) * plotH;
      const yC: number = padT + ((maxP - closes[i]) / span) * plotH;
      // 中国配色：收盘 >= 开盘 为涨（红）
      const rise: boolean = closes[i] >= opens[i];
      const color: string = rise ? AppConfig.COLOR_UP : AppConfig.COLOR_DOWN;
      // 影线
      c.strokeStyle = color;
      c.lineWidth = 1;
      c.beginPath();
      c.moveTo(cx, yH);
      c.lineTo(cx, yL);
      c.stroke();
      // 实体（阳线红、阴线绿，统一实心，小尺寸下更清晰）
      const top: number = Math.min(yO, yC);
      const bodyH: number = Math.max(1.5, Math.abs(yC - yO));
      c.fillStyle = color;
      c.fillRect(cx - bodyW / 2, top, bodyW, bodyH);
    }
  }

  build() {
    // 最初版本的浮层布局：一整个 Stack，三层浮层压在同一张画布上
    Stack({ alignContent: Alignment.TopEnd }) {
      Canvas(this.ctx)
        .width('100%')
        .height(CHART_H)
        .backgroundColor('#FFFFFF')
        .borderRadius(12)
        .border({ width: 1, color: '#E9EBF0' })
        .onReady(() => {
          this.drawChart();
        })

      // 左上角：只留日期
      // 模式切换器已经搬到卡片标题行右侧，这里不再叠放控件，
      // 右上角最高价刻度就不会被胶囊挡住。
      Row() {
        Text(this.progressText)
          .fontSize(9)
          .fontColor('#9AA0A9')
          .maxLines(1)
      }
      .alignItems(VerticalAlign.Center)
      .width('100%')
      .padding({ left: 10, top: 6 })
      .hitTestBehavior(HitTestMode.None)
    }
    .width('100%')
    .height(CHART_H)
  }
}
