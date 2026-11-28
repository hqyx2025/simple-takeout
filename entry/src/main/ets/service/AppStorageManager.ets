import { fetchFavoritesResultApi, fetchStoreReviewsResultApi } from './ApiService'
/**
 * 全局状态管理 - 使用AppStorage管理应用级状态
 */
import { CartItem, Order, Address, Coupon, User, UserRole, StoreItem, GoodsItem, Favorite, Review, Rider, Banner, Announcement, MerchantStatsAggregateData, Category, RefundRecord, GoodsSpec, SeckillItem, SpecialGoodsItem, BundleInfo, UploadResult, SetmealOrder, createEmptyUser, createDefaultCategories } from '../model/Models'
import { saveAllData, clearAllData } from './DataPersistence'
import { apiLogin, apiRegister, updateUserProfileApi, fetchCurrentUserApi, rechargeBalanceApi, fetchStores, fetchStoreGoods, fetchUserOrdersApi, fetchOrderDetailApi, fetchMerchantOrdersApi, fetchMerchantStatsApi, createOrderApi, cancelOrderApi, payOrderApi, queryPaymentApi, confirmOrderApi, merchantActionApi, toggleFavoriteApi, fetchFavoritesApi, fetchCouponsApi, fetchAddressesApi, addAddressAndFetchApi, deleteAddressApi, updateAddressApi, setDefaultAddressApi, claimCouponApi, fetchMerchantStoresApi, searchStoresApi, fetchStoreReviews, submitReviewApi, fetchMerchantReviewsApi, replyReviewApi, fetchRiderProfileApi, setRiderStatusApi, fetchRiderPoolApi, fetchRiderOrdersApi, grabOrderApi, pickupOrderApi, deliverOrderApi, fetchBannersApi, fetchAnnouncementsApi, fetchAdminRidersApi, updateRiderStatusApi, fetchAdminBannersApi, createBannerApi, updateBannerStatusApi, deleteBannerApi, fetchAdminAnnouncementsApi, createAnnouncementApi, updateAnnouncementStatusApi, deleteAnnouncementApi, applyRefundApi, fetchCartApi, addCartItemApi, updateCartItemQuantityApi, deleteCartItemApi, deleteCartItemsApi, clearCartApi, uploadImageApi, fetchSeckillsApi, fetchRankStoresApi, fetchRankGoodsApi, fetchBundleApi, updateMerchantGoodsSpecsApi, apiLogout, changePasswordApi, updateRiderLocationApi } from './ApiService'
import { fetchStoresResultApi, fetchStoreGoodsResultApi, fetchMerchantStoresResultApi } from './ApiService'
import { fetchCategoriesResultApi } from './api/CatalogApi'
import { apiLoginByEmail } from './ApiService'
import { LoginSession } from './api/AuthApi'
import { saveAuthTokens } from './TokenStorage'
import { updateUserAvatarApi } from './ApiService'
import { getApiBaseUrl, getAuthToken, setAuthTokens, getLastApiErrorMessage, registerSessionExpiredHandler,
  getAuthSessionEpoch } from './HttpClient'
import { logInfo, logWarn, logError } from './AppLogger'
import { GeoPosition, getCurrentPosition, requestLocationPermission, reverseGeocodePosition } from './LocationService'
import { deliveryCustomerId, deliveryRevision, syncDeliveryForms, clearDeliveryForms } from './DeliveryFormSync'
import { OrderCreateFeedback } from './api/OrdersApi'
import { common } from '@kit.AbilityKit'
import { API_CONFIG } from '../common/Constants'
import { clearPushIdentity, registerPushForCurrentSession } from './PushKitService'

let storesSyncVersion: number = 0
let merchantStoresSyncVersion: number = 0
let goodsSyncVersions: Record<string, number> = {}
// 购物车接口返回的是整张购物车；不同页面并发写入时，旧响应可能晚到并覆盖新状态。
// 统一串行化写请求，保证本地状态按服务端提交顺序推进。
let cartMutationQueue: Promise<void> = Promise.resolve()
let cartRevision: number = 0
// 页面进入、Tab 切换和手动刷新可能同时触发同步；只允许最后一次请求覆盖本地状态。
let currentUserSyncVersion: number = 0
let addressSyncVersion: number = 0
let orderSyncVersion: number = 0
let orderDetailSyncVersions: Record<string, number> = {}
let favoriteSyncVersion: number = 0
let loginRequestVersion: number = 0

// 用户对象用于资料展示，余额单独维护为可观察字段，避免页面只保留登录时的余额副本。
function setStoredUser(user: User): void {
  const previous: User | undefined = AppStorage.get<User>('user')
  if (previous?.id !== user.id || previous?.role !== user.role) {
    clearDeliveryForms()
    storesSyncVersion += 1
    merchantStoresSyncVersion += 1
    orderSyncVersion += 1
    favoriteSyncVersion += 1
    AppStorage.setOrCreate<StoreItem[]>('allStores', [])
    AppStorage.setOrCreate<Record<string, GoodsItem[]>>('allGoodsMap', {})
    AppStorage.setOrCreate<Order[]>('orderList', [])
    AppStorage.setOrCreate<Order | null>('currentOrder', null)
    AppStorage.setOrCreate<CartItem[]>('cartItems', [])
    AppStorage.setOrCreate<Favorite[]>('favoriteList', [])
    AppStorage.setOrCreate<Coupon[]>('couponList', [])
    AppStorage.setOrCreate<Address[]>('addressList', [])
    AppStorage.setOrCreate<Address | null>('currentAddress', null)
  }
  const normalizedBalance: number = Number.isFinite(user.balance) ? user.balance : 0
  AppStorage.setOrCreate<User>('user', user)
  AppStorage.setOrCreate<number>('userBalance', normalizedBalance)
}

// 初始化全局数据
export function initAppStorage() {
  const existingCategories: Category[] | undefined = AppStorage.get<Category[]>('categoryList')
  if (existingCategories === undefined || existingCategories.length === 0) {
    AppStorage.setOrCreate<Category[]>('categoryList', createDefaultCategories())
  }
  // 如果持久化数据已加载，跳过默认值初始化
  if (AppStorage.get<boolean>('_persistenceReady') && AppStorage.get<boolean>('privacyConsent')) {
    return
  }
  if (!AppStorage.has('isLoggedIn')) {
    AppStorage.setOrCreate<boolean>('isLoggedIn', false)
  }
  if (!AppStorage.has('user')) {
    setStoredUser(createEmptyUser())
  } else if (!AppStorage.has('userBalance')) {
    const existingUser: User | undefined = AppStorage.get<User>('user')
    setStoredUser(existingUser === undefined || existingUser === null ? createEmptyUser() : existingUser)
  }
  if (!AppStorage.has('cartItems')) {
    AppStorage.setOrCreate<CartItem[]>('cartItems', [])
  }
  if (!AppStorage.has('addressList')) {
    AppStorage.setOrCreate<Address[]>('addressList', [])
  }
  // 不默认设置 currentAddress：用户未定位/未选择地址时保持空，主页显示“未定位”提示去定位
  if (!AppStorage.has('currentAddress')) {
    AppStorage.setOrCreate<Address | null>('currentAddress', null)
  }
  if (!AppStorage.has('orderList')) {
    AppStorage.setOrCreate<Order[]>('orderList', [])
  }
  if (!AppStorage.has('couponList')) {
    AppStorage.setOrCreate<Coupon[]>('couponList', [])
  }
  if (!AppStorage.has('selectedCoupon')) {
    AppStorage.setOrCreate<Coupon | null>('selectedCoupon', null)
  }
  if (!AppStorage.has('categoryList')) {
    AppStorage.setOrCreate<Category[]>('categoryList', createDefaultCategories())
  }
  // 动态店铺和商品数据（商户可修改）
  if (!AppStorage.has('allStores')) {
    AppStorage.setOrCreate<StoreItem[]>('allStores', [])
  }
  if (!AppStorage.has('allGoodsMap')) {
    AppStorage.setOrCreate<Record<string, GoodsItem[]>>('allGoodsMap', {})
  }
  if (!AppStorage.has('favoriteList')) {
    AppStorage.setOrCreate<Favorite[]>('favoriteList', [])
  }
  if (!AppStorage.has('reviewList')) {
    AppStorage.setOrCreate<Review[]>('reviewList', [])
  }
  if (!AppStorage.has('claimableCoupons')) {
    AppStorage.setOrCreate<Coupon[]>('claimableCoupons', [])
  }
  logInfo('AppStorage', 'initAppStorage 完成，全局数据初始化就绪')
}

// ============ 登录/登出 ============
export function logout(): void {
  // 先让后端吊销当前 token：本地 token 一清就再也吊销不了。
  // 不 await（退出登录不能被弱网拖住）；apiLogout 的请求头在本次同步调用里就已带上 Authorization。
  apiLogout().catch((err: Error) => {
    logWarn('Auth', `登出接口调用失败，仅清理本地登录态：${err.message}`)
  })
  clearLocalSessionState().catch((err: Error) => {
    logError('Auth', '清理本地登录数据失败', err)
  })
}

async function clearLocalSessionState(): Promise<void> {
  loginRequestVersion += 1
  clearPushIdentity()
  currentUserSyncVersion += 1
  orderSyncVersion += 1
  addressSyncVersion += 1
  cartRevision += 1
  setAuthTokens('', '')
  AppStorage.setOrCreate<string>('authToken', '')
  setStoredUser(createEmptyUser())
  AppStorage.setOrCreate<number>('userBalance', 0)
  AppStorage.setOrCreate<CartItem[]>('cartItems', [])
  AppStorage.setOrCreate<Address[]>('addressList', [])
  AppStorage.setOrCreate<Address | null>('currentAddress', null)
  AppStorage.setOrCreate<number>('pendingAddressId', 0)
  AppStorage.setOrCreate<string>('addressSyncState', 'idle')
  addressSyncVersion += 1
  AppStorage.setOrCreate<GeoPosition | null>('lastLocationPosition', null)
  stopRiderLocationTimer()
  AppStorage.setOrCreate<Coupon | null>('selectedCoupon', null)
  AppStorage.setOrCreate<Coupon[]>('couponList', [])
  AppStorage.setOrCreate<Order[]>('orderList', [])
  AppStorage.setOrCreate<Coupon[]>('claimableCoupons', [])
  AppStorage.setOrCreate<Favorite[]>('favoriteList', [])
  AppStorage.setOrCreate<Review[]>('reviewList', [])
  AppStorage.setOrCreate<StoreItem[]>('allStores', [])
  AppStorage.setOrCreate<Record<string, GoodsItem[]>>('allGoodsMap', {})
  AppStorage.setOrCreate<Category[]>('categoryList', createDefaultCategories())
  AppStorage.setOrCreate<number>('currentReviewGoodsId', 0)
  AppStorage.setOrCreate<number>('checkoutStoreId', 0)
  AppStorage.setOrCreate<boolean>('pendingLocationAfterLogin', false)
  AppStorage.setOrCreate<boolean>('pendingLocationLoginPrompt', false)
  AppStorage.setOrCreate<boolean>('isLoggedIn', false)
  await clearAllData()
  logInfo('Auth', '本地登录态与账号缓存已清理')
}

export function isLoggedIn(): boolean {
  return AppStorage.get<boolean>('isLoggedIn') || false
}

export function getLastRemoteErrorMessage(): string {
  return getLastApiErrorMessage()
}

// ============ 获取当前用户 ============
export function getCurrentUser(): User | undefined {
  return AppStorage.get<User>('user')
}

// ============ 购物车操作 ============
export function addToCart(item: CartItem): void {
  const savedCart: CartItem[] = AppStorage.get<CartItem[]>('cartItems') || []
  const cart: CartItem[] = savedCart.slice()
  const existIndex = cart.findIndex(c => c.goods.id === item.goods.id && c.storeId === item.storeId)
  if (existIndex >= 0) {
    const current: CartItem = cart[existIndex]
    cart[existIndex] = {
      goods: current.goods,
      quantity: current.quantity + item.quantity,
      storeId: current.storeId,
      storeName: current.storeName
    }
  } else {
    cart.push(item)
  }
  AppStorage.setOrCreate<CartItem[]>('cartItems', cart)
  logInfo('Cart', `加入购物车 goods=${item.goods.name} x${item.quantity} storeId=${item.storeId}`)
}

export function updateCartItemQuantity(goodsId: number, storeId: number, quantity: number): void {
  const savedCart: CartItem[] = AppStorage.get<CartItem[]>('cartItems') || []
  let cart: CartItem[] = savedCart.slice()
  if (quantity <= 0) {
    cart = cart.filter(c => !(c.goods.id === goodsId && c.storeId === storeId))
  } else {
    const itemIndex: number = cart.findIndex(c => c.goods.id === goodsId && c.storeId === storeId)
    if (itemIndex >= 0) {
      const current: CartItem = cart[itemIndex]
      cart[itemIndex] = {
        goods: current.goods,
        quantity: quantity,
        storeId: current.storeId,
        storeName: current.storeName
      }
    }
  }
  AppStorage.setOrCreate<CartItem[]>('cartItems', cart)
  logInfo('Cart', `更新购物车数量 goodsId=${goodsId} storeId=${storeId} quantity=${quantity}`)
}

export function clearCart(): void {
  AppStorage.setOrCreate<CartItem[]>('cartItems', [])
  logInfo('Cart', '清空购物车')
}

function setRemoteCart(cart: CartItem[]): void {
  AppStorage.setOrCreate<CartItem[]>('cartItems', cart)
}

export async function refreshCartFromServer(showErrorToast: boolean = true): Promise<CartItem[] | null> {
  if (!isLoggedIn()) {
    return null
  }
  const revision: number = cartRevision
  const remoteCart: CartItem[] | null = await fetchCartApi(showErrorToast)
  if (remoteCart === null) {
    return null
  }
  if (revision !== cartRevision) {
    return AppStorage.get<CartItem[]>('cartItems') || []
  }
  setRemoteCart(remoteCart)
  return remoteCart
}

export async function syncCartRemote(showErrorToast: boolean = true): Promise<boolean> {
  if (!isLoggedIn()) {
    return false
  }
  const revision: number = cartRevision
  const remoteCart: CartItem[] | null = await fetchCartApi(showErrorToast)
  if (remoteCart === null) {
    logWarn('Api', '同步购物车失败，保留本地购物车')
    return false
  }
  const localCart: CartItem[] = AppStorage.get<CartItem[]>('cartItems') || []
  const shouldMigrateLocalCart: boolean = false
  // 首次接入后端时迁移已有本地购物车，避免用户升级后购物车商品丢失。
  if (shouldMigrateLocalCart && remoteCart.length === 0 && localCart.length > 0) {
    for (let i = 0; i < localCart.length; i++) {
      const localItem: CartItem = localCart[i]
      await addCartItemApi(localItem.goods.id, localItem.specId ?? 0, localItem.quantity, showErrorToast)
    }
    const migratedCart: CartItem[] | null = await fetchCartApi(showErrorToast)
    if (migratedCart !== null) {
      if (revision !== cartRevision) {
        return true
      }
      setRemoteCart(migratedCart)
      logInfo('Api', `迁移本地购物车 ${migratedCart.length} 条`)
      return true
    }
  }
  if (revision !== cartRevision) {
    return true
  }
  setRemoteCart(remoteCart)
  logInfo('Api', `同步购物车 ${remoteCart.length} 条`)
  return true
}

export async function addCartItemRemote(item: CartItem, showErrorToast: boolean = true): Promise<boolean> {
  return enqueueCartMutation(async (epoch: number): Promise<boolean> => {
    const remoteCart: CartItem[] | null = await addCartItemApi(item.goods.id,
      item.specId ?? 0, item.quantity, showErrorToast)
    if (remoteCart === null || epoch !== getAuthSessionEpoch()) {
      return false
    }
    setRemoteCart(remoteCart)
    return true
  })
}

export async function updateCartItemQuantityRemote(goodsId: number, quantity: number, specId: number = 0,
  showErrorToast: boolean = true): Promise<boolean> {
  return enqueueCartMutation(async (epoch: number): Promise<boolean> => {
    const remoteCart: CartItem[] | null = await updateCartItemQuantityApi(goodsId, specId, quantity, showErrorToast)
    if (remoteCart === null || epoch !== getAuthSessionEpoch()) {
      return false
    }
    setRemoteCart(remoteCart)
    return true
  })
}

export async function deleteCartItemRemote(goodsId: number, specId: number = 0,
  showErrorToast: boolean = true): Promise<boolean> {
  return enqueueCartMutation(async (epoch: number): Promise<boolean> => {
    const remoteCart: CartItem[] | null = await deleteCartItemApi(goodsId, specId, showErrorToast)
    if (remoteCart === null || epoch !== getAuthSessionEpoch()) {
      return false
    }
    setRemoteCart(remoteCart)
    return true
  })
}

export async function deleteCartItemsRemote(goodsIds: number[], showErrorToast: boolean = true): Promise<boolean> {
  return enqueueCartMutation(async (epoch: number): Promise<boolean> => {
    const remoteCart: CartItem[] | null = await deleteCartItemsApi(goodsIds, showErrorToast)
    if (remoteCart === null || epoch !== getAuthSessionEpoch()) {
      return false
    }
    setRemoteCart(remoteCart)
    return true
  })
}

export async function clearCartRemote(): Promise<boolean> {
  return enqueueCartMutation(async (epoch: number): Promise<boolean> => {
    const remoteCart: CartItem[] | null = await clearCartApi()
    if (remoteCart === null || epoch !== getAuthSessionEpoch()) {
      return false
    }
    setRemoteCart(remoteCart)
    return true
  })
}

function enqueueCartMutation(operation: (epoch: number) => Promise<boolean>): Promise<boolean> {
  const epoch: number = getAuthSessionEpoch()
  cartRevision += 1
  const result: Promise<boolean> = cartMutationQueue.then(async (): Promise<boolean> => {
    if (epoch !== getAuthSessionEpoch()) { return false }
    return await operation(epoch)
  })
  cartMutationQueue = result.then((): void => undefined).catch((): void => undefined)
  return result
}

export function getGoodsForStore(storeId: number): GoodsItem[] {
  const goodsMap: Record<string, GoodsItem[]> = AppStorage.get<Record<string, GoodsItem[]>>('allGoodsMap') || {}
  return goodsMap[storeId.toString()] || []
}

export function getAllStoresList(): StoreItem[] {
  return AppStorage.get<StoreItem[]>('allStores') || []
}

export function getStoresByOwner(ownerId: number): StoreItem[] {
  const stores: StoreItem[] = AppStorage.get<StoreItem[]>('allStores') || []
  return stores.filter(s => s.ownerId === ownerId)
}

// 地址同步去重：同一用户重复确认当前位置可能在服务端生成多条相同地址，
// 页面只保留一条，且优先保留默认标记和完整经纬度。
export function deduplicateAddresses(addresses: Address[]): Address[] {
  const result: Address[] = []
  for (let i = 0; i < addresses.length; i++) {
    const address: Address = addresses[i]
    const key: string = `${address.name}|${address.phone}|${address.address}|${address.detail}`
    const index: number = result.findIndex((item: Address) => {
      return `${item.name}|${item.phone}|${item.address}|${item.detail}` === key
    })
    if (index < 0) {
      result.push(address)
      continue
    }
    const existing: Address = result[index]
    existing.isDefault = existing.isDefault || address.isDefault
    if (existing.latitude === undefined && address.latitude !== undefined) {
      existing.latitude = address.latitude
    }
    if (existing.longitude === undefined && address.longitude !== undefined) {
      existing.longitude = address.longitude
    }
  }
  return result
}

// ============ 工具方法 ============
export function formatPrice(price: number): string {
  return '¥' + price.toFixed(2)
}

export function getFavorites(): Favorite[] {
  const user: User | undefined = AppStorage.get<User>('user')
  if (user === undefined || user === null) return []
  const favorites: Favorite[] = AppStorage.get<Favorite[]>('favoriteList') || []
  return favorites.filter(f => f.userId === user.id)
}

export function isFavorited(storeId: number): boolean {
  const user: User | undefined = AppStorage.get<User>('user')
  if (user === undefined || user === null) return false
  const favorites: Favorite[] = AppStorage.get<Favorite[]>('favoriteList') || []
  return favorites.some(f => f.storeId === storeId && f.userId === user.id)
}

// 商户获取自己店铺的订单
export function getMerchantOrders(merchantId: number): Order[] {
  const stores: StoreItem[] = getStoresByOwner(merchantId)
  const storeIds: number[] = stores.map(s => s.id)
  const orders: Order[] = AppStorage.get<Order[]>('orderList') || []
  return orders.filter(o => storeIds.includes(o.storeId))
}

// 商户金额与图表仅使用服务端结算/退款事件聚合，避免本地订单缓存产生第二套口径。
/** 获取商户统计聚合，统计页无需同步全量订单。 */
export async function fetchMerchantStatsRemote(storeId: number = 0): Promise<MerchantStatsAggregateData | null> {
  return fetchMerchantStatsApi(storeId)
}

export async function updateUserProfileRemote(username: string, phone: string, email: string,
  currentPassword: string = '', phoneCode: string = '', emailCode: string = ''): Promise<User | undefined> {
  const sessionEpoch: number = getAuthSessionEpoch()
  const ownerId: number = AppStorage.get<User>('user')?.id ?? 0
  if (ownerId <= 0 || !isLoggedIn()) { return undefined }
  currentUserSyncVersion += 1
  const user: User | undefined = await updateUserProfileApi(username, phone, email, currentPassword, phoneCode, emailCode)
  if (sessionEpoch !== getAuthSessionEpoch() || ownerId !== (AppStorage.get<User>('user')?.id ?? 0)
    || !isLoggedIn() || (user !== undefined && user.id !== ownerId)) { return undefined }
  currentUserSyncVersion += 1
  if (user === undefined) {
    logWarn('Api', '远程更新个人资料失败')
    return undefined
  }
  setStoredUser(user)
  await saveAllData()
  logInfo('Api', `远程更新个人资料成功 userId=${user.id}`)
  return user
}

export async function updateUserAvatarRemote(avatar: string): Promise<User | undefined> {
  const sessionEpoch: number = getAuthSessionEpoch()
  const ownerId: number = AppStorage.get<User>('user')?.id ?? 0
  if (ownerId <= 0 || !isLoggedIn()) { return undefined }
  currentUserSyncVersion += 1
  const user: User | undefined = await updateUserAvatarApi(avatar)
  if (sessionEpoch !== getAuthSessionEpoch() || ownerId !== (AppStorage.get<User>('user')?.id ?? 0)
    || !isLoggedIn() || (user !== undefined && user.id !== ownerId)) { return undefined }
  currentUserSyncVersion += 1
  if (user === undefined) { return undefined }
  setStoredUser(user)
  await saveAllData()
  return user
}

export async function rechargeBalanceRemote(amount: number): Promise<User | undefined> {
  const requestToken: string = getAuthToken()
  const requestUserId: number = AppStorage.get<User>('user')?.id ?? 0
  // 充值接口返回的是事务提交后的数据库用户；先让旧的 /auth/me 请求失效，
  // 避免它在充值完成后又把旧余额写回 AppStorage。
  currentUserSyncVersion += 1
  const user: User | undefined = await rechargeBalanceApi(amount)
  if (requestToken !== getAuthToken() || requestUserId !== (AppStorage.get<User>('user')?.id ?? 0)) {
    return undefined
  }
  // 充值期间若有新的页面同步请求启动，也必须在这里统一作废。
  currentUserSyncVersion += 1
  if (user !== undefined) {
    setStoredUser(user)
    await saveAllData()
  }
  return user
}

export async function syncCurrentUserFromServer(): Promise<User | undefined> {
  const sessionEpoch: number = getAuthSessionEpoch()
  const ownerId: number = AppStorage.get<User>('user')?.id ?? 0
  if (ownerId <= 0 || !isLoggedIn()) { return undefined }
  const requestVersion: number = currentUserSyncVersion + 1
  currentUserSyncVersion = requestVersion
  const user: User | undefined = await fetchCurrentUserApi()
  // 丢弃较早请求的返回值，避免旧余额覆盖手动刷新拿到的新余额。
  if (requestVersion !== currentUserSyncVersion || sessionEpoch !== getAuthSessionEpoch()
    || ownerId !== (AppStorage.get<User>('user')?.id ?? 0) || !isLoggedIn()
    || (user !== undefined && user.id !== ownerId)) {
    logWarn('Api', '忽略过期的当前用户同步结果')
    return undefined
  }
  if (user === undefined) {
    return undefined
  }
  setStoredUser(user)
  await saveAllData()
  return user
}

// ==================== 真实后端 API 接入（ApiService） ====================
// 以下方法统一调用后端；页面 onShow/关键操作处调用
// ==================== 认证 ====================

/**
 * 远程登录：成功返回用户并写入 AppStorage；失败返回 undefined
 */
export async function loginRemote(phone: string, password: string, loginType?: string,
  isCurrent: () => boolean = (): boolean => true): Promise<User | undefined> {
  const requestVersion: number = ++loginRequestVersion
  const sessionEpoch: number = getAuthSessionEpoch()
  const session: LoginSession | null = await apiLogin(phone, password, loginType)
  return completeRemoteLogin(session, requestVersion, sessionEpoch, isCurrent)
}

export async function loginByEmailRemote(phone: string, email: string, code: string, loginType: string,
  isCurrent: () => boolean = (): boolean => true): Promise<User | undefined> {
  const requestVersion: number = ++loginRequestVersion
  const sessionEpoch: number = getAuthSessionEpoch()
  const session: LoginSession | null = await apiLoginByEmail(phone, email, code, loginType)
  return completeRemoteLogin(session, requestVersion, sessionEpoch, isCurrent)
}

async function completeRemoteLogin(session: LoginSession | null, requestVersion: number, sessionEpoch: number,
  isCurrent: () => boolean): Promise<User | undefined> {
  if (requestVersion !== loginRequestVersion || sessionEpoch !== getAuthSessionEpoch() || !isCurrent()) {
    return undefined
  }
  if (session !== null) {
    const user: User = session.user
    // 内存身份与凭证在同一同步段提交，任何 await 之后都只操作这一会话。
    setAuthTokens(session.token, session.refreshToken)
    const committedEpoch: number = getAuthSessionEpoch()
    AppStorage.setOrCreate<string>('authToken', session.token)
    setStoredUser(user)
    AppStorage.setOrCreate<boolean>('isLoggedIn', true)
    try {
      await saveAuthTokens(session.token, session.refreshToken)
    } catch (_) {
      logWarn('Auth', '安全凭证无法写入设备密钥存储；本次运行可继续，重启后需要重新登录')
    }
    if (committedEpoch !== getAuthSessionEpoch()) { return undefined }
    registerPushForCurrentSession()
    // 登录成功后立即按当前账号同步地址，恢复默认配送地址；不能继续沿用上一个账号的定位缓存。
    if (user.role === UserRole.CUSTOMER) {
      await syncAddressesRemote()
      if (committedEpoch !== getAuthSessionEpoch()) { return undefined }
      await syncCartRemote()
    }
    if (committedEpoch !== getAuthSessionEpoch()) { return undefined }
    await saveAllData()
    if (committedEpoch !== getAuthSessionEpoch()) { return undefined }
    const roleName: string = user.role === UserRole.ADMIN
      ? '管理端'
      : user.role === UserRole.MERCHANT ? '商户'
      : user.role === UserRole.RIDER ? '骑手' : '用户'
    logInfo('Api', `远程登录成功 userId=${user.id} role=${roleName}`)
    return user
  }
  logWarn('Api', '远程登录失败')
  return undefined
}

/**
 * 远程注册：成功返回用户；失败返回 undefined
 */
export async function registerRemote(username: string, phone: string, email: string, code: string, password: string, role: UserRole): Promise<User | undefined> {
  const user: User | null = await apiRegister(username, phone, email, code, password, role)
  if (user !== null) {
    logInfo('Api', `远程注册成功 userId=${user.id}`)
    return user
  }
  logWarn('Api', '远程注册失败')
  return undefined
}

/**
 * 远程修改密码：成功后服务端会把所有旧 token 判为失效，
 * 因此调用方必须在成功后立刻清理本地登录态并回登录页。
 */
export async function changePasswordRemote(oldPassword: string, newPassword: string): Promise<boolean> {
  const ok: boolean = await changePasswordApi(oldPassword, newPassword)
  if (!ok) {
    logWarn('Api', '远程修改密码失败')
  }
  return ok
}

// ==================== 数据拉取 ====================

/** 从后端拉取首页分类；服务端暂时无数据时保留默认导航，避免首页出现空白区域。 */
export async function syncCategoriesFromServer(canApply: () => boolean): Promise<boolean> {
  const remoteCategories: Category[] | null = await fetchCategoriesResultApi()
  if (remoteCategories === null || !canApply()) { return false }
  const defaults: Category[] = createDefaultCategories()
  if (remoteCategories.length === 0) {
    AppStorage.setOrCreate<Category[]>('categoryList', defaults)
    return true
  }
  const categories: Category[] = remoteCategories.map((remote: Category) => {
    const fallback: Category | undefined = defaults.find((item: Category) => item.id === remote.id)
    const category: Category = {
      id: remote.id,
      name: (remote.name ?? '').trim() === '' && fallback !== undefined ? fallback.name : (remote.name ?? ''),
      icon: (remote.icon ?? '').trim() === '' && fallback !== undefined ? fallback.icon : (remote.icon ?? ''),
      color: (remote.color ?? '').trim() === '' && fallback !== undefined ? fallback.color : (remote.color ?? '')
    }
    return category
  })
  AppStorage.setOrCreate<Category[]>('categoryList', categories)
  return true
}

/**
 * 从后端拉取店铺列表并写入 allStores（首页 onShow 调用）
 */
export async function syncStoresFromServer(canApply: () => boolean = (): boolean => true): Promise<boolean> {
  const user: User | undefined = AppStorage.get<User>('user')
  if (user?.role === UserRole.MERCHANT) { await syncMerchantStoresRemote(); return true }
  const epoch: number = getAuthSessionEpoch()
  const owner: number = user?.id ?? 0
  const loggedIn: boolean = isLoggedIn()
  const version: number = ++storesSyncVersion
  const latitude: number | undefined = getCurrentLatitude()
  const longitude: number | undefined = getCurrentLongitude()
  const stores: StoreItem[] | null = await fetchStoresResultApi(undefined, latitude, longitude)
  if (!canApply() || epoch !== getAuthSessionEpoch() || owner !== (AppStorage.get<User>('user')?.id ?? 0)
    || loggedIn !== isLoggedIn() || version !== storesSyncVersion || latitude !== getCurrentLatitude()
    || longitude !== getCurrentLongitude()) { return false }
  if (stores === null) { return false }
  AppStorage.setOrCreate<StoreItem[]>('allStores', stores)
  return true
}

/**
 * 从后端拉取指定店铺商品并写入 allGoodsMap
 */
export async function syncGoodsFromServer(storeId: number): Promise<boolean> {
  const epoch: number = getAuthSessionEpoch()
  const owner: number = AppStorage.get<User>('user')?.id ?? 0
  const loggedIn: boolean = isLoggedIn()
  const key: string = storeId.toString()
  const version: number = (goodsSyncVersions[key] ?? 0) + 1
  goodsSyncVersions[key] = version
  const goods: GoodsItem[] | null = await fetchStoreGoodsResultApi(storeId)
  if (goods === null || epoch !== getAuthSessionEpoch() || owner !== (AppStorage.get<User>('user')?.id ?? 0)
    || loggedIn !== isLoggedIn() || version !== goodsSyncVersions[key]) { return false }
  const goodsMap: Record<string, GoodsItem[]> = AppStorage.get<Record<string, GoodsItem[]>>('allGoodsMap') ?? {}
  goodsMap[key] = goods
  AppStorage.setOrCreate('allGoodsMap', goodsMap)
  return true
}

/**
 * 从后端拉取当前用户订单并写入 orderList
 */
export async function syncUserOrdersFromServer(): Promise<void> {
  // 该状态仅属于用户端（CUSTOMER）；商户/管理员不调用，避免用本人购买单覆盖其店铺订单列表。
  const syncUser: User | undefined = AppStorage.get<User>('user')
  if (syncUser === undefined || syncUser === null || syncUser.role !== UserRole.CUSTOMER) {
    logInfo('Api', '非用户角色，跳过用户订单同步')
    return
  }
  const owner: number = deliveryCustomerId()
  if (owner <= 0) { clearDeliveryForms(); return }
  const epoch: number = deliveryRevision()
  const requestVersion: number = ++orderSyncVersion
  const orders: Order[] | null = await fetchUserOrdersApi()
  if (owner !== deliveryCustomerId() || epoch !== deliveryRevision() || requestVersion !== orderSyncVersion) { return }
  if (orders === null) {
    logWarn('Api', '同步用户订单失败，保留当前订单列表')
    return
  }

  syncDeliveryForms(orders, owner, epoch)
  // 后端返回空数组也必须覆盖本地数据，避免启动时的模拟订单残留在真实订单页面。
  AppStorage.setOrCreate<Order[]>('orderList', orders)
  const user: User | undefined = AppStorage.get<User>('user')
  if (user !== undefined && user !== null) {
    user.orders = orders
    setStoredUser(user)
  }
  await saveAllData()
  logInfo('Api', `同步用户订单 ${orders.length} 条`)
}

export async function fetchOrderDetailRemote(orderId: number, showErrorToast: boolean = true): Promise<Order | null> {
  const sessionEpoch: number = getAuthSessionEpoch()
  const ownerId: number = AppStorage.get<User>('user')?.id ?? 0
  if (ownerId <= 0 || !isLoggedIn()) { return null }
  const key: string = orderId.toString()
  const version: number = (orderDetailSyncVersions[key] ?? 0) + 1
  orderDetailSyncVersions[key] = version
  const order: Order | null = await fetchOrderDetailApi(orderId, showErrorToast)
  if (order === null || sessionEpoch !== getAuthSessionEpoch() || !isLoggedIn()
    || ownerId !== (AppStorage.get<User>('user')?.id ?? 0) || version !== orderDetailSyncVersions[key]) {
    return null
  }
  const orders: Order[] = AppStorage.get<Order[]>('orderList') || []
  const index: number = orders.findIndex(item => item.id === order.id)
  if (index >= 0) {
    orders[index] = order
  } else {
    orders.unshift(order)
  }
  AppStorage.setOrCreate<Order[]>('orderList', orders)
  logInfo('Api', `远程查询订单详情 orderId=${orderId}`)
  return order
}

/**
 * 从后端拉取商户订单并写入 orderList（商户端 onShow 调用）
 */
export async function syncMerchantOrdersFromServer(): Promise<void> {
  const user: User | undefined = AppStorage.get<User>('user')
  if (!isLoggedIn() || user === undefined || user.id <= 0 || user.role !== UserRole.MERCHANT) { return }
  const owner: number = user.id
  const epoch: number = getAuthSessionEpoch()
  const version: number = ++orderSyncVersion
  const orders: Order[] | null = await fetchMerchantOrdersApi()
  const current: User | undefined = AppStorage.get<User>('user')
  if (orders === null || !isLoggedIn() || epoch !== getAuthSessionEpoch() || owner !== current?.id
    || current?.role !== UserRole.MERCHANT || version !== orderSyncVersion) { return }
  AppStorage.setOrCreate<Order[]>('orderList', orders)
}

// ==================== 订单操作 ====================

/**
 * 远程下单：成功返回服务端订单；失败返回 null
 * idempotencyKey：防重复提交 token，服务端 Redis SET NX 拦截连点/网络重放
 */
export async function createOrderRemote(storeId: number, cartItems: CartItem[], addressId: number, couponId: number, remark: string, checkoutGoodsIds: number[], expectTime: string, idempotencyKey: string, deliveryType: string = 'DELIVERY', setmeals: SetmealOrder[] = [], feedback: OrderCreateFeedback | undefined = undefined, distanceConfirmed: boolean = false): Promise<Order | null> {
  const epoch: number = getAuthSessionEpoch()
  const ownerId: number = AppStorage.get<User>('user')?.id ?? 0
  if (ownerId <= 0 || AppStorage.get<boolean>('isLoggedIn') !== true) { return null }
  const order: Order | null = await createOrderApi(storeId, cartItems, addressId, couponId, remark, checkoutGoodsIds, expectTime, idempotencyKey, deliveryType, setmeals, feedback, distanceConfirmed)
  if (epoch !== getAuthSessionEpoch() || ownerId !== (AppStorage.get<User>('user')?.id ?? 0)
    || AppStorage.get<boolean>('isLoggedIn') !== true) { return null }
  if (order !== null) {
    const orders: Order[] = AppStorage.get<Order[]>('orderList') || []
    const existingIndex: number = orders.findIndex((stored: Order) => stored.id === order.id)
    if (existingIndex >= 0) {
      orders[existingIndex] = order
    } else {
      orders.unshift(order)
    }
    AppStorage.setOrCreate('orderList', orders)
    const user: User | undefined = AppStorage.get<User>('user')
    if (user !== undefined && user !== null) {
      user.orders = orders
      setStoredUser(user)
    }
    saveAllData()
    logInfo('Api', `远程下单成功 orderId=${order.id}`)
  }
  return order
}

async function updateStoredOrder(orderId: number, knownOrder?: Order): Promise<Order | null> {
  const owner: number = deliveryCustomerId()
  const epoch: number = deliveryRevision()
  const sessionEpoch: number = getAuthSessionEpoch()
  const userId: number = AppStorage.get<User>('user')?.id ?? 0
  const order: Order | null = knownOrder ?? await fetchOrderDetailApi(orderId)
  if (order === null || !isLoggedIn() || userId <= 0 || owner !== deliveryCustomerId() || epoch !== deliveryRevision()
    || sessionEpoch !== getAuthSessionEpoch() || userId !== (AppStorage.get<User>('user')?.id ?? 0)) {
    return null
  }
  const orders: Order[] = AppStorage.get<Order[]>('orderList') ?? []
  const index: number = orders.findIndex((item: Order) => item.id === order.id)
  if (index >= 0) {
    orders[index] = order
  } else {
    orders.unshift(order)
  }
  AppStorage.setOrCreate<Order[]>('orderList', orders)
  const user: User | undefined = AppStorage.get<User>('user')
  if (user !== undefined && user !== null && user.id === userId) {
    user.orders = orders
    setStoredUser(user)
  }
  syncDeliveryForms(orders, owner, epoch)
  await saveAllData()
  return order
}

/**
 * 远程取消订单：仅同步被操作的订单，避免为一条状态变化拉取全部历史。
 */
export async function cancelOrderRemote(orderId: number): Promise<boolean> {
  const epoch: number = getAuthSessionEpoch()
  const owner: number = AppStorage.get<User>('user')?.id ?? 0
  const ok: boolean = await cancelOrderApi(orderId)
  if (epoch !== getAuthSessionEpoch() || owner !== (AppStorage.get<User>('user')?.id ?? 0) || !isLoggedIn()) { return false }
  if (ok) {
    await updateStoredOrder(orderId)
    logInfo('Api', `远程取消订单 orderId=${orderId}`)
  }
  return ok
}

/**
 * 支付待付款订单：保留服务端返回的支付阶段，并同步订单与账户余额。
 */
export async function payOrderRemote(orderId: number, channel: string, mode: string = 'QR', paymentPassword: string = ''): Promise<Order | null> {
  const sessionEpoch: number = getAuthSessionEpoch()
  const order: Order | null = await payOrderApi(orderId, channel, mode, paymentPassword)
  if (sessionEpoch !== getAuthSessionEpoch()) { return null }
  if (order !== null) {
    await updateStoredOrder(orderId, order)
    if (sessionEpoch !== getAuthSessionEpoch()) { return null }
    await syncCurrentUserFromServer()
    if (sessionEpoch !== getAuthSessionEpoch()) { return null }
    logInfo('Api', `支付订单成功 orderId=${orderId} 状态=${order.status}`)
  }
  return order
}

/** 查询第三方支付状态并同步订单；不直接把待支付订单当作余额支付。 */
export async function queryPaymentRemote(orderId: number): Promise<Order | null> {
  const sessionEpoch: number = getAuthSessionEpoch()
  const order: Order | null = await queryPaymentApi(orderId)
  if (sessionEpoch !== getAuthSessionEpoch()) { return null }
  if (order !== null) {
    await updateStoredOrder(orderId, order)
    if (sessionEpoch !== getAuthSessionEpoch()) { return null }
    if (order.status !== 0) {
      await syncCurrentUserFromServer()
      if (sessionEpoch !== getAuthSessionEpoch()) { return null }
    }
  }
  return order
}

/**
 * 图文评价图片上传：返回可访问的完整地址（失败返回空串）
 * 关闭网络层自动 Toast，由调用页面统一提示一次，避免多张失败时提示互相覆盖。
 */
export async function uploadReviewImageRemote(fileUri: string): Promise<string> {
  const result: UploadResult | null = await uploadImageApi(fileUri, false)
  if (result === null || result.url === '') {
    return ''
  }
  return result.url.startsWith('/') ? getApiBaseUrl() + result.url : result.url
}

/** 首页限时秒杀专区数据 */
export async function fetchSeckillsRemote(limit: number = 6): Promise<SeckillItem[]> {
  return await fetchSeckillsApi(limit, getCurrentLatitude(), getCurrentLongitude())
}

/** 榜单：店铺榜 */
export async function fetchRankStoresRemote(limit: number = 10): Promise<StoreItem[]> {
  return await fetchRankStoresApi(limit, getCurrentLatitude(), getCurrentLongitude())
}

/** 榜单：菜品热销榜 */
export async function fetchRankGoodsRemote(limit: number = 10): Promise<SpecialGoodsItem[]> {
  return await fetchRankGoodsApi(limit, getCurrentLatitude(), getCurrentLongitude())
}

/** 凑单提示（还差多少元起送 + 店内可凑单菜品） */
export async function fetchBundleRemote(storeId: number, amount: number,
  showErrorToast: boolean = true): Promise<BundleInfo | null> {
  return await fetchBundleApi(storeId, amount, showErrorToast)
}

/** 商户维护菜品多规格（整体覆盖，空数组表示清空规格） */
export async function updateGoodsSpecsRemote(goodsId: number, specs: GoodsSpec[]): Promise<GoodsItem | null> {
  return await updateMerchantGoodsSpecsApi(goodsId, specs)
}

/** 当前收货地址的经纬度（未定位时返回 undefined，由后端按店铺自带距离展示） */
function getCurrentLatitude(): number | undefined {
  const address: Address | undefined = AppStorage.get<Address>('currentAddress')
  return Number.isFinite(address?.latitude) && Number.isFinite(address?.longitude) ? address?.latitude : undefined
}

function getCurrentLongitude(): number | undefined {
  return getCurrentLatitude() !== undefined ? AppStorage.get<Address>('currentAddress')?.longitude : undefined
}

/**
 * 远程确认收货：同步本地订单状态
 */
export async function confirmOrderRemote(orderId: number): Promise<boolean> {
  const epoch: number = getAuthSessionEpoch()
  const owner: number = AppStorage.get<User>('user')?.id ?? 0
  const ok: boolean = await confirmOrderApi(orderId)
  if (epoch !== getAuthSessionEpoch() || owner !== (AppStorage.get<User>('user')?.id ?? 0) || !isLoggedIn()) { return false }
  if (ok) {
    await updateStoredOrder(orderId)
    logInfo('Api', `远程确认收货 orderId=${orderId}`)
  }
  return ok
}

/**
 * 远程申请退款：返回实际申请记录，幂等重放可能返回已处理终态，由页面重读订单与进度。
 */
export async function applyRefundRemote(orderId: number, reasonType: string, reason: string,
  idempotencyKey: string = '', amount?: number, evidenceImages: string[] = []): Promise<RefundRecord | null> {
  const sessionEpoch: number = getAuthSessionEpoch()
  const record: RefundRecord | null = await applyRefundApi(orderId, reasonType, reason, idempotencyKey, amount, evidenceImages)
  if (sessionEpoch !== getAuthSessionEpoch()) { return null }
  if (record !== null) {
    logInfo('Api', `远程申请退款 orderId=${orderId} refundId=${record.id}`)
    return record
  }
  logWarn('Api', '远程申请退款失败')
  return null
}

/**
 * 远程商户订单流转：action = accept(接单)/ready(出餐完成，进入骑手待取餐池)/deliver/complete。
 * 出餐必须用 ready：deliver 会直接把订单推到配送中，订单就再也不会出现在骑手抢单池里。
 */
export async function merchantActionRemote(orderId: number, action: string): Promise<boolean> {
  const epoch: number = getAuthSessionEpoch()
  const owner: number = AppStorage.get<User>('user')?.id ?? 0
  const ok: boolean = await merchantActionApi(orderId, action)
  if (epoch !== getAuthSessionEpoch() || owner !== (AppStorage.get<User>('user')?.id ?? 0) || !isLoggedIn()) { return false }
  if (ok) {
    await syncMerchantOrdersFromServer()
    logInfo('Api', `商户操作成功 orderId=${orderId} action=${action}`)
  }
  return ok
}

// ==================== 用户中心同步 ====================

/**
 * 远程收藏切换：返回最新收藏状态（true=已收藏）
 */
export async function toggleFavoriteRemote(storeId: number): Promise<boolean> {
  const favorited: boolean = await toggleFavoriteApi(storeId)
  const errorMessage: string = getLastApiErrorMessage()
  if (errorMessage !== '') {
    logWarn('Api', `远程收藏操作失败 storeId=${storeId} message=${errorMessage}`)
    return false
  }
  await syncFavoritesRemote()
  logInfo('Api', `远程收藏切换 storeId=${storeId} 结果=${favorited}`)
  return favorited
}

/**
 * 从后端拉取收藏列表并写入 favoriteList
 */
export async function syncFavoritesRemote(): Promise<void> {
  const sessionEpoch: number = getAuthSessionEpoch()
  const ownerId: number = AppStorage.get<User>('user')?.id ?? 0
  if (ownerId <= 0 || !isLoggedIn()) { return }
  const requestVersion: number = ++favoriteSyncVersion
  const remoteFavorites: Favorite[] | null = await fetchFavoritesResultApi()
  if (remoteFavorites === null) { return }
  if (sessionEpoch !== getAuthSessionEpoch() || ownerId !== (AppStorage.get<User>('user')?.id ?? 0)
    || requestVersion !== favoriteSyncVersion || !isLoggedIn()) { return }
  // 用发起请求的账号归属补齐店铺视图，旧会话响应不得污染当前账号。
  const favorites: Favorite[] = remoteFavorites.map((favorite: Favorite) => {
    favorite.userId = ownerId
    return favorite
  })
  AppStorage.setOrCreate<Favorite[]>('favoriteList', favorites)
  logInfo('Api', `同步收藏 ${favorites.length} 条`)
}

/**
 * 从后端拉取优惠券并写入 couponList
 */
export async function syncCouponsRemote(showErrorToast: boolean = true): Promise<boolean> {
  const epoch: number = getAuthSessionEpoch()
  const ownerId: number = AppStorage.get<User>('user')?.id ?? 0
  if (ownerId <= 0 || AppStorage.get<boolean>('isLoggedIn') !== true) { return false }
  const coupons: Coupon[] | null = await fetchCouponsApi(showErrorToast)
  if (epoch !== getAuthSessionEpoch() || ownerId !== (AppStorage.get<User>('user')?.id ?? 0)
    || AppStorage.get<boolean>('isLoggedIn') !== true) { return false }
  if (coupons === null) {
    logWarn('Api', '同步优惠券失败，保留本地优惠券')
    return false
  }
  AppStorage.setOrCreate<Coupon[]>('couponList', coupons)
  logInfo('Api', `同步优惠券 ${coupons.length} 张`)
  return true
}

/**
 * 远程领取优惠券
 */
export async function claimCouponRemote(storeId: number, name: string, threshold: number, amount: number): Promise<boolean> {
  const ok: boolean = await claimCouponApi(storeId, name, threshold, amount)
  if (ok) {
    await syncCouponsRemote()
    logInfo('Api', `远程领券成功 ${name}`)
  }
  return ok
}

/**
 * 从后端拉取商户自己的店铺并合并进 allStores
 */
export async function syncMerchantStoresRemote(): Promise<void> {
  const user: User | undefined = AppStorage.get<User>('user')
  if (!isLoggedIn() || user === undefined || user.id <= 0 || user.role !== UserRole.MERCHANT) { return }
  const owner: number = user.id
  const epoch: number = getAuthSessionEpoch()
  const version: number = ++merchantStoresSyncVersion
  const stores: StoreItem[] | null = await fetchMerchantStoresResultApi()
  const current: User | undefined = AppStorage.get<User>('user')
  if (stores === null || !isLoggedIn() || epoch !== getAuthSessionEpoch() || owner !== current?.id
    || current?.role !== UserRole.MERCHANT || version !== merchantStoresSyncVersion) { return }
  AppStorage.setOrCreate<StoreItem[]>('allStores', stores)
}

/**
 * 从后端搜索店铺
 */
export async function searchStoresRemote(keyword: string): Promise<StoreItem[]> {
  const currentAddress: Address | null = AppStorage.get<Address>('currentAddress') ?? null
  const latitude: number | undefined = currentAddress !== null ? currentAddress.latitude : undefined
  const longitude: number | undefined = currentAddress !== null ? currentAddress.longitude : undefined
  const result: StoreItem[] = await searchStoresApi(keyword, latitude, longitude)
  logInfo('Api', `远程搜索 keyword=${keyword} 结果=${result.length} 条`)
  return result
}

/**
 * 远程提交订单评价
 */
export async function submitReviewRemote(orderId: number, goodsId: number, rating: number, content: string, tags: string[], images: string[], anonymous: number): Promise<boolean> {
  const ok: boolean = await submitReviewApi(orderId, goodsId, rating, content, tags, images, anonymous)
  if (ok) {
    logInfo('Api', `远程提交评价 orderId=${orderId} 评分=${rating}`)
  }
  return ok
}

/**
 * 从后端拉取店铺评价
 */
export async function syncStoreReviewsRemote(storeId: number): Promise<void> {
  const epoch: number = getAuthSessionEpoch()
  const owner: number = AppStorage.get<User>('user')?.id ?? 0
  const reviews: Review[] | null = await fetchStoreReviewsResultApi(storeId)
  if (reviews === null || epoch !== getAuthSessionEpoch() || owner !== (AppStorage.get<User>('user')?.id ?? 0)) { return }
  AppStorage.setOrCreate<Review[]>('reviewList', reviews)
  logInfo('Api', `同步店铺评价 storeId=${storeId} ${reviews.length} 条`)
}

/**
 * 商户端：拉取本店收到的评价
 */
export async function syncMerchantReviewsRemote(): Promise<Review[]> {
  const reviews: Review[] = await fetchMerchantReviewsApi()
  logInfo('Api', `同步商户评价 ${reviews.length} 条`)
  return reviews
}

/**
 * 商户端：回复评价
 */
export async function replyReviewRemote(reviewId: number, reply: string): Promise<boolean> {
  return await replyReviewApi(reviewId, reply)
}

// ============ 骑手端（四端改造） ============

export async function fetchRiderProfileRemote(showErrorToast: boolean = true): Promise<Rider | null> {
  return await fetchRiderProfileApi(showErrorToast)
}

export async function setRiderStatusRemote(online: number): Promise<Rider | null> {
  return await setRiderStatusApi(online)
}

export async function syncRiderPoolRemote(): Promise<Order[]> {
  return await fetchRiderPoolApi()
}

export async function syncRiderOrdersRemote(): Promise<Order[]> {
  return await fetchRiderOrdersApi()
}

/**
 * 骑手位置上报：读取设备当前位置 → 逆地理编码成可读地址 → PUT /api/rider/range/location。
 * 用途：接单时定位一次；配送途中按固定间隔实时上报（平台据此知道骑手在哪）。
 * 定位权限被拒或定位失败时返回 false（不抛错，由调用方决定是否提示）。
 */
export async function reportRiderLocationRemote(): Promise<boolean> {
  const context: common.UIAbilityContext | undefined =
    AppStorage.get<common.UIAbilityContext>('appContext')
  if (context === undefined) {
    logWarn('Rider', '骑手位置上报失败：appContext 不可用')
    return false
  }
  try {
    const granted: boolean = await requestLocationPermission(context)
    if (!granted) {
      logWarn('Rider', '骑手位置上报失败：未获得定位权限')
      return false
    }
    const position: GeoPosition = await getCurrentPosition(context)
    // 逆地理编码：显示"我的当前位置"没有信息量，要的是"沈阳市沈河区xx路"
    const address: string = await reverseGeocodePosition(position)
    const updated: Rider | null = await updateRiderLocationApi(position.latitude, position.longitude,
      address.trim() === '' ? '地图定位' : address.trim())
    if (updated === null) {
      logWarn('Rider', '骑手位置上报失败：接口未返回数据')
      return false
    }
    logInfo('Rider', `骑手位置已上报：${address.trim()}（${position.latitude},${position.longitude}）`)
    return true
  } catch (err) {
    logWarn('Rider', `骑手位置上报异常：${JSON.stringify(err)}`)
    return false
  }
}

// ============ 配送途中全局位置上报 ============
// 骑手接单后需要持续上报位置，不能因为切页就中断（例如从"抢单大厅"切到"我的配送单"时）。
// 这里维护模块级定时器，与页面生命周期脱钩，只在无配送中订单或退出登录时停止。
let riderLocationTimer: number = -1

/** 开启配送途中实时定位（接单后 / 有配送中订单时调用；重复调用幂等，立刻补一次上报）。 */
export function startRiderLocationTimer(intervalMs: number = 30000): void {
  if (riderLocationTimer >= 0) {
    return
  }
  riderLocationTimer = setInterval(() => { reportRiderLocationRemote() }, intervalMs)
  logInfo('Rider', `开始配送途中位置定时上报（每 ${intervalMs / 1000} 秒一次）`)
  // 接单/取餐后立刻补一次，不等第一个周期
  reportRiderLocationRemote()
}

/** 停止配送途中位置上报（名下无配送中订单 / 退出登录时调用）。 */
export function stopRiderLocationTimer(): void {
  if (riderLocationTimer >= 0) {
    clearInterval(riderLocationTimer)
    riderLocationTimer = -1
    logInfo('Rider', '已无配送中订单，停止位置定时上报')
  }
}

export async function grabOrderRemote(orderId: number, showErrorToast: boolean = true): Promise<boolean> {
  return await grabOrderApi(orderId, showErrorToast)
}

export async function pickupOrderRemote(orderId: number, showErrorToast: boolean = true): Promise<boolean> {
  return await pickupOrderApi(orderId, showErrorToast)
}

export async function deliverOrderRemote(orderId: number, showErrorToast: boolean = true): Promise<boolean> {
  return await deliverOrderApi(orderId, showErrorToast)
}

// ============ 内容管理（Banner / 公告） ============

export async function syncBannersRemote(): Promise<Banner[]> {
  return await fetchBannersApi()
}

export async function syncAnnouncementsRemote(): Promise<Announcement[]> {
  return await fetchAnnouncementsApi()
}

// ============ 管理端：骑手管理 / 内容管理 ============

export async function syncAdminRidersRemote(): Promise<Rider[]> {
  return await fetchAdminRidersApi()
}

export async function updateRiderStatusRemote(riderId: number, status: number): Promise<boolean> {
  return await updateRiderStatusApi(riderId, status)
}

export async function syncAdminBannersRemote(): Promise<Banner[]> {
  return await fetchAdminBannersApi()
}

export async function createBannerRemote(title: string, subtitle: string, image: string, color: string,
                                         linkType: string, linkValue: string, sort: number): Promise<boolean> {
  return await createBannerApi(title, subtitle, image, color, linkType, linkValue, sort)
}

export async function updateBannerStatusRemote(bannerId: number, status: number): Promise<boolean> {
  return await updateBannerStatusApi(bannerId, status)
}

export async function deleteBannerRemote(bannerId: number): Promise<boolean> {
  return await deleteBannerApi(bannerId)
}

export async function syncAdminAnnouncementsRemote(): Promise<Announcement[]> {
  return await fetchAdminAnnouncementsApi()
}

export async function createAnnouncementRemote(title: string, content: string): Promise<boolean> {
  return await createAnnouncementApi(title, content)
}

export async function updateAnnouncementStatusRemote(announcementId: number, status: number): Promise<boolean> {
  return await updateAnnouncementStatusApi(announcementId, status)
}

export async function deleteAnnouncementRemote(announcementId: number): Promise<boolean> {
  return await deleteAnnouncementApi(announcementId)
}

interface CheckoutAddressSelection {
  previousAddressId: number
  defaultAddressId: number
}

/**
 * 从后端拉取地址并写入 addressList
 */
export async function syncAddressesRemote(showErrorToast: boolean = true,
  checkoutSelection?: CheckoutAddressSelection): Promise<boolean> {
  if (!isLoggedIn()) {
    logWarn('Api', '同步地址跳过：用户未登录')
    return false
  }
  const requestVersion: number = ++addressSyncVersion
  const sessionEpoch: number = getAuthSessionEpoch()
  const userId: number = AppStorage.get<User>('user')?.id ?? 0
  AppStorage.setOrCreate<string>('addressSyncState', 'loading')
  const remoteAddresses: Address[] | null = await fetchAddressesApi(showErrorToast)
  if (requestVersion !== addressSyncVersion || !isAddressSessionCurrent(sessionEpoch, userId)) {
    return false
  }
  const currentAddress: Address | null = AppStorage.get<Address>('currentAddress') ?? null
  const selectedId: number = currentAddress?.id ?? AppStorage.get<number>('pendingAddressId') ?? 0
  if (remoteAddresses === null) {
    AppStorage.setOrCreate<number>('pendingAddressId', selectedId)
    AppStorage.setOrCreate<string>('addressSyncState', 'failed')
    return false
  }
  const addresses: Address[] = deduplicateAddresses(remoteAddresses)
    .filter((address: Address) => address.name !== '当前位置')
  AppStorage.setOrCreate<Address[]>('addressList', addresses)
  const selectedAddress: Address | undefined = selectedId > 0
    ? addresses.find((address: Address) => address.id === selectedId)
    : undefined
  const defaultAddress: Address | undefined = addresses.find((address: Address) => address.isDefault)
  // 只使用服务端最新默认地址，并保留请求期间用户主动更换的收货地址。
  const checkoutDefault: Address | undefined = checkoutSelection !== undefined
    && selectedId === checkoutSelection.previousAddressId
    && defaultAddress?.id === checkoutSelection.defaultAddressId ? defaultAddress : undefined
  const nextAddress: Address | undefined = checkoutDefault ?? selectedAddress ?? defaultAddress ?? addresses[0]
  AppStorage.setOrCreate<Address | null>('currentAddress', nextAddress ?? null)
  AppStorage.setOrCreate<number>('pendingAddressId', 0)
  AppStorage.setOrCreate<string>('addressSyncState', 'ready')
  await saveAllData()
  logInfo('Api', `同步地址 ${remoteAddresses.length} 条，去重后 ${addresses.length} 条`)
  return true
}

/**
 * 远程新增地址
 */
export async function addAddressRemote(name: string, phone: string, detail: string, isDefault: boolean,
  latitude?: number, longitude?: number, mapAddress?: string, doorDetail?: string, tag?: string): Promise<boolean> {
  const address: Address | null = await addAddressRemoteAndGet(name, phone, detail, isDefault,
    latitude, longitude, mapAddress, doorDetail, tag)
  return address !== null
}

export async function addAddressRemoteAndGet(name: string, phone: string, detail: string, isDefault: boolean,
  latitude?: number, longitude?: number, mapAddress?: string, doorDetail?: string,
  tag?: string): Promise<Address | null> {
  const sessionEpoch: number = getAuthSessionEpoch()
  const userId: number = AppStorage.get<User>('user')?.id ?? 0
  const address: Address | null = await addAddressAndFetchApi(name, phone, detail, isDefault, latitude, longitude,
    mapAddress, doorDetail, tag)
  if (address === null || !isAddressSessionCurrent(sessionEpoch, userId)) {
    return null
  }
  const cached: Address[] = AppStorage.get<Address[]>('addressList') || []
  const merged: Address[] = [address]
  for (let i = 0; i < cached.length; i++) {
    const item: Address = cached[i]
    if (item.id === address.id) {
      continue
    }
    const copy: Address = {
      id: item.id,
      name: item.name,
      phone: item.phone,
      address: item.address,
      detail: item.detail,
      isDefault: address.isDefault ? false : item.isDefault,
      tag: item.tag,
      latitude: item.latitude,
      longitude: item.longitude
    }
    merged.push(copy)
  }
  const localAddresses: Address[] = deduplicateAddresses(merged)
  AppStorage.setOrCreate<Address[]>('addressList', localAddresses)
  const currentAddress: Address | null = AppStorage.get<Address>('currentAddress') ?? null
  if (address.isDefault || currentAddress === null) {
    AppStorage.setOrCreate<Address>('currentAddress', address)
  }
  await saveAllData()
  if (!isAddressSessionCurrent(sessionEpoch, userId)) { return null }
  await syncAddressesRemote(false)
  if (!isAddressSessionCurrent(sessionEpoch, userId)) { return null }
  logInfo('Api', `远程新增地址成功 addressId=${address.id}`)
  return address
}

function isAddressSessionCurrent(sessionEpoch: number, userId: number): boolean {
  return isLoggedIn() && sessionEpoch === getAuthSessionEpoch() && userId === (AppStorage.get<User>('user')?.id ?? 0)
}

/**
 * 远程删除地址
 */
export async function deleteAddressRemote(addressId: number): Promise<boolean> {
  const sessionEpoch: number = getAuthSessionEpoch()
  const userId: number = AppStorage.get<User>('user')?.id ?? 0
  const ok: boolean = await deleteAddressApi(addressId)
  if (!ok || !isAddressSessionCurrent(sessionEpoch, userId)) { return false }

  await syncAddressesRemote()
  if (!isAddressSessionCurrent(sessionEpoch, userId)) { return false }
  logInfo('Api', `远程删除地址 addressId=${addressId}`)
  return true
}

export async function updateAddressRemote(addressId: number, name: string, phone: string, detail: string,
  isDefault: boolean, latitude?: number, longitude?: number, mapAddress?: string,
  doorDetail?: string, tag?: string): Promise<boolean> {
  const sessionEpoch: number = getAuthSessionEpoch()
  const userId: number = AppStorage.get<User>('user')?.id ?? 0
  const ok: boolean = await updateAddressApi(addressId, name, phone, detail, isDefault, latitude, longitude,
    mapAddress, doorDetail, tag)
  if (!ok || !isAddressSessionCurrent(sessionEpoch, userId)) { return false }

  await syncAddressesRemote()
  if (!isAddressSessionCurrent(sessionEpoch, userId)) { return false }
  logInfo('Api', `远程更新地址 addressId=${addressId}`)
  return true
}

export type DefaultAddressResult = 'updated' | 'sync-failed' | 'failed'

/**
 * 远程设置默认地址
 */
export async function setDefaultAddressRemote(addressId: number,
  fromCheckout: boolean = false): Promise<DefaultAddressResult> {
  const sessionEpoch: number = getAuthSessionEpoch()
  const userId: number = AppStorage.get<User>('user')?.id ?? 0
  const previousAddressId: number = AppStorage.get<Address>('currentAddress')?.id
    ?? AppStorage.get<number>('pendingAddressId') ?? 0
  const ok: boolean = await setDefaultAddressApi(addressId, false)
  if (!ok || !isAddressSessionCurrent(sessionEpoch, userId)) { return 'failed' }
  const checkoutSelection: CheckoutAddressSelection | undefined = fromCheckout
    ? { previousAddressId: previousAddressId, defaultAddressId: addressId } : undefined
  const synced: boolean = await syncAddressesRemote(false, checkoutSelection)
  if (!isAddressSessionCurrent(sessionEpoch, userId)) { return 'failed' }
  if (synced) {
    logInfo('Api', `远程设置默认地址 addressId=${addressId}`)
  }
  return synced ? 'updated' : 'sync-failed'
}

registerSessionExpiredHandler(clearLocalSessionState)
