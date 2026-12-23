import { SearchStoreDataSource } from '../../model/SearchStoreDataSource'
import { RemoteState } from '../RemoteState'
import { getAuthSessionEpoch } from '../../service/HttpClient'
import { fetchSpecialGoodsResultApi, fetchSeckillsResultApi, fetchBannersResultApi, fetchAnnouncementsResultApi } from '../../service/api/CatalogApi'
import { AppButtonStyle, AppRefreshStyle, AppTheme } from '../../common/theme/AppTheme'
/**
 * 主页面 - 简单外卖App
 * 包含：搜索栏、分类导航、店铺列表、店铺详情、购物车、订单列表、个人中心、底部Tab导航
 */
import { Category, StoreItem, SpecialGoodsItem, SeckillItem, Address, Banner, Announcement, User, UserRole } from '../../model/Models'
import { syncCategoriesFromServer, syncStoresFromServer } from '../../service/AppStorageManager'

import { FloatingTabBarTheme } from '../../common/theme/FloatingTabBarTheme'
import { COLORS, SPACING, FONT_SIZE, BORDER_RADIUS, formatSales, merchantImageSource, DEFAULT_MERCHANT_IMAGE, MODULE_COLOR, MODULE_BG, accentFg, accentIndexFromText, categoryIcon, DELIVERY_RANGE } from '../../common/Constants'

import { RatingStars } from '../../components/RatingStars'

import { PageHeader } from '../../components/PageHeader'
import { promptCompat as promptAction, routerCompat as router } from '../../common/UiNavigation'
import { logError } from '../../service/AppLogger'

import { HomeTheme } from '../../common/theme/HomeTheme'
import { BreakpointSystem } from '../../common/utils/BreakpointSystem'

import { AppMotion } from '../../common/theme/AppMotion'
import { common } from '@kit.AbilityKit'
import { display } from '@kit.ArkUI'
import { RecommendedStoreCardHost } from './RecommendedStoreCardHost'
import { canDeliverTo, hasLocatedAddress, storeDeliveryText } from '../../common/StorePresentation'

const HOME_REFRESH_WINDOW_MS: number = 5000
// Leave one of the backend's four cold-cache loader slots available for other traffic.
const HOME_PARALLEL_REQUESTS: number = 3

class HomeRefreshSection {
  pending: Promise<void> | null = null
  successAt: number = -1
  failed: boolean = false
}

// 定义快捷入口和订单Tab的数据类型，解决 arkts-no-untyped-obj-literals 错误
class QuickEntryItem {
  icon: Resource = $r('app.media.home_bowl')
  title: string = ''

  static create(icon: Resource, title: string): QuickEntryItem {
    let item = new QuickEntryItem()
    item.icon = icon
    item.title = title
    return item
  }
}

@Component
export struct HomePage {
  @Prop bottomInset: number = 0
  @StorageLink('appReduceMotion') reduceMotion: boolean = false
  @State bannerVisible: boolean = false
  @StorageLink('categoryList') categories: Category[] = []
  @StorageLink('isLoggedIn') @Watch('onLoginStateChange') loggedIn: boolean = false
  @State specialGoods: SpecialGoodsItem[] = []
  @State banners: Banner[] = []
  @State announcements: Announcement[] = []
  @State selectedAnnouncement: Announcement | null = null
  @State showAnnouncementSheet: boolean = false
  // 限时秒杀（服务端时间窗口内且有剩余名额的秒杀）
  @State seckills: SeckillItem[] = []
  // 秒杀倒计时秒表：每秒 +1，与实际剩余时间相减得到实时剩余（避免每个卡片各自起定时器）
  @State seckillTick: number = 0
  private seckillTimer: number = -1
  private seckillPausedAt: number = 0
  @Prop @Watch('onPageVisibilityChange') pageVisible: boolean = true
  @State searchText: string = ''
  @State currentCategory: number = 0
  @State isRefreshing: boolean = false
  @State specialLoading: boolean = false
  @StorageLink('currentAddress') @Watch('onCurrentAddressChange') currentAddress: Address | null = null
  @StorageLink('addressSyncState') addressSyncState: string = 'idle'
  @State isHeaderVisible: boolean = false
  @State catalogMode: number = 0
  @State catalogCount: number = 0
  @State catalogLoading: boolean = false
  @State deliverableOnly: boolean = false
  private catalog: StoreItem[] = []
  private storeRows: SearchStoreDataSource = new SearchStoreDataSource()
  private readonly catalogLabels: string[] = [`附近 ${DELIVERY_RANGE.NEARBY_KM} 公里`, '高分店铺', '全部店铺']
  @State homeGridColumns: number = 2
  private homeBreakpoint: BreakpointSystem = new BreakpointSystem()
  private homeActive: boolean = false
  private homeEpoch: number = -1
  private activeRequests: number = 0
  private waitingRequests: (() => void)[] = []
  private locationKey: string = ''
  private locationVersion: number = 0
  private categoriesRequest: HomeRefreshSection = new HomeRefreshSection()
  private bannersRequest: HomeRefreshSection = new HomeRefreshSection()
  private announcementsRequest: HomeRefreshSection = new HomeRefreshSection()
  private storesRequest: HomeRefreshSection = new HomeRefreshSection()
  private specialRequest: HomeRefreshSection = new HomeRefreshSection()
  private seckillsRequest: HomeRefreshSection = new HomeRefreshSection()
  // 隐私政策同意改由独立页面 pages/ConsentPage 承载（见该文件注释），首页不再内嵌同意弹窗
  onStoreClick: (store: StoreItem) => void = () => {}
  onNavigateLogin: () => void = () => {}
  onNavigateLocationLogin: () => void = () => {}

  onLoginStateChange(): void {
    if (this.loggedIn) {
      this.refreshHomeData()
    } else {
      this.deliverableOnly = false
      this.homeEpoch = -1
      this.resetHomeSections()
      this.resetLocationSections()
      this.updateRefreshState()
    }
  }

  onCurrentAddressChange(): void {
    if (!hasLocatedAddress(this.currentAddress)) { this.deliverableOnly = false }
    this.refreshHomeData(false, true)
  }

  onPageVisibilityChange(): void {
    if (this.pageVisible) {
      this.startSeckillTicker()
      this.refreshHomeData()
    } else {
      this.stopSeckillTicker()
      this.updateRefreshState()
    }
  }

  private refreshStores(force: boolean): void {
    this.refreshSection<boolean>(this.storesRequest, force, true,
      async (canApply: () => boolean): Promise<boolean | null> => await syncStoresFromServer(canApply) ? true : null,
      (_result: boolean) => {
        this.catalog = AppStorage.get<StoreItem[]>('allStores') ?? []
        this.updateCatalog()
      })
  }

  private updateCatalog(): void {
    let visible: StoreItem[] = this.catalog
    if (this.catalogMode === 0) {
      visible = this.catalog.filter((store: StoreItem): boolean => {
        const distance: number = store.distanceKm ?? -1
        return distance >= 0 && distance <= DELIVERY_RANGE.NEARBY_KM
      }).sort((a: StoreItem, b: StoreItem): number => (a.distanceKm ?? 0) - (b.distanceKm ?? 0))
    } else if (this.catalogMode === 1) {
      visible = this.catalog.filter((store: StoreItem): boolean => (store.ratingCount ?? 0) > 0 && store.rating >= 4)
        .sort((a: StoreItem, b: StoreItem): number => b.rating - a.rating ||
          (b.ratingCount ?? 0) - (a.ratingCount ?? 0) || a.id - b.id)
    }
    if (this.deliverableOnly && hasLocatedAddress(this.currentAddress)) {
      visible = visible.filter((store: StoreItem): boolean => canDeliverTo(store, this.currentAddress))
    }
    this.storeRows.setData(visible)
    this.catalogCount = visible.length
  }

  // 首页定位栏只展示“市 + 区/县/旗”，完整地址仍保留在 currentAddress 中供结算和配送使用
  private getCityDistrict(address: string): string {
    const compactAddress: string = address.replace(/\s+/g, '').replace(/^中国/, '')
    if (compactAddress === '') {
      return ''
    }
    const cityMatch = compactAddress.match(/([^省自治区特别行政区]+市)/)
    if (cityMatch !== null) {
      const cityName: string = cityMatch[1]
      const cityIndex: number = compactAddress.indexOf(cityName)
      const remainingAddress: string = compactAddress.substring(cityIndex + cityName.length)
      const districtMatch = remainingAddress.match(/([^市]+?(?:区|县|旗))/)
      if (districtMatch !== null) {
        return `${cityName}${districtMatch[1]}`
      }
      return cityName
    }
    const districtMatch = compactAddress.match(/([^省市自治区特别行政区]+(?:区|县|旗))/)
    if (districtMatch !== null) {
      return districtMatch[1]
    }
    return compactAddress
  }

  private getDisplayAddress(): string {
    if (this.currentAddress === null) {
      return '未定位，点击定位'
    }
    const address: string = this.currentAddress.address.trim()
    const coordinatePattern: RegExp = /^\(-?\d+(\.\d+)?,\s*-?\d+(\.\d+)?\)$/
    if (address !== '' && !coordinatePattern.test(address)) {
      return this.getCityDistrict(address)
    }
    const detail: string = this.currentAddress.detail.trim()
    if (detail !== '' && !coordinatePattern.test(detail)) {
      return this.getCityDistrict(detail)
    }
    return '位置已获取，点击查看地址'
  }

  aboutToAppear() {
    this.homeActive = true
    this.isHeaderVisible = true
    this.homeBreakpoint.register(this.getUIContext().getHostContext() as common.UIAbilityContext,
      (_breakpoint: string) => {
        this.homeGridColumns = display.isFoldable() && this.homeBreakpoint.isWideForLayout() ? 3 : 2
      })
    const initialCategories: Category[] = AppStorage.get<Category[]>('categoryList') || []
    this.categories = initialCategories.slice()
    // 秒杀倒计时：单个 1 秒定时器驱动全页秒杀卡片，避免每张卡片各起一个定时器
    if (this.pageVisible) { this.startSeckillTicker() }
    this.refreshHomeData()
  }

  aboutToDisappear() {
    this.homeActive = false
    this.homeEpoch = -1
    this.updateRefreshState()
    this.stopSeckillTicker()
    this.homeBreakpoint.unregister()
  }

  @State homeFailed: boolean = false

  private resetHomeSections(): void {
    this.categoriesRequest = new HomeRefreshSection()
    this.bannersRequest = new HomeRefreshSection()
    this.announcementsRequest = new HomeRefreshSection()
    this.banners = []
    this.announcements = []
    this.selectedAnnouncement = null
    this.showAnnouncementSheet = false
  }

  private resetLocationSections(): void {
    this.locationVersion += 1
    this.storesRequest = new HomeRefreshSection()
    this.specialRequest = new HomeRefreshSection()
    this.seckillsRequest = new HomeRefreshSection()
    this.specialGoods = []
    this.seckills = []
    this.catalog = []
    this.updateCatalog()
  }

  private coordinatesKey(): string {
    return this.hasCurrentLocation() ? String(this.currentAddress?.latitude) + ',' +
      String(this.currentAddress?.longitude) : ''
  }

  private updateHomeScope(): boolean {
    const epoch: number = getAuthSessionEpoch()
    const key: string = this.coordinatesKey()
    const changedSession: boolean = this.homeEpoch !== epoch
    if (changedSession) {
      this.homeEpoch = epoch
      this.resetHomeSections()
    }
    if (changedSession || key !== this.locationKey) {
      if (changedSession) { this.deliverableOnly = false }
      this.locationKey = key
      this.resetLocationSections()
      return true
    }
    return false
  }

  private canRefreshHome(): boolean {
    return this.pageVisible && this.hasHomeSession()
  }

  private hasHomeSession(): boolean {
    return this.homeActive && this.loggedIn && AppStorage.get<boolean>('privacyConsent') === true &&
      AppStorage.get<User>('user')?.role === UserRole.CUSTOMER
  }

  private updateRefreshState(): void {
    const sections: HomeRefreshSection[] = [this.categoriesRequest, this.bannersRequest, this.announcementsRequest,
      this.storesRequest, this.specialRequest, this.seckillsRequest]
    const visible: boolean = this.homeActive && this.pageVisible
    this.isRefreshing = visible && sections.some((section: HomeRefreshSection): boolean => section.pending !== null)
    this.specialLoading = visible && this.specialRequest.pending !== null
    this.catalogLoading = visible && this.storesRequest.pending !== null
    this.homeFailed = sections.some((section: HomeRefreshSection): boolean => section.failed)
  }

  private refreshSection<T>(section: HomeRefreshSection, force: boolean, locationScoped: boolean,
    fetch: (canApply: () => boolean) => Promise<T | null>, apply: (value: T) => void): void {
    if (section.pending !== null || (!force && !section.failed && section.successAt >= 0 &&
      Date.now() - section.successAt < HOME_REFRESH_WINDOW_MS)) { return }
    const epoch: number = this.homeEpoch
    const catalog: HomeRefreshSection = this.categoriesRequest
    const place: number = this.locationVersion
    const key: string = this.locationKey
    const canApply = (): boolean => this.canRefreshHome() && this.categoriesRequest === catalog && getAuthSessionEpoch() === epoch &&
      (!locationScoped || (place === this.locationVersion && key === this.coordinatesKey()))
    section.failed = false
    section.pending = this.loadSection<T>(section, canApply, fetch, apply)
    this.updateRefreshState()
  }

  private async loadSection<T>(section: HomeRefreshSection, canApply: () => boolean,
    fetch: (isCurrent: () => boolean) => Promise<T | null>, apply: (value: T) => void): Promise<void> {
    try {
      const result: T | null = await this.fetchSection<T>(canApply, fetch)
      if (!canApply()) { return }
      if (result === null) {
        section.failed = true
      } else {
        apply(result)
        section.successAt = Date.now()
      }
    } catch (err) {
      if (canApply()) {
        section.failed = true
        logError('Home', '首页区块加载失败', err as Object)
      }
    } finally {
      section.pending = null
      if (canApply()) { this.updateRefreshState() }
    }
  }

  private async fetchSection<T>(canApply: () => boolean,
    fetch: (isCurrent: () => boolean) => Promise<T | null>): Promise<T | null> {
    if (this.activeRequests >= HOME_PARALLEL_REQUESTS) {
      await new Promise<void>((resolve: () => void) => { this.waitingRequests.push(resolve) })
    } else {
      this.activeRequests += 1
    }
    try {
      return canApply() ? await fetch(canApply) : null
    } finally {
      const next: (() => void) | undefined = this.waitingRequests.shift()
      if (next === undefined) { this.activeRequests -= 1 } else { next() }
    }
  }

  private refreshHomeData(force: boolean = false, locationOnly: boolean = false): void {
    if (!this.hasHomeSession()) { return }
    const sameSession: boolean = this.homeEpoch === getAuthSessionEpoch()
    const scopeChanged: boolean = this.updateHomeScope()
    if (!this.pageVisible || (locationOnly && !scopeChanged)) { return }
    if (!locationOnly || !sameSession) {
      this.refreshSection<boolean>(this.categoriesRequest, force, false,
        async (canApply: () => boolean): Promise<boolean | null> => await syncCategoriesFromServer(canApply) ? true : null,
        (_result: boolean) => {})
      this.refreshSection<Banner[]>(this.bannersRequest, force, false, () => fetchBannersResultApi(),
        (banners: Banner[]) => { this.banners = banners })
      this.refreshSection<Announcement[]>(this.announcementsRequest, force, false, () => fetchAnnouncementsResultApi(),
        (announcements: Announcement[]) => { this.announcements = announcements })
    }
    const latitude: number | undefined = this.currentAddress?.latitude
    const longitude: number | undefined = this.currentAddress?.longitude
    this.refreshStores(force)
    this.refreshSection<SpecialGoodsItem[]>(this.specialRequest, force, true,
      () => fetchSpecialGoodsResultApi(10, latitude, longitude),
      (goods: SpecialGoodsItem[]) => { this.specialGoods = goods })
    this.refreshSection<SeckillItem[]>(this.seckillsRequest, force, true,
      () => fetchSeckillsResultApi(6, latitude, longitude), (seckills: SeckillItem[]) => {
        this.seckills = seckills
        this.seckillTick = 0
        this.seckillPausedAt = 0
      })
    this.updateRefreshState()
  }

  // ============ 限时秒杀 ============

  private startSeckillTicker(): void {
    if (this.seckillTimer >= 0) {
      return
    }
    if (this.seckillPausedAt > 0) {
      this.seckillTick += Math.floor((Date.now() - this.seckillPausedAt) / 1000)
      this.seckillPausedAt = 0
    }
    this.seckillTimer = setInterval(() => {
      this.seckillTick += 1
    }, 1000)
  }

  private stopSeckillTicker(): void {
    if (this.seckillTimer >= 0) {
      clearInterval(this.seckillTimer)
      this.seckillTimer = -1
      this.seckillPausedAt = Date.now()
    }
  }

  /** 秒杀剩余秒数（服务端下发的 remainSeconds 减去本地秒表）。 */
  private seckillRemainSeconds(item: SeckillItem): number {
    return Math.max(item.remainSeconds - this.seckillTick, 0)
  }

  /** 秒杀倒计时文案：HH:mm:ss。 */
  private seckillCountdown(item: SeckillItem): string {
    const total: number = this.seckillRemainSeconds(item)
    const hour: number = Math.floor(total / 3600)
    const minute: number = Math.floor((total % 3600) / 60)
    const second: number = total % 60
    const hh: string = hour < 10 ? `0${hour}` : `${hour}`
    const mm: string = minute < 10 ? `0${minute}` : `${minute}`
    const ss: string = second < 10 ? `0${second}` : `${second}`
    return `${hh}:${mm}:${ss}`
  }

  /** 秒杀进度百分比（已抢名额 / 总名额）。 */
  private seckillSoldPercent(item: SeckillItem): number {
    if (item.quota <= 0) {
      return 0
    }
    return Math.min(Math.round(item.sold * 100 / item.quota), 100)
  }

  /** 点击秒杀商品：进入所属店铺详情继续选购（秒杀价由后端下单时自动套用）。 */
  private openSeckillStore(item: SeckillItem): void {
    if (item.storeId <= 0) {
      promptAction.showToast({ message: '秒杀商品所属店铺信息缺失', duration: 2500 })
      return
    }
    router.pushUrl({ url: 'pages/StoreDetailPage', params: { storeId: item.storeId } })
  }

  private hasCurrentLocation(): boolean {
    if (this.currentAddress === null) {
      return false
    }
    const address: Address = this.currentAddress as Address
    return address.latitude !== undefined && address.longitude !== undefined
      && Number.isFinite(address.latitude) && Number.isFinite(address.longitude)
  }

  private getCategoryRowsTemplate(): string {
    const rowCount: number = Math.max(1, Math.ceil(this.categories.length / 5))
    let template: string = ''
    for (let i = 0; i < rowCount; i++) {
      template += i === 0 ? '1fr' : ' 1fr'
    }
    return template
  }

  private getCategoryGridHeight(): number {
    const rowCount: number = Math.max(1, Math.ceil(this.categories.length / 5))
    return rowCount * 80
  }

  @Builder
  homeEmpty(icon: Resource, title: string, description: string) {
    Column({ space: SPACING.SM }) {
      Image(icon).width(HomeTheme.EMPTY_ICON).height(HomeTheme.EMPTY_ICON)
        .accessibilityLevel('no')
      Text(title).fontSize(FONT_SIZE.LG).fontWeight(FontWeight.Medium).fontColor(HomeTheme.TEXT)
      Text(description).fontSize(FONT_SIZE.SM).fontColor(HomeTheme.MUTED).textAlign(TextAlign.Center)
    }
    .width('100%')
    .padding({ top: SPACING.XXL, bottom: SPACING.XXL, left: SPACING.XL, right: SPACING.XL })
    .alignItems(HorizontalAlign.Center)
  }

  private openProductList(mode: string, categoryId: number, title: string): void {
    const requiresLocation: boolean = mode === 'nearby' || mode === 'all'
    if (requiresLocation && !this.loggedIn) {
      this.onNavigateLocationLogin()
      return
    }
    if ((mode === 'nearby' || mode === 'all') && !this.hasCurrentLocation()) {
      promptAction.showToast({ message: '请先定位，再查看附近商品', duration: 1500 })
      router.pushUrl({ url: 'pages/LocationPage' })
      return
    }
    AppStorage.setOrCreate<string>('productListMode', mode)
    AppStorage.setOrCreate<number>('productListCategoryId', categoryId)
    AppStorage.setOrCreate<string>('productListTitle', title)
    router.pushUrl({ url: 'pages/ProductListPage' })
  }

  build() {
    // 根节点必须用 Stack 承载隐私弹窗这类覆盖层：
    // 弹窗若作为 Column 中 layoutWeight(1) 滚动区的兄弟节点，会被分配 0 高度而整块不渲染（历史 bug）。
    Stack() {
    Column() {
      if (this.homeFailed) {
        RemoteState({ failed: true, hasData: this.catalogCount > 0 || this.specialGoods.length > 0,
          onRetry: () => { this.refreshHomeData(true) } })
      }
      // 地址与搜索分行，窄屏时仍保留完整的触控区域。
      Column({ space: SPACING.SM }) {
        Button({ type: ButtonType.Normal }) {
          Row({ space: SPACING.SM }) {
            Image($r('app.media.home_location')).width(HomeTheme.ICON).height(HomeTheme.ICON)
              .accessibilityLevel('no')
            Text(this.currentAddress !== null ? '配送至 ' + this.getDisplayAddress()
              : this.addressSyncState === 'failed' ? '地址未同步，点击选择'
              : this.addressSyncState === 'loading' ? '正在同步配送地址…' : '选择配送地址')
              .fontSize(FONT_SIZE.LG).fontColor(HomeTheme.TEXT).fontWeight(FontWeight.Bold)
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
            Image($r('app.media.home_chevron')).width(HomeTheme.SMALL_ICON).height(HomeTheme.SMALL_ICON)
              .accessibilityLevel('no')
          }
          .width('100%')
        }
          .attributeModifier(new AppButtonStyle())
        .width('100%').height(HomeTheme.TOUCH_HEIGHT)
        .padding(0).backgroundColor(Color.Transparent)
        .animation(AppMotion.pressAnimation())
        .id('home-location-entry')
        .onClick(() => {
          if (!this.loggedIn) {
            this.onNavigateLocationLogin()
            return
          }
          router.pushUrl({ url: 'pages/LocationPage' })
        })

        // 保持可点击搜索入口，不用会吞掉路由点击的 TextInput。
        Button({ type: ButtonType.Normal }) {
          Row({ space: SPACING.SM }) {
            Image($r('app.media.home_search')).width(HomeTheme.SEARCH_ICON).height(HomeTheme.SEARCH_ICON)
              .accessibilityLevel('no')
            Text('搜索美食、店铺')
              .fontSize(FONT_SIZE.MD).fontColor(HomeTheme.MUTED)
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
          }
          .width('100%')
        }
          .attributeModifier(new AppButtonStyle())
        .width('100%').height(HomeTheme.SEARCH_HEIGHT)
        .padding({ left: SPACING.LG, right: SPACING.LG })
        .backgroundColor(HomeTheme.INPUT).borderRadius(HomeTheme.CONTROL_RADIUS)
        .animation(AppMotion.pressAnimation())
        .id('home-search-entry')
        .onClick(() => { router.pushUrl({ url: 'pages/SearchPage' }) })
      }
      .width('100%')
      .padding({ left: SPACING.XL, right: SPACING.XL, top: SPACING.SM, bottom: SPACING.LG })
      .backgroundColor(HomeTheme.SURFACE)
      .opacity(this.isHeaderVisible ? 1 : 0)
      .translate({ y: this.isHeaderVisible || this.reduceMotion ? 0 : 8 })
      .animation({ duration: this.reduceMotion ? 0 : AppMotion.ENTER, curve: Curve.EaseOut })

      Refresh({ refreshing: $$this.isRefreshing }) {
        List() {
          ListItem() {
          Column() {
            // 分类导航
          Grid() {
            ForEach(this.categories, (cat: Category, index: number) => {
              GridItem() {
                Column({ space: SPACING.XS }) {
                  Stack() {
                    Image(categoryIcon(cat.name, cat.icon ?? ''))
                      .width(HomeTheme.CATEGORY_SIZE - SPACING.SM * 2)
                      .height(HomeTheme.CATEGORY_SIZE - SPACING.SM * 2)
                      .accessibilityLevel('no')
                  }
                  .width(HomeTheme.CATEGORY_SIZE).height(HomeTheme.CATEGORY_SIZE)
                  .backgroundColor(HomeTheme.SOFT)
                  .borderRadius(HomeTheme.CONTROL_RADIUS)
                  Text(cat.name)
                    .fontSize(FONT_SIZE.SM)
                    .fontColor(this.currentCategory === cat.id ? HomeTheme.ACCENT : HomeTheme.TEXT)
                    .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                    .width('100%').textAlign(TextAlign.Center)
                    .fontWeight(this.currentCategory === cat.id ? FontWeight.Bold : FontWeight.Normal)
                }
                .width('100%')
                .height('100%')
                .justifyContent(FlexAlign.Center)
                .alignItems(HorizontalAlign.Center)
                .onClick(() => {
                  this.openProductList('category', cat.id, `${cat.name}店铺`)
                })
              }
            }, (item: Category) => item.id.toString())
          }
          .columnsTemplate('1fr 1fr 1fr 1fr 1fr')
          .rowsTemplate(this.getCategoryRowsTemplate())
          .columnsGap(0)
          .rowsGap(4)
          .width('100%')
          .height(this.getCategoryGridHeight())
          .padding({ top: SPACING.MD, bottom: SPACING.SM })
          .backgroundColor(HomeTheme.CARD)
          .margin({ top: SPACING.SM })
          .borderRadius({ topLeft: BORDER_RADIUS.LG, topRight: BORDER_RADIUS.LG })

          // 参考 sample_in_harmonyos BannerCard：仅可见且有多项时自动播放。
          if (this.banners.length > 0) {
            Swiper() {
              ForEach(this.banners, (banner: Banner) => {
                this.BannerCard(banner)
              }, (banner: Banner) => banner.id.toString())
            }
            .indicator(this.banners.length > 1 ? Indicator.dot()
              .itemWidth(6).itemHeight(6).selectedItemWidth(18).selectedItemHeight(6)
              .color(AppTheme.BORDER).selectedColor(AppTheme.ACCENT).bottom(0) : false)
            .autoPlay(this.bannerVisible && !this.reduceMotion && this.banners.length > 1)
            .interval(5000).loop(this.banners.length > 1)
            .duration(this.reduceMotion ? 0 : AppMotion.ENTER)
            .itemSpace(SPACING.SM).prevMargin(SPACING.LG).nextMargin(SPACING.LG)
            .width('100%').height(160)
            .margin({ top: SPACING.SM })
            .onVisibleAreaChange([0, 0.5], (visible: boolean, ratio: number) => {
              this.bannerVisible = visible && ratio >= 0.5
            })
          }

          // 平台公告
          if (this.announcements.length > 0) {
            Button({ type: ButtonType.Normal }) {
              Row({ space: SPACING.SM }) {
                Image($r('app.media.home_announcement')).width(HomeTheme.SEARCH_ICON).height(HomeTheme.SEARCH_ICON)
                  .accessibilityLevel('no')
                Text(this.announcements[0].title)
                  .fontSize(FONT_SIZE.SM).fontColor(HomeTheme.MUTED)
                  .layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              }
              .width('100%')
            }
            .attributeModifier(new AppButtonStyle())
            .width('100%').constraintSize({ minHeight: HomeTheme.SEARCH_HEIGHT })
            .padding({ left: SPACING.LG, right: SPACING.LG, top: SPACING.SM, bottom: SPACING.SM })
            .backgroundColor(Color.Transparent)
            .id('home-announcement-entry')
            .accessibilityGroup(true).accessibilityText(`查看公告：${this.announcements[0].title}`)
            .animation(AppMotion.pressAnimation())
            .onClick(() => {
              this.selectedAnnouncement = this.announcements[0]
              this.showAnnouncementSheet = true
            })
          }

          // 快捷入口
          Row({ space: SPACING.SM }) {
            ForEach([
              QuickEntryItem.create($r('app.media.home_clock'), '限时抢购'),
              QuickEntryItem.create($r('app.media.home_heart'), '收藏夹'),
              QuickEntryItem.create($r('app.media.home_coupon'), '领券中心'),
              QuickEntryItem.create($r('app.media.home_trophy'), '排行榜'),
            ], (item: QuickEntryItem) => {
              Column({ space: SPACING.SM }) {
                Stack() {
                  Image(item.icon)
                    .width(HomeTheme.ICON).height(HomeTheme.ICON)
                    .accessibilityLevel('no')
                }
                .width(HomeTheme.ENTRY_SIZE).height(HomeTheme.ENTRY_SIZE)
                .backgroundColor(HomeTheme.SOFT)
                .borderRadius(HomeTheme.CONTROL_RADIUS)
                Text(item.title)
                  .fontSize(FONT_SIZE.SM).fontColor(HomeTheme.TEXT)
                  .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              }
              .layoutWeight(1)
              .padding({ top: SPACING.SM, bottom: SPACING.SM })
              .accessibilityGroup(true).accessibilityText(item.title)
              .alignItems(HorizontalAlign.Center)
              .onClick(() => {
                if (item.title === '收藏夹') {
                  router.pushUrl({ url: 'pages/FavoriteListPage' })
                } else if (item.title === '领券中心') {
                  router.pushUrl({ url: 'pages/CouponCenterPage' })
                } else if (item.title === '排行榜') {
                  // 榜单：店铺榜 / 菜品热销榜（服务端按月销量与评分排序）
                  router.pushUrl({ url: 'pages/RankingPage' })
                } else {
                  this.openProductList('special', 0, `${item.title}商品`)
                }
              })
            }, (item: QuickEntryItem) => item.title)
          }
          .width('100%')
          .padding({ left: SPACING.XL, right: SPACING.XL })
          .margin({ top: SPACING.MD })
          .justifyContent(FlexAlign.SpaceAround)

          // 限时秒杀：服务端时间窗口内的活动，倒计时结束或名额售罄后自动从列表消失
          if (this.seckills.length > 0) {
            Row({ space: SPACING.SM }) {
              Image($r('app.media.home_bolt')).width(HomeTheme.ICON).height(HomeTheme.ICON)
                .accessibilityLevel('no')
              Text('限时秒杀')
                .fontSize(FONT_SIZE.XL).fontWeight(FontWeight.Bold).fontColor(HomeTheme.TEXT)
              Blank()
              Text('秒杀价下单自动生效')
                .fontSize(FONT_SIZE.SM).fontColor(MODULE_COLOR.SECKILL)
            }
            .width('100%')
            .padding({ left: SPACING.LG, right: SPACING.LG, top: SPACING.MD, bottom: SPACING.SM })
            .backgroundColor(HomeTheme.SURFACE)

            Scroll() {
              Row({ space: SPACING.SM }) {
                ForEach(this.seckills, (item: SeckillItem) => {
                  this.SeckillCard(item)
                }, (item: SeckillItem) => `seckill-${item.id}`)
              }
              .padding({ left: SPACING.LG, right: SPACING.LG })
            }
            .scrollable(ScrollDirection.Horizontal)
            .scrollBar(BarState.Off)
            .width('100%')
          }

          Row({ space: SPACING.SM }) {
            Image($r('app.media.home_tag')).width(HomeTheme.ICON).height(HomeTheme.ICON)
              .accessibilityLevel('no')
            Text('特价团购')
              .fontSize(FONT_SIZE.XL).fontWeight(FontWeight.Bold).fontColor(HomeTheme.TEXT)
            Blank()
            Text('查看全部 >')
              .fontSize(FONT_SIZE.SM).fontColor(MODULE_COLOR.SPECIAL)
          }
          .width('100%')
          .padding({ left: SPACING.LG, right: SPACING.LG, top: SPACING.MD, bottom: SPACING.SM })
          .backgroundColor(HomeTheme.SURFACE)
          .onClick(() => {
            this.openProductList('special', 0, '特价团购')
          })

          // 特价商品列表由后端数据库返回
          if (!this.loggedIn) {
            this.homeEmpty($r('app.media.home_lock'), '登录后查看特价团购', '商家上新的特价商品会展示在这里')
          } else if (this.specialLoading && this.specialGoods.length === 0) {
            this.homeEmpty($r('app.media.home_clock'), '正在加载特价商品', '请稍候，正在读取最新团购数据')
          } else if (this.specialGoods.length === 0) {
            this.homeEmpty($r('app.media.home_bag'), '暂无特价商品', '商家上新特价商品后会展示在这里')
          } else {
            GridRow({ columns: { xs: 2, sm: this.homeGridColumns },
              breakpoints: { value: ['600vp'], reference: BreakpointsReference.ComponentSize },
              gutter: { x: SPACING.SM, y: SPACING.SM } }) {
              ForEach(this.specialGoods, (item: SpecialGoodsItem) => {
                GridCol() {
                  this.SpecialGoodsCard(item)
                }
              }, (item: SpecialGoodsItem) => `${item.goods.storeId}-${item.goods.id}`)
            }
            .id('home-special-grid')
            .width('100%')
            .padding({ left: SPACING.LG, right: SPACING.LG, bottom: SPACING.LG })
          }
          }
          }
          ListItem() {
            Column({ space: SPACING.SM }) {
              this.CatalogHeader()
              if (!this.loggedIn) {
                Text('登录后查看店铺').fontColor(HomeTheme.MUTED).fontSize(FONT_SIZE.SM)
              } else if (this.catalogMode === 0 && !this.hasCurrentLocation()) {
                Button('定位查看附近店铺').attributeModifier(new AppButtonStyle()).height(HomeTheme.TOUCH_HEIGHT)
                  .id('home-recommend-location').onClick(() => { router.pushUrl({ url: 'pages/LocationPage' }) })
              } else if (this.catalogCount === 0) {
                Text(this.catalogLoading ? '正在加载店铺…' : this.storesRequest.failed ? '店铺加载失败' :
                  this.deliverableOnly ? '当前分组没有可配送的店铺' :
                  this.catalogMode === 0 ? `${DELIVERY_RANGE.NEARBY_KM} 公里内暂无店铺` :
                    this.catalogMode === 1 ? '暂无 4 分及以上的店铺' : '暂无店铺')
                  .fontColor(HomeTheme.MUTED).fontSize(FONT_SIZE.SM)
              }
            }.width('100%').padding({ left: SPACING.LG, right: SPACING.LG, top: SPACING.LG, bottom: SPACING.SM })
          }
          LazyForEach(this.storeRows, (store: StoreItem) => {
            ListItem() { this.CatalogCard(store) }
          }, (store: StoreItem) => this.storeRows.keyFor(store))
          ListItem() {
            Column().height(FloatingTabBarTheme.CONTENT_INSET + this.bottomInset)
          }
        }.cachedCount(3).id('home-recommend-list')
        .width('100%')
        .height('100%')
        .scrollBar(BarState.Off)
      }
      .layoutWeight(1)
      .attributeModifier(new AppRefreshStyle())
      .onRefreshing(() => { this.refreshHomeData(true) })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(HomeTheme.SURFACE)
    }
    .width('100%')
    .height('100%')
    .bindSheet($$this.showAnnouncementSheet, this.AnnouncementSheet(), {
      height: '70%',
      detents: ['70%', SheetSize.LARGE],
      preferType: SheetType.BOTTOM,
      showClose: true,
      dragBar: true,
      backgroundColor: HomeTheme.CARD,
      radius: { topLeft: AppTheme.SHEET_RADIUS, topRight: AppTheme.SHEET_RADIUS }
    })
  }

  @Builder
  CatalogHeader() {
    Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.SpaceBetween, alignItems: ItemAlign.Center }) {
      Row({ space: SPACING.XS }) {
        Text('店铺').fontSize(FONT_SIZE.XL).fontWeight(FontWeight.Bold).fontColor(HomeTheme.TEXT)
        if (this.loggedIn && hasLocatedAddress(this.currentAddress)) {
          Checkbox({ name: 'home-deliverable-only' }).id('home-deliverable-only')
            .margin({ left: SPACING.SM, right: 0 })
            .select(this.deliverableOnly).accessibilityText('只看可配送')
            .onChange((checked: boolean) => { this.setDeliverableOnly(checked) })
          Text('只看可配送').fontSize(FONT_SIZE.SM).fontColor(HomeTheme.TEXT)
            .height(HomeTheme.TOUCH_HEIGHT)
            .onClick(() => { this.setDeliverableOnly(!this.deliverableOnly) })
        }
      }
      Row({ space: SPACING.SM }) {
        Button({ type: ButtonType.Normal }) {
          Row({ space: SPACING.XS }) {
            Text(this.catalogLabels[this.catalogMode]).fontSize(FONT_SIZE.SM).fontColor(HomeTheme.ACCENT)
            Image($r('app.media.home_chevron')).width(HomeTheme.SMALL_ICON).height(HomeTheme.SMALL_ICON)
              .accessibilityLevel('no')
          }
        }
        .attributeModifier(new AppButtonStyle()).height(HomeTheme.TOUCH_HEIGHT)
        .padding({ left: SPACING.SM, right: SPACING.SM }).backgroundColor(HomeTheme.SOFT)
        .id('home-catalog-selector')
        .bindMenu(this.CatalogMenu(), { placement: Placement.BottomRight })
        Button('刷新', { type: ButtonType.Normal }).attributeModifier(new AppButtonStyle())
          .padding({ left: SPACING.SM, right: SPACING.SM })
          .height(HomeTheme.TOUCH_HEIGHT).id('home-recommend-refresh')
          .enabled(this.loggedIn && !this.catalogLoading).onClick(() => { this.refreshStores(true) })
      }
    }.width('100%')
  }

  private setDeliverableOnly(checked: boolean): void {
    if (this.deliverableOnly === checked) { return }
    this.deliverableOnly = checked
    this.updateCatalog()
  }

  @Builder
  CatalogMenu() {
    Menu() {
      this.CatalogOption(0, 'home-catalog-nearby')
      this.CatalogOption(1, 'home-catalog-top-rated')
      this.CatalogOption(2, 'home-catalog-all')
    }
  }

  @Builder
  CatalogOption(mode: number, testId: string) {
    MenuItem({ content: this.catalogLabels[mode] })
      .id(testId).selected(this.catalogMode === mode).selectIcon(true)
      .contentFontColor(this.catalogMode === mode ? HomeTheme.ACCENT : HomeTheme.TEXT)
      .onChange(() => {
        if (this.catalogMode === mode) { return }
        this.catalogMode = mode
        this.updateCatalog()
      })
  }

  @Builder
  CatalogCard(store: StoreItem) {
    RecommendedStoreCardHost({ store: store, deliveryText: storeDeliveryText(store, this.currentAddress, true),
      onStoreClick: (item: StoreItem) => { this.onStoreClick(item) } })
      .padding({ left: SPACING.LG, right: SPACING.LG, bottom: SPACING.SM })
  }

  @Builder
  AnnouncementSheet() {
    Column() {
      PageHeader({ title: '公告详情', showBack: false, topPadding: 0, headerBgColor: HomeTheme.CARD })
      Scroll() {
        Column({ space: SPACING.LG }) {
          if (this.selectedAnnouncement !== null) {
            Text(this.selectedAnnouncement.title)
              .fontSize(FONT_SIZE.XXL).fontWeight(FontWeight.Bold).fontColor(HomeTheme.TEXT)
              .width('100%').id('home-announcement-title')
            if ((this.selectedAnnouncement.createTime ?? '') !== '') {
              Text(`发布时间：${this.selectedAnnouncement.createTime.replace('T', ' ')}`)
                .fontSize(FONT_SIZE.SM).fontColor(HomeTheme.MUTED).width('100%')
            }
            Text(this.selectedAnnouncement.content)
              .fontSize(FONT_SIZE.LG).fontColor(HomeTheme.TEXT).lineHeight(26)
              .width('100%').id('home-announcement-content')
          }
        }
        .width('100%').padding(SPACING.XL).alignItems(HorizontalAlign.Start)
      }
      .width('100%').layoutWeight(1).align(Alignment.Top).scrollBar(BarState.Auto)
      Row() {
        Button('知道了')
          .attributeModifier(new AppButtonStyle())
          .width('100%').height(AppTheme.CONTROL_HEIGHT)
          .id('home-announcement-close')
          .onClick(() => { this.showAnnouncementSheet = false })
      }
      .width('100%').padding(SPACING.XL)
    }
    .width('100%').height('100%').backgroundColor(HomeTheme.CARD)
  }

  @Builder
  BannerCard(banner: Banner) {
    Column() {
      Row({ space: SPACING.MD }) {
        Column({ space: SPACING.SM }) {
          Text(banner.title).fontSize(FONT_SIZE.XL).fontWeight(FontWeight.Bold)
            .fontColor(AppTheme.TEXT).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
          if (banner.subtitle !== '') {
            Text(banner.subtitle).fontSize(FONT_SIZE.SM).fontColor(AppTheme.MUTED)
              .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
          }
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        if (banner.image !== '') {
          Image(merchantImageSource(banner.image)).alt(DEFAULT_MERCHANT_IMAGE)
            .width(88).height(88).objectFit(ImageFit.Cover).borderRadius(AppTheme.CONTROL_RADIUS)
        } else {
          Image($r('app.media.home_bowl')).width(56).height(56).objectFit(ImageFit.Contain)
            .accessibilityLevel('no')
        }
      }
      .width('100%').height(136).padding(SPACING.LG)
      .backgroundColor(AppTheme.ACCENT_SOFT).borderRadius(AppTheme.CARD_RADIUS)
      .border({ width: 1, color: AppTheme.BORDER })
    }.width('100%').height(160)
  }

  private openSpecialStore(item: SpecialGoodsItem): void {
    const storeId: number = item.goods.storeId ?? 0
    if (storeId <= 0) {
      promptAction.showToast({ message: '店铺信息暂不可用，请刷新后重试', duration: 1800 })
      return
    }
    router.pushUrl({ url: 'pages/StoreDetailPage', params: { storeId: storeId } })
  }

  @Builder
  SeckillCard(item: SeckillItem) {
    Column({ space: SPACING.XS }) {
      Text(item.goodsName)
        .fontSize(FONT_SIZE.MD).fontWeight(FontWeight.Bold).fontColor(COLORS.TEXT_PRIMARY)
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')

      Row({ space: SPACING.XS }) {
        Text(`¥${item.price.toFixed(2)}`)
          .fontSize(FONT_SIZE.LG).fontWeight(FontWeight.Bold).fontColor(COLORS.PRICE_RED)
        if (item.originalPrice > item.price) {
          Text(`¥${item.originalPrice.toFixed(2)}`)
            .fontSize(FONT_SIZE.XS).fontColor(HomeTheme.MUTED)
            .decoration({ type: TextDecorationType.LineThrough })
        }
      }
      .width('100%')

      // 抢购进度：已抢名额 / 总名额
      Row() {
        Text(`已抢 ${item.sold}/${item.quota}`)
          .fontSize(FONT_SIZE.XS).fontColor(HomeTheme.MUTED)
        Blank()
        Text(`${this.seckillSoldPercent(item)}%`)
          .fontSize(FONT_SIZE.XS).fontColor(COLORS.PRICE_RED)
      }
      .width('100%')

      // 倒计时：单个页面级定时器驱动，归零后提示用户刷新（后端已结束的活动不再返回）
      Text(this.seckillRemainSeconds(item) > 0
        ? `距结束 ${this.seckillCountdown(item)}`
        : '本场已结束')
        .fontSize(FONT_SIZE.XS)
        .fontColor(COLORS.ON_PRIMARY)
        .backgroundColor(COLORS.PRICE_RED)
        .padding({ left: SPACING.XS, right: SPACING.XS, top: 1, bottom: 1 })
        .borderRadius(BORDER_RADIUS.SM)

      Text(item.storeName)
        .fontSize(FONT_SIZE.XS).fontColor(HomeTheme.MUTED)
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
    }
    .width(140)
    .padding(SPACING.MD)
    .backgroundColor(MODULE_BG.SECKILL)
    .borderRadius(BORDER_RADIUS.LG)
    .borderWidth(1)
    .borderColor(MODULE_COLOR.SECKILL)
    .alignItems(HorizontalAlign.Start)
    .onClick(() => { this.openSeckillStore(item) })
  }

  @Builder
  SpecialGoodsCard(item: SpecialGoodsItem) {
    Column({ space: SPACING.SM }) {
      Stack({ alignContent: Alignment.TopEnd }) {
        Image(merchantImageSource(item.goods.image))
          .alt(DEFAULT_MERCHANT_IMAGE)
          .width('100%').aspectRatio(HomeTheme.GRID_IMAGE_RATIO).objectFit(ImageFit.Cover)
          .borderRadius(BORDER_RADIUS.MD)
        Text('特价')
          .fontSize(FONT_SIZE.XS).fontColor(COLORS.ON_PRIMARY)
          .backgroundColor(COLORS.PRICE_RED)
          .padding({ left: 6, right: 6, top: 2, bottom: 2 }).borderRadius(BORDER_RADIUS.ROUND)
          .margin(SPACING.SM)
      }
      .width('100%')

      Column({ space: SPACING.XS }) {
        Text(item.goods.name)
          .fontSize(FONT_SIZE.LG).fontWeight(FontWeight.Bold).fontColor(COLORS.TEXT_PRIMARY)
          .width('100%').maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(item.storeName)
          .fontSize(FONT_SIZE.SM).fontColor(COLORS.PRIMARY)
          .width('100%').maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(item.storeDistance)
          .fontSize(FONT_SIZE.SM).fontColor(HomeTheme.MUTED)
          .width('100%').maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center }) {
          Text(`¥${item.goods.price.toFixed(2)}`)
            .fontSize(FONT_SIZE.XL).fontWeight(FontWeight.Bold).fontColor(COLORS.PRICE_RED)
            .margin({ right: SPACING.SM })
          if (item.goods.originalPrice !== undefined && item.goods.originalPrice > item.goods.price) {
            Text(`¥${item.goods.originalPrice.toFixed(2)}`)
              .fontSize(FONT_SIZE.SM).fontColor(HomeTheme.MUTED)
              .decoration({ type: TextDecorationType.LineThrough })
          }
        }
        .width('100%')
        Text(item.goods.description)
          .fontSize(FONT_SIZE.XS).fontColor(HomeTheme.MUTED)
          .width('100%').maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .width('100%').alignItems(HorizontalAlign.Start)
    }
    .width('100%').padding(SPACING.MD).backgroundColor(MODULE_BG.SPECIAL)
    .border({ width: 1, color: AppTheme.BORDER })
    .borderRadius(BORDER_RADIUS.LG)
    .id(`home-special-card-${item.goods.storeId}-${item.goods.id}`)
    .onClick(() => { this.openSpecialStore(item) })
  }

  @Builder
  StoreCard(store: StoreItem) {
    Row({ space: SPACING.MD }) {
      // 店铺图片占位
      if (store.image !== '') {
        Image(merchantImageSource(store.image))
          .alt(DEFAULT_MERCHANT_IMAGE)
          .width(80).height(80).objectFit(ImageFit.Cover).borderRadius(BORDER_RADIUS.MD)
      } else {
        Column() {
          Text(store.name.substring(0, 1))
            .fontSize(28).fontWeight(FontWeight.Bold).fontColor(COLORS.ON_PRIMARY)
        }
        .width(80).height(80)
        .backgroundColor(accentFg(accentIndexFromText(store.name)))
        .borderRadius(BORDER_RADIUS.MD)
        .justifyContent(FlexAlign.Center)
      }

      Column({ space: SPACING.XS }) {
        Text(store.name)
          .fontSize(FONT_SIZE.LG).fontWeight(FontWeight.Bold).fontColor(COLORS.TEXT_PRIMARY)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })

        Row({ space: SPACING.SM }) {
          RatingStars({ rating: store.rating, fontSize: FONT_SIZE.SM, showNumber: true })
          Text(`月售${formatSales(store.monthlySales)}`)
            .fontSize(FONT_SIZE.SM).fontColor(COLORS.TEXT_SECONDARY)
          Text('|').fontSize(FONT_SIZE.SM).fontColor(COLORS.DIVIDER)
          Text(store.deliveryTime).fontSize(FONT_SIZE.SM).fontColor(COLORS.TEXT_SECONDARY)
        }

        Row({ space: SPACING.XS }) {
          Text(`配送¥${store.deliveryFee}`).fontSize(FONT_SIZE.SM).fontColor(COLORS.TEXT_SECONDARY)
          Text('|').fontSize(FONT_SIZE.SM).fontColor(COLORS.DIVIDER)
          Text(`${store.minOrder}元起送`).fontSize(FONT_SIZE.SM).fontColor(COLORS.TEXT_SECONDARY)
          Text('|').fontSize(FONT_SIZE.SM).fontColor(COLORS.DIVIDER)
          Text(store.distance).fontSize(FONT_SIZE.SM).fontColor(COLORS.TEXT_SECONDARY)
        }

        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(store.tags, (tag: string) => {
            Text(tag)
              .fontSize(FONT_SIZE.XS).fontColor(COLORS.TAG_TEXT).backgroundColor(COLORS.TAG_BG)
              .padding({ left: 6, right: 6, top: 2, bottom: 2 }).borderRadius(BORDER_RADIUS.ROUND)
              .margin({ top: 2 })
          }, (tag: string) => tag)
        }
        .width('100%')
        .margin({ bottom: 4 })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .padding(SPACING.MD)
    .backgroundColor(HomeTheme.CARD)
    .borderRadius(BORDER_RADIUS.LG)
    .onClick(() => { this.onStoreClick(store) })
  }
}

// ===================== 附近推荐卡片 =====================
// 原「发现」Tab 已并入首页：推荐数据与卡片渲染都留在首页，这里只保留共享的卡片构建器
