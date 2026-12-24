import { Order, OrderActionSource, RefundRecord, UserRole } from '../model/Models'

export interface OrderDisplayState {
  code: string
  label: string
}

export function orderAmountLabel(order: Order): string {
  if (order.escrowStatus === 2) { return '原订单金额' }
  if (order.status === 0) { return '待付' }
  if (order.status === 5) { return '订单金额' }
  return '实付'
}

/** Presentation is independent of server status values and never grants an action. */
export function orderDisplayState(status: number, escrow: number = 0,
  role: UserRole = UserRole.CUSTOMER): OrderDisplayState {
  if (escrow === 2) { return { code: 'REFUNDED', label: '已退款' } }
  if (status === 0) { return { code: 'UNPAID', label: '待付款' } }
  if (status === 1) { return { code: 'ACCEPTING', label: '待接单' } }
  if (status === 2) { return { code: 'PREPARING', label: role === UserRole.RIDER ? '待取餐' : '制作中' } }
  if (status === 3) { return { code: 'DELIVERING', label: '配送中' } }
  if (status === 4) {
    return escrow === 1 ? { code: 'COMPLETED', label: '已完成' }
      : { code: 'CONFIRMING', label: role === UserRole.MERCHANT ? '已送达，待用户确认' : '已送达，待确认收货' }
  }
  if (status === 5) { return { code: 'CANCELLED', label: '已取消' } }
  if (status === 6) { return { code: 'AFTER_SALES', label: '退款处理中' } }
  return { code: 'UNKNOWN', label: '状态待更新' }
}

export function refundDisplayText(status: string): string {
  if (status === 'PENDING') { return '待审核' }
  if (status === 'APPROVED') { return '退款处理中' }
  if (status === 'REFUNDED') { return '已退款' }
  if (status === 'REJECTED') { return '已驳回' }
  return '状态待更新'
}

/** 履约方式取下单快照，未分配骑手不能推断为商家配送。 */
export function merchantDelivery(order: Order): boolean {
  return order.deliveryType !== 'PICKUP' && order.capabilities?.fulfillmentMode === 'MERCHANT'
}

export function customerOrderStatus(order: Order): string {
  if (order.cancelSource === 'MERCHANT') { return '商家未能接单' }
  if (order.escrowStatus !== 2 && order.deliveryType !== 'PICKUP') {
    if (order.status === 2 && order.readyTime) {
      return merchantDelivery(order) ? '待商家配送' : order.riderName ? '待骑手取餐' : '待骑手接单'
    }
    if (order.status === 3) { return merchantDelivery(order) ? '商家配送中' : '骑手配送中' }
  }
  return orderDisplayState(order.status, order.escrowStatus ?? 0).label
}

export function deliveryMethod(order: Order): string {
  if (order.deliveryType === 'PICKUP') { return '到店自取' }
  if (merchantDelivery(order)) { return '商家配送' }
  if (order.status === 0) { return '支付后等待接单' }
  return '骑手配送'
}

/** 服务端处理时间使用北京时间。申诉期限从驳回起算，与送达后的退款申请期限独立。 */
export function appealDeadlineMs(record: RefundRecord): number {
  if (record.status !== 'REJECTED' || (record.appealCount ?? 0) !== 0) { return 0 }
  const time: string = record.processTime ?? ''
  if (!/^\d{4}-\d\d-\d\d \d\d:\d\d:\d\d$/.test(time)) { return 0 }
  const processed: number = Date.parse(time.replace(' ', 'T') + '+08:00')
  return Number.isFinite(processed) ? processed + 48 * 60 * 60 * 1000 : 0
}

export function canOrderAction(order: OrderActionSource, action: string, legacy: boolean): boolean {
  if (order.capabilities === undefined) { return legacy }
  if (order.capabilities === null || typeof order.capabilities !== 'object' || Array.isArray(order.capabilities)) { return false }
  const actions: string[] = order.capabilities.allowedActions
  return Array.isArray(actions) && actions.every((item: string) => typeof item === 'string') && actions.includes(action)
}
