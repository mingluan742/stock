import { AppConfig } from '../config/AppConfig';
import { AiService } from '../services/AiService';

/**
 * 模型设置（明亮主题）。
 *
 * 只接智谱 GLM-4.7-Flash：地址与模型名都由 AiService 固定，页面不再暴露，
 * 用户唯一需要填的是自己的 API Key。这样少两个容易填错的输入框，
 * 也避免有人把 Key 贴到别家的地址上导致 401 排查不出来的情况。
 */
@Component
export struct SettingsView {
  /** 返回上一级 */
  onBack: () => void = () => {};

  @State keyText: string = '';
  @State tip: string = '';
  @State tipOk: boolean = true;
  /** 测试连接中：按钮禁用，防重复点击 */
  @State testing: boolean = false;

  aboutToAppear(): void {
    this.keyText = AiService.settings.key;
  }

  save(): void {
    AiService.save(AiService.DEFAULT_URL, AiService.DEFAULT_MODEL, this.keyText);
    this.tipOk = true;
    if (this.keyText.trim() === '') {
      this.tip = '已保存，但未填 Key，复盘页将使用离线规则点评';
    } else {
      this.tip = '已保存，去结算页试试 AI 复盘';
    }
  }

  clearKey(): void {
    this.keyText = '';
    AiService.save(AiService.DEFAULT_URL, AiService.DEFAULT_MODEL, '');
    this.tipOk = true;
    this.tip = '已清除 Key';
  }

  /**
   * 测试连接：用当前 Key 向智谱发一次最小请求。
   *
   * 填完只保存不验证的话，要等打完一局进结算页才知道通不通。
   * 这里只发一句「你好」，几乎不消耗额度，就能确认 Key 是否有效。
   * 失败原因原样带出：401 是 Key 错，429 是限流或额度用完，超时是网络问题。
   */
  async testConnection(): Promise<void> {
    if (this.testing) {
      return;
    }
    if (this.keyText.trim() === '') {
      this.tipOk = false;
      this.tip = '请先填写你的智谱 API Key';
      return;
    }
    this.testing = true;
    this.tipOk = true;
    this.tip = '正在测试连接…';
    try {
      AiService.save(AiService.DEFAULT_URL, AiService.DEFAULT_MODEL, this.keyText);
      const reply: string = await AiService.chat([
        { role: 'user', content: '你好，请只回复「连接正常」四个字。' }
      ]);
      this.tipOk = true;
      this.tip = `连接成功：${reply.substring(0, 20)}`;
    } catch (err) {
      const e = err as Error;
      this.tipOk = false;
      this.tip = `连接失败：${e.message}`;
    }
    this.testing = false;
  }

  build() {
    Column() {
      // 顶栏
      Row() {
        Text('‹')
          .fontSize(AppConfig.FS_DISPLAY)
          .fontColor(AppConfig.GRAY_SECONDARY)
          .width(26)
          .textAlign(TextAlign.Center)
          .onClick(() => {
            this.onBack();
          })
        Text('模型设置')
          .fontSize(AppConfig.FS_NUM)
          .fontWeight(FontWeight.Bold)
          .fontColor(AppConfig.LIGHT_TEXT)
          .margin({ left: 4 })
      }
      .width('100%')
      .padding({ left: 16, right: 20, top: 16 })

      Scroll() {
        Column() {
          Text('填写你自己的智谱 API Key，结算页就能生成个性化的复盘点评。')
            .fontSize(AppConfig.FS_CAPTION)
            .fontColor(AppConfig.LIGHT_SUB)
            .lineHeight(18)
            .width('100%')
            .margin({ top: 16 })

          // 当前使用的模型（固定，不可选）
          Row() {
            Text('当前模型')
              .fontSize(AppConfig.FS_CAPTION)
              .fontColor(AppConfig.LIGHT_SUB)
            Text('GLM-4.7-Flash')
              .fontSize(AppConfig.FS_CAPTION)
              .fontColor(AppConfig.LIGHT_ACCENT)
              .backgroundColor(AppConfig.LIGHT_GOLD_BG)
              .border({ width: 1, color: AppConfig.LIGHT_GOLD_LINE })
              .borderRadius(AppConfig.RADIUS_SM)
              .padding({ left: 8, right: 8, top: 4, bottom: 4 })
              .margin({ left: 8 })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          .margin({ top: 16 })

          // API Key
          Column() {
            Text('API Key')
              .fontSize(AppConfig.FS_CAPTION)
              .fontColor(AppConfig.LIGHT_SUB)
            TextInput({ text: this.keyText, placeholder: '去 bigmodel.cn 创建，形如 abcd1234.efgh5678' })
              .type(InputType.Password)
              .fontSize(AppConfig.FS_BODY)
              .height(42)
              .fontColor(AppConfig.LIGHT_TEXT)
              .placeholderColor(AppConfig.GRAY_TERTIARY)
              .backgroundColor(AppConfig.FILL)
              .borderRadius(AppConfig.RADIUS_MD)
              .margin({ top: 6 })
              .onChange((v: string) => {
                this.keyText = v;
              })
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .margin({ top: 16 })

          if (this.tip !== '') {
            Text(this.tip)
              .fontSize(AppConfig.FS_CAPTION)
              .fontColor(this.tipOk ? AppConfig.LIGHT_ACCENT : AppConfig.COLOR_UP)
              .margin({ top: 12 })
              .width('100%')
          }

          Row({ space: 10 }) {
            Button('保存')
              .layoutWeight(1)
              .height(46)
              .fontSize(AppConfig.FS_TITLE)
              .backgroundColor(AppConfig.LIGHT_ACCENT)
              .fontColor(AppConfig.LIGHT_CARD)
              .onClick(() => {
                this.save();
              })
            Button('清除 Key')
              .layoutWeight(1)
              .height(46)
              .fontSize(AppConfig.FS_BODY)
              .backgroundColor(AppConfig.LINE)
              .fontColor(AppConfig.GRAY_SECONDARY)
              .onClick(() => {
                this.clearKey();
              })
          }
          .width('100%')
          .margin({ top: 22 })

          // 测试连接：填完当场确认 Key 是否有效
          Button(this.testing ? '测试中…' : '测试连接')
            .width('100%')
            .height(44)
            .fontSize(AppConfig.FS_BODY)
            .backgroundColor(AppConfig.LIGHT_CARD)
            .fontColor(this.testing ? AppConfig.GRAY_TERTIARY : AppConfig.LIGHT_TEXT)
            .border({ width: 1, color: AppConfig.LIGHT_LINE })
            .enabled(!this.testing)
            .margin({ top: 10 })
            .onClick(() => {
              this.testConnection();
            })

          Column() {
            Text('说明')
              .fontSize(AppConfig.FS_CAPTION)
              .fontColor(AppConfig.LIGHT_TEXT)
            Text('· Key 只保存在本机，不会上传到任何第三方服务器\n· 未填 Key 时，复盘页用离线规则生成点评（不联网）\n· 模型请求失败会自动退回离线规则，不会留白\n· 模型固定为智谱 GLM-4.7-Flash（免费档），不需要另外配置地址')
              .fontSize(AppConfig.FS_CAPTION)
              .fontColor(AppConfig.GRAY_TERTIARY)
              .lineHeight(19)
              .margin({ top: 8 })
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .padding(14)
          .margin({ top: 22, bottom: 24 })
          .backgroundColor(AppConfig.LIGHT_CARD)
          .borderRadius(AppConfig.RADIUS_MD)
        }
        .width('100%')
        .padding({ left: 24, right: 24 })
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(AppConfig.LIGHT_BG)
  }
}
