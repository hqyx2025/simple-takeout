import { FormInput } from '../components/FormInput'
import { COLORS, FONT_SIZE, SPACING } from '../common/Constants'
import { promptCompat as promptAction, routerCompat as router } from '../common/UiNavigation'
import { AppButtonStyle, AppCardStyle, AppSearchStyle, AppTheme } from '../common/theme/AppTheme'
import { PageHeader } from '../components/PageHeader'
import { ConfirmDialog } from '../components/ConfirmDialog'
import { User, UserRole } from '../model/Models'
import { ApiResponse } from '../service/HttpClient'
import {
  AssistantAdminConfig, AssistantAdminConfigRequest, fetchAssistantAdminConfig, fetchAssistantModels,
  saveAssistantAdminConfig, testAssistantAdminConnection
} from '../service/AssistantAdminApi'

class ModelListDataSource implements IDataSource {
  private models: string[] = []
  private listeners: DataChangeListener[] = []

  totalCount(): number { return this.models.length }
  getData(index: number): string { return this.models[index] }

  registerDataChangeListener(listener: DataChangeListener): void {
    if (!this.listeners.includes(listener)) { this.listeners.push(listener) }
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    this.listeners = this.listeners.filter((item: DataChangeListener) => item !== listener)
  }

  setModels(models: string[]): void {
    this.models = models
    this.listeners.forEach((listener: DataChangeListener) => listener.onDataReloaded())
  }
}

@Entry
@Component
export struct AdminAssistantPage {
  @StorageLink('isLoggedIn') @Watch('onSessionChanged') loggedIn: boolean = false
  @StorageLink('user') @Watch('onSessionChanged') user: User = {
    id: 0, username: '未登录', avatar: '', phone: '', password: '', role: UserRole.CUSTOMER,
    balance: 0, coupons: [], orders: [], storeIds: []
  }
  @State aiEnabled: boolean = false
  @State endpoint: string = ''
  @State model: string = ''
  @State manualModel: boolean = false
  @State loadingModels: boolean = false
  @State showModels: boolean = false
  @State modelFeedback: string = ''
  @State modelQuery: string = ''
  @State models: string[] = []
  @State noMatches: boolean = false
  private modelRows: ModelListDataSource = new ModelListDataSource()
  @State apiKey: string = ''
  @State hasApiKey: boolean = false
  @State clearApiKey: boolean = false
  @State loaded: boolean = false
  @State busy: boolean = false
  @State feedback: string = ''
  @State showClearConfirm: boolean = false
  private active: boolean = false

  aboutToAppear(): void {
    this.active = true
    if (this.ensureAdmin()) {
      this.loadConfig()
    }
  }

  aboutToDisappear(): void {
    this.active = false
    this.resetModels()
    this.apiKey = ''
  }

  private onSessionChanged(): void {
    if (this.active && !this.ensureAdmin()) { this.loaded = false }
  }

  private ensureAdmin(): boolean {
    if (!this.loggedIn || this.user.role !== UserRole.ADMIN) {
      this.apiKey = ''
      router.replaceUrl({ url: 'pages/Index' })
      return false
    }
    return true
  }

  private applyConfig(config: AssistantAdminConfig): void {
    this.resetModels()
    this.aiEnabled = config.enabled
    this.endpoint = config.endpoint
    this.model = config.model
    this.hasApiKey = config.hasApiKey
    this.apiKey = ''
    this.clearApiKey = false
  }

  private async loadConfig(): Promise<void> {
    if (this.busy || !this.ensureAdmin()) { return }
    this.busy = true
    this.loaded = false
    const accountId: number = this.user.id
    const response: ApiResponse<AssistantAdminConfig> = await fetchAssistantAdminConfig()
    if (this.active && this.ensureAdmin() && this.user.id === accountId) {
      if (response.code === 200 && response.data !== undefined && response.data !== null) {
        this.applyConfig(response.data)
        this.loaded = true
        this.feedback = ''
      } else {
        this.feedback = response.message || '配置加载失败，请重试'
      }
    }
    this.busy = false
  }

  private resetModels(): void {
    this.showModels = false
    this.models = []
    this.modelRows.setModels([])
    this.modelFeedback = ''
    this.feedback = ''
  }

  private validateConfig(action: 'models' | 'save' | 'test'): boolean {
    const endpoint: string = this.endpoint.trim().replace(/\/+$/, '')
    const hasKey: boolean = this.apiKey.trim() !== '' || (this.hasApiKey && !this.clearApiKey)
    if (endpoint !== '' && (!endpoint.startsWith('https://') || /\s/.test(endpoint) ||
      (!endpoint.endsWith('/v1') && !endpoint.endsWith('/chat/completions') && !endpoint.endsWith('/responses')))) {
      promptAction.showToast({ message: '请填写以 /v1、/chat/completions 或 /responses 结尾的 HTTPS 地址', duration: 2000 })
      return false
    }
    if ((this.aiEnabled || action !== 'save') && (endpoint === '' || !hasKey)) {
      promptAction.showToast({ message: '请先填写接口地址和 API Key', duration: 2000 })
      return false
    }
    if (action !== 'models' && (this.aiEnabled || action === 'test') && this.model.trim() === '') {
      promptAction.showToast({ message: '请选择模型或手动填写模型 ID', duration: 2000 })
      return false
    }
    return true
  }

  private openModels(): void {
    this.modelQuery = ''
    this.noMatches = false
    this.modelRows.setModels(this.models)
    this.showModels = true
  }

  private async loadModels(): Promise<void> {
    if (this.busy || !this.loaded || !this.ensureAdmin() || !this.validateConfig('models')) { return }
    this.busy = true
    this.loadingModels = true
    this.resetModels()
    const accountId: number = this.user.id
    const response: ApiResponse<string[]> = await fetchAssistantModels(this.endpoint.trim(), this.apiKey.trim())
    this.busy = false
    this.loadingModels = false
    if (!this.active || !this.ensureAdmin() || this.user.id !== accountId) { return }
    if (response.code !== 200 || !Array.isArray(response.data)) {
      this.modelFeedback = response.message || '获取失败，请重试或手动填写模型 ID'
    } else if (response.data.length === 0) {
      this.modelFeedback = '暂无可用模型，请检查密钥权限或手动填写模型 ID'
    } else {
      this.models = response.data
      this.openModels()
    }
  }

  private async saveConfig(testConnection: boolean = false): Promise<void> {
    if (this.busy || !this.loaded || !this.ensureAdmin() || !this.validateConfig(testConnection ? 'test' : 'save')) { return }
    this.busy = true
    this.feedback = testConnection ? '正在保存并测试连接…' : '正在保存…'
    const accountId: number = this.user.id
    const request: AssistantAdminConfigRequest = {
      enabled: this.aiEnabled,
      endpoint: this.endpoint.trim(),
      model: this.model.trim(),
      apiKey: this.apiKey.trim(),
      clearApiKey: this.clearApiKey
    }
    const response: ApiResponse<AssistantAdminConfig> = await saveAssistantAdminConfig(request)
    // 密钥只用于本次请求，失败后也不留在输入框中。
    if (this.apiKey !== '') { this.resetModels() }
    this.apiKey = ''
    if (!this.active || !this.ensureAdmin() || this.user.id !== accountId) {
      this.busy = false
      return
    }
    if (response.code !== 200 || response.data === undefined || response.data === null) {
      this.feedback = response.message || '保存失败，请重试'
      this.busy = false
      return
    }
    this.applyConfig(response.data)
    this.feedback = '配置已保存'
    if (testConnection) {
      this.feedback = '配置已保存，正在测试连接…'
      const testResponse: ApiResponse<string> = await testAssistantAdminConnection()
      if (this.active && this.ensureAdmin() && this.user.id === accountId) {
        this.feedback = testResponse.code === 200 ? (testResponse.data || '连接成功') : '配置已保存，' + (testResponse.message || '连接测试失败')
        if (testResponse.code === 200) {
          promptAction.showToast({ message: this.feedback, duration: 1800 })
        }
      }
    } else {
      promptAction.showToast({ message: 'AI 助手配置已保存', duration: 1800 })
    }
    this.busy = false
  }

  @Builder
  ModelField() {
    Column({ space: SPACING.SM }) {
      Row({ space: SPACING.SM }) {
        Text('模型').fontSize(FONT_SIZE.MD).fontWeight(FontWeight.Medium).fontColor(AppTheme.TEXT)
        Blank()
        Button(this.loadingModels ? '获取中…' : (this.models.length ? '刷新列表' : '获取模型列表'))
          .attributeModifier(new AppButtonStyle()).height(AppTheme.TOUCH_SIZE)
          .fontColor(AppTheme.ACCENT).backgroundColor(AppTheme.ACCENT_SOFT)
          .enabled(!this.busy).id('admin-assistant-fetch-models')
          .onClick(() => { this.loadModels() })
        Button(this.manualModel ? '完成输入' : '手动填写')
          .attributeModifier(new AppButtonStyle()).height(AppTheme.TOUCH_SIZE)
          .fontColor(AppTheme.TEXT).backgroundColor(AppTheme.INPUT)
          .enabled(!this.busy).id('admin-assistant-model-mode')
          .onClick(() => { this.manualModel = !this.manualModel })
      }.width('100%')
      if (this.manualModel) {
        FormInput({ label: '模型 ID', value: this.model,
          placeholder: '请输入服务商提供的模型 ID', maxLength: 128, isEnabled: !this.busy,
          fieldId: 'admin-assistant-model', required: this.aiEnabled,
          onChange: (value: string) => { this.model = value; this.feedback = '' }
        }).width('100%')
      } else if (this.model !== '' || this.models.length > 0) {
        Row({ space: SPACING.SM }) {
          Text(this.model || '请选择模型').fontSize(FONT_SIZE.LG)
            .fontColor(this.model ? AppTheme.TEXT : AppTheme.MUTED).layoutWeight(1)
          Image($r('app.media.chevron_down_icon')).width(SPACING.LG).height(SPACING.LG)
        }.width('100%').constraintSize({ minHeight: AppTheme.CONTROL_HEIGHT }).padding(SPACING.MD)
        .backgroundColor(AppTheme.INPUT).borderRadius(AppTheme.CONTROL_RADIUS)
        .border({ width: 1, color: AppTheme.CONTROL_BORDER })
        .enabled(!this.busy).id('admin-assistant-model')
        .onClick(() => {
          if (this.models.length) { this.openModels() }
          else { this.loadModels() }
        })
      }
      if (this.modelFeedback !== '') {
        Text(this.modelFeedback).fontSize(FONT_SIZE.SM).fontColor(AppTheme.ERROR)
          .width('100%').id('admin-assistant-model-feedback')
      }
    }.width('100%')
  }

  @Builder
  ModelSheet() {
    Column({ space: SPACING.MD }) {
      Search({ value: this.modelQuery, placeholder: '搜索模型 ID' })
        .attributeModifier(new AppSearchStyle()).width('100%').id('admin-assistant-search-model')
        .onChange((value: string) => {
          this.modelQuery = value
          const query: string = value.trim().toLowerCase()
          const visible: string[] = this.models.filter((id: string): boolean => id.toLowerCase().includes(query))
          this.noMatches = visible.length === 0
          this.modelRows.setModels(visible)
        })
      if (this.noMatches) {
        Text('没有匹配的模型').fontSize(FONT_SIZE.MD).fontColor(AppTheme.MUTED)
      }
      List({ space: SPACING.XS }) {
        LazyForEach(this.modelRows, (id: string) => {
          ListItem() {
            Row({ space: SPACING.SM }) {
              Text(id).layoutWeight(1).fontSize(FONT_SIZE.LG)
                .fontColor(this.model === id ? AppTheme.ACCENT : AppTheme.TEXT)
              if (this.model === id) {
                Text('已选').fontSize(FONT_SIZE.SM).fontColor(AppTheme.ACCENT)
              }
            }.width('100%').constraintSize({ minHeight: AppTheme.CONTROL_HEIGHT }).padding(SPACING.MD)
            .borderRadius(AppTheme.CONTROL_RADIUS)
            .backgroundColor(this.model === id ? AppTheme.ACCENT_SOFT : AppTheme.CARD)
            .onClick(() => {
              this.model = id
              this.manualModel = false
              this.feedback = ''
              this.showModels = false
            })
          }
        }, (id: string): string => id)
      }.width('100%').layoutWeight(1).id('admin-assistant-model-list')
    }.width('100%').height('100%').padding(SPACING.LG)
  }

  build() {
    Stack() {
      Column() {
        PageHeader({
          title: 'AI 助手设置', showBack: true, backId: 'admin-assistant-back',
          onBack: () => { router.back() }
        })
        Scroll() {
          Column({ space: SPACING.LG }) {
            if (!this.loaded) {
              Text(this.busy ? '正在读取服务端配置…' : this.feedback)
                .fontSize(FONT_SIZE.MD).fontColor(COLORS.TEXT_SECONDARY).width('100%')
                .id('admin-assistant-load-status')
              Button('重新加载')
                .attributeModifier(new AppButtonStyle()).height(44).enabled(!this.busy)
                .id('admin-assistant-reload').onClick(() => { this.loadConfig() })
            } else {
              Column({ space: SPACING.MD }) {
                Row({ space: SPACING.MD }) {
                  Column({ space: SPACING.XS }) {
                    Text('启用 AI 问答').fontSize(FONT_SIZE.LG).fontWeight(FontWeight.Bold).fontColor(AppTheme.TEXT)
                    Text('由服务端调用管理员配置的 API')
                      .fontSize(FONT_SIZE.SM).fontColor(AppTheme.MUTED)
                  }.layoutWeight(1).alignItems(HorizontalAlign.Start)
                  Toggle({ type: ToggleType.Switch, isOn: this.aiEnabled })
                    .selectedColor(AppTheme.PRIMARY).enabled(!this.busy)
                    .id('admin-assistant-enabled')
                    .onChange((value: boolean) => { this.aiEnabled = value })
                }.width('100%')
                Text('默认使用 Chat Completions。使用 Responses 时，请填写以 /responses 结尾的地址。')
                  .fontSize(FONT_SIZE.SM).fontColor(AppTheme.MUTED).width('100%')
              }.attributeModifier(new AppCardStyle()).padding(SPACING.LG).width('100%')

              Column({ space: SPACING.MD }) {

                FormInput({ label: '接口地址',
                  value: this.endpoint,
                  placeholder: 'https://api.example.com/v1',
                  maxLength: 500,
                  isEnabled: !this.busy,
                  fieldId: 'admin-assistant-endpoint',
                  onChange: (value: string) => { this.endpoint = value; this.resetModels() },
                  required: true }).width('100%')
                FormInput({ label: 'API Key',
                  value: this.apiKey,
                  placeholder: this.hasApiKey ? '输入新密钥以替换，留空保留' : '请输入 API Key',
                  inputType: InputType.Password,
                  maxLength: 4096,
                  isEnabled: !this.busy,
                  fieldId: 'admin-assistant-api-key',
                  onChange: (value: string) => {
                    this.apiKey = value
                    this.resetModels()
                    if (value.trim() !== '') { this.clearApiKey = false }
                  },
                  showPassword: false }).width('100%')
                Text(this.clearApiKey ? '待清除密钥，保存后生效' : (this.apiKey.trim() !== '' ?
                  '获取模型不会保存密钥，保存配置后输入框会清空。' :
                  (this.hasApiKey ? '服务端已保存密钥，更换地址时请重新填写。' : '密钥仅由服务端使用，设备不缓存。')))
                  .fontSize(FONT_SIZE.SM).fontColor(this.clearApiKey ? COLORS.ERROR : AppTheme.MUTED)
                  .width('100%').id('admin-assistant-key-status')
                if (this.hasApiKey) {
                  Button(this.clearApiKey ? '取消清除密钥' : '清除已保存密钥')
                    .attributeModifier(new AppButtonStyle()).height(44).width('100%')
                    .fontColor(COLORS.ERROR).backgroundColor(COLORS.ERROR_LIGHT)
                    .enabled(!this.busy).id('admin-assistant-clear-key')
                    .onClick(() => {
                      if (this.clearApiKey) { this.clearApiKey = false }
                      else { this.showClearConfirm = true }
                    })
                }
                this.ModelField()
              }.attributeModifier(new AppCardStyle()).padding(SPACING.LG).width('100%')

              Column({ space: SPACING.MD }) {
                Button('保存并测试连接')
                  .attributeModifier(new AppButtonStyle()).height(48).width('100%')
                  .fontColor(AppTheme.ACCENT).backgroundColor(AppTheme.ACCENT_SOFT)
                  .enabled(!this.busy).id('admin-assistant-test')
                  .onClick(() => { this.saveConfig(true) })
                Text('测试会先保存当前配置，再由服务端请求 API；测试请求可能产生服务商费用。')
                  .fontSize(FONT_SIZE.SM).fontColor(AppTheme.MUTED).width('100%')
                if (this.feedback !== '') {
                  Text(this.feedback).fontSize(FONT_SIZE.SM).fontColor(AppTheme.MUTED)
                    .width('100%').id('admin-assistant-feedback')
                }
              }.width('100%')
            }
          }.width('100%').alignItems(HorizontalAlign.Start)
          .padding({ left: SPACING.LG, right: SPACING.LG, top: SPACING.LG, bottom: SPACING.XL })
        }.width('100%').layoutWeight(1).align(Alignment.Top).scrollBar(BarState.Off)

        Column() {
          Button(this.busy ? '处理中…' : '保存配置')
            .attributeModifier(new AppButtonStyle()).height(AppTheme.CONTROL_HEIGHT).width('100%')
            .enabled(this.loaded && !this.busy).id('admin-assistant-save')
            .onClick(() => { this.saveConfig() })
        }.width('100%').padding({ left: SPACING.LG, right: SPACING.LG, top: SPACING.MD, bottom: SPACING.XL })
        .backgroundColor(AppTheme.PAGE).border({ width: { top: 1 }, color: AppTheme.BORDER })
      }.width('100%').height('100%').backgroundColor(AppTheme.PAGE)

      if (this.showClearConfirm) {
        ConfirmDialog({
          title: '清除 API Key',
          content: '清除密钥会关闭 AI 问答，保存配置后生效。确定清除吗？',
          confirmText: '确认清除', cancelText: '取消',
          onConfirm: () => {
            this.showClearConfirm = false
            this.resetModels()
            this.clearApiKey = true
            this.apiKey = ''
            this.aiEnabled = false
          },
          onCancel: () => { this.showClearConfirm = false }
        })
      }
    }.width('100%').height('100%')
    .bindSheet($$this.showModels, this.ModelSheet(), {
      height: SheetSize.LARGE, preferType: SheetType.BOTTOM,
      title: { title: '选择模型' }, showClose: true, dragBar: true,
      backgroundColor: AppTheme.CARD,
      radius: { topLeft: AppTheme.SHEET_RADIUS, topRight: AppTheme.SHEET_RADIUS }
    })
  }
}
