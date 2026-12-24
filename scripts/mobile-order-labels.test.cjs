const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const ts = require(path.join(process.env.DEVECO_HOME || 'C:/Program Files/Huawei/DevEco Studio', 'tools/ohpm/node_modules/typescript'));
const source = name => fs.readFileSync(path.join(__dirname, '../entry/src/main/ets/', name), 'utf8');
function method(text, name) {
  const start = text.search(new RegExp('^  (?:private )?(?:async )?' + name + '[(]', 'm'));
  assert.ok(start >= 0, name);
  return text.slice(start, text.indexOf('\n  }', start) + 4);
}
function load(code, context = {}) {
  const exports = {};
  vm.runInNewContext(ts.transpileModule(code, { compilerOptions: { target: ts.ScriptTarget.ES2020, module: ts.ModuleKind.CommonJS } }).outputText, { exports, ...context });
  return exports;
}
const constants = source('common/Constants.ets');
const UserRole = { CUSTOMER: 0, MERCHANT: 1, ADMIN: 2, RIDER: 3 };
const { orderDisplayState, customerOrderStatus, deliveryMethod, appealDeadlineMs, orderAmountLabel } =
  load(source('service/OrderStatus.ets').replace(/^import .*$/gm, ''), { UserRole });
const { getOrderStatusText } = load(constants.slice(constants.indexOf('export function getOrderStatusText('), constants.indexOf('// 订单状态颜色')), { orderDisplayState });

test('unpaid, cancelled and fully refunded orders never claim a payment', () => {
  assert.equal(orderAmountLabel({status:0}), '待付');
  assert.equal(orderAmountLabel({status:5}), '订单金额');
  assert.equal(orderAmountLabel({status:6,escrowStatus:2}), '原订单金额');
  assert.equal(orderAmountLabel({status:3}), '实付');
});

test('student status follows the order fulfillment snapshot, even with no rider assigned', () => {
  const ready = { status: 2, readyTime: '2026-12-19 10:00:00', deliveryType: 'DELIVERY' };
  const merchant = { ...ready, capabilities: { fulfillmentMode: 'MERCHANT' } };
  assert.equal(customerOrderStatus({ ...merchant, readyTime: '' }), '制作中');
  assert.equal(customerOrderStatus(merchant), '待商家配送');
  assert.equal(customerOrderStatus({ ...merchant, status: 3 }), '商家配送中');
  assert.equal(deliveryMethod({ ...merchant, status: 4 }), '商家配送');
  assert.equal(customerOrderStatus(ready), '待骑手接单');
  assert.equal(customerOrderStatus({ ...ready, riderName: '小李' }), '待骑手取餐');
  assert.equal(customerOrderStatus({ ...ready, status: 3 }), '骑手配送中');
  assert.equal(deliveryMethod({ ...merchant, deliveryType: 'PICKUP' }), '到店自取');
  assert.equal(customerOrderStatus({ ...merchant, status: 6, escrowStatus: 2 }), '已退款');
});

test('appeal expires 48 hours after rejection on the server clock, including an open form', async () => {
  const rejected = { id: 11, orderId: 7, status: 'REJECTED', processTime: '2026-12-19 09:00:00', amount: 1 };
  const deadline = Date.UTC(2026, 11, 21, 1);
  assert.equal(appealDeadlineMs(rejected), deadline);
  for (const change of [{ appealCount: 1 }, { processTime: '' }, { processTime: 'invalid' }, { status: 'PENDING' }]) {
    assert.equal(appealDeadlineMs({ ...rejected, ...change }), 0);
  }
  let now = deadline - 1000, fire, scheduled, sent = 0;
  const detail = source('pages/OrderDetailPage.ets');
  const methods = ['updateAppealClock', 'stopAppealClock', 'openRefundAppeal', 'submitRefund'];
  const { Page } = load('export class Page {' + methods.map(n => method(detail, n)).join('\n') + '}', {
    Date: { now: () => now - 5000 }, appealDeadlineMs, promptAction: { showToast() {} },
    setTimeout(callback, ms) { fire = callback; scheduled = ms; return 1; }, clearTimeout() {},
    getAuthSessionEpoch: () => 1, appealRefundApi: async () => { sent++; }
  });
  const page = Object.assign(new Page(), { pageActive: true, appForeground: true, loggedIn: true,
    serverClockOffsetMs: 5000, orderId: 7, order: { id: 7 }, refundRecords: [rejected], refundDialogVersion: 0 });
  page.updateAppealClock();
  assert.equal(scheduled, 1001);
  page.openRefundAppeal(rejected);
  assert.equal(page.showRefundDialog, true);
  page.refundReason = '补充说明';
  now = deadline + 1;
  fire();
  assert.ok(page.appealNowMs > deadline);
  await page.submitRefund();
  assert.equal(sent, 0);
  assert.match(page.refundSubmitError, /过期/);
  page.showRefundDialog = false;
  page.openRefundAppeal(rejected);
  assert.equal(page.showRefundDialog, false);
});

test('merchant progress distinguishes preparation, dispatch modes and assigned riders without hiding refund state', () => {
  const { Page } = load('export class Page {' + method(source('pages/MerchantOrdersPage.ets'), 'orderStatusText') + '}', { getOrderStatusText, orderDisplayState, UserRole });
  const page = new Page();
  const order = { status: 2, escrowStatus: 0 };
  assert.equal(page.orderStatusText(order), '制作中');
  assert.equal(page.orderStatusText({ ...order, readyTime: '2026-11-03 12:00:00' }), '待骑手接单');
  assert.equal(page.orderStatusText({ ...order, readyTime: 'now', capabilities: { fulfillmentMode: 'MERCHANT' } }), '待商家配送');
  assert.equal(page.orderStatusText({ ...order, readyTime: 'now', riderName: '测试骑手' }), '待骑手取餐');
  assert.equal(page.orderStatusText({ ...order, readyTime: 'now', escrowStatus: 2 }), '已退款');
  assert.equal(page.orderStatusText({ status: 4, escrowStatus: 1 }), '已完成');
});

function refunds(response) {
  const toasts = [];
  const { Page } = load('export class Page {' + method(source('pages/AdminRefundPage.ets'), 'doRejectRefund') + '}', {
    UserRole: { ADMIN: 2 }, getAuthSessionEpoch: () => 1, getOrderStatusText,
    rejectRefundApi: async () => response, fetchAdminRefundDetailApi: async () => null,
    promptAction: { showToast: x => toasts.push(x.message) }
  });
  const page = Object.assign(new Page(), { pageActive: true, loggedIn: true, user: { role: 2 }, submitting: false,
    rejectingRefundId: 8, rejectReason: '已核对配送记录', canApplyResponse: () => true, refresh: async () => {} });
  return { page, toasts };
}
test('refund rejection feedback uses returned escrow snapshot and handles unknown results', async () => {
  for (const [response, expected] of [
    [{ status: 'REJECTED', originalEscrow: 0 }, '已送达，待确认收货'],
    [{ status: 'REJECTED', originalEscrow: 1 }, '已完成'],
    [{ status: 'REJECTED', settledBefore: 1 }, '已完成'],
    [{ status: 'REJECTED' }, '请刷新查看订单状态']
  ]) {
    const r = refunds(response); await r.page.doRejectRefund();
    assert.ok(r.toasts[0].includes(expected)); assert.equal(r.page.rejectReason, '');
  }
  const unknown = refunds(null); await unknown.page.doRejectRefund();
  assert.equal(unknown.toasts.length, 0); assert.equal(unknown.page.rejectReason, '已核对配送记录');
  assert.ok(unknown.page.actionError.includes('未能确认处理结果'));
});
test('refund result from an old account cannot update the current account UI', async () => {
  const r = refunds({ status: 'REJECTED', originalEscrow: 1 });
  r.page.canApplyResponse = () => false;
  await r.page.doRejectRefund();
  assert.equal(r.toasts.length, 0); assert.equal(r.page.rejectReason, '已核对配送记录');
});
