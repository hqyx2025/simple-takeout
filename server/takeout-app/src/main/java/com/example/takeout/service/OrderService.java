package com.example.takeout.service;

import com.example.takeout.common.BizException;
import com.example.takeout.common.BusinessIdGenerator;
import com.example.takeout.dao.AddressDao;
import com.example.takeout.dao.CouponDao;
import com.example.takeout.dao.GoodsDao;
import com.example.takeout.dao.GoodsSpecDao;
import com.example.takeout.dao.OrderDao;
import com.example.takeout.dao.PaymentRecordDao;
import com.example.takeout.dao.RefundDao;
import com.example.takeout.dao.ReviewDao;
import com.example.takeout.dao.RiderDao;
import com.example.takeout.dao.SeckillDao;
import com.example.takeout.dao.StoreDao;
import com.example.takeout.dao.UserDao;
import com.example.takeout.mapper.CartItemMapper;
import com.example.takeout.model.Address;
import com.example.takeout.model.CartItemEntity;
import com.example.takeout.model.Coupon;
import com.example.takeout.model.Goods;
import com.example.takeout.model.GoodsSpec;
import com.example.takeout.model.MarketingActivity;
import com.example.takeout.model.Order;
import com.example.takeout.model.RefundReason;
import com.example.takeout.model.RefundRecord;
import com.example.takeout.model.Review;
import com.example.takeout.model.Rider;
import com.example.takeout.model.Seckill;
import com.example.takeout.model.Setmeal;
import com.example.takeout.model.SetmealItem;
import com.example.takeout.model.SetmealOrder;
import com.example.takeout.model.Store;
import com.example.takeout.model.User;
import com.example.takeout.service.mq.DomainEventPublisher;
import com.example.takeout.service.thirdparty.ExternalPaymentService;
import com.example.takeout.service.thirdparty.PaymentChannels;
import com.example.takeout.security.PaymentPasswordUtil;
import com.fasterxml.jackson.core.type.TypeReference;
import com.fasterxml.jackson.databind.ObjectMapper;
import org.springframework.beans.factory.ObjectProvider;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.dao.DuplicateKeyException;
import org.springframework.dao.DataAccessException;
import org.springframework.data.redis.core.StringRedisTemplate;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.transaction.support.TransactionTemplate;

import java.time.LocalDate;
import java.time.LocalDateTime;
import java.time.format.DateTimeFormatter;
import java.time.format.DateTimeParseException;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.time.Duration;
import java.math.BigDecimal;
import java.math.RoundingMode;
import java.util.concurrent.ThreadLocalRandom;

/**
 * 订单服务：下单、状态流转（接单→制作→配送→完成）、评价、商户统计
 * 状态码与客户端对齐：0待付款 1待接单 2制作中 3配送中 4已完成 5已取消 6退款中
 */
@Service
public class OrderService {

    private static final Logger log = LoggerFactory.getLogger(OrderService.class);

    private static final DateTimeFormatter FMT = DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm:ss");
    private io.micrometer.core.instrument.Counter keyedCreates;
    private io.micrometer.core.instrument.Counter legacyCreates;

    @Autowired
    void registerRequestMetrics(io.micrometer.core.instrument.MeterRegistry registry) {
        keyedCreates = registry.counter("takeout.order.create.requests", "idempotency", "present");
        legacyCreates = registry.counter("takeout.order.create.requests", "idempotency", "missing");
    }

    private final OrderDao orderDao;
    private final StoreDao storeDao;
    private final GoodsDao goodsDao;
    private final AddressDao addressDao;
    private final CouponDao couponDao;
    private final ReviewDao reviewDao;
    private final UserDao userDao;
    private final RefundDao refundDao;
    private final PaymentRecordDao paymentRecordDao;
    private final ObjectMapper objectMapper;
    private final CartItemMapper cartItemMapper;
    private final RiderDao riderDao;
    private final GoodsSpecDao specDao;
    private final SeckillDao seckillDao;
    private final HotDataCacheService cache;
    private final DomainEventPublisher eventPublisher;
    private final ObjectProvider<StringRedisTemplate> redisProvider;
    private TransactionTemplate transactions;
    private PromotionService promotions;
    private OrderOperationsService operations;
    @Autowired
    private ExternalRefundAttemptService refundAttempts;

    void configureRefundAttempts(ExternalRefundAttemptService attempts) { this.refundAttempts = attempts; }

    private void requireNoExternalCancellation(long orderId) {
        if (refundAttempts != null) refundAttempts.requireNoCancellation(orderId);
    }

    private Optional<ExternalRefundAttemptService.Attempt> pendingExternalCancellation(long orderId) {
        return refundAttempts == null ? Optional.empty() : refundAttempts.pendingCancellation(orderId);
    }

    @Autowired
    void configureBusinessRules(PromotionService promotions, OrderOperationsService operations) {
        this.promotions = promotions;
        this.operations = operations;
    }

    @Autowired
    void configureTransactions(TransactionTemplate transactions) {
        this.transactions = transactions;
    }

    /** 待付款订单的支付时限（分钟），超时由定时任务自动取消。 */
    @Value("${takeout.order.pay-timeout-minutes:15}")
    private int payTimeoutMinutes = 15;

    @Value("${takeout.order.background-budget-ms:2000}")
    private long backgroundBudgetMs = 2000;

    private ExternalPaymentService externalPaymentService;

    @Autowired(required = false)
    void configureExternalPaymentService(ExternalPaymentService externalPaymentService) {
        this.externalPaymentService = externalPaymentService;
    }

    public OrderService(OrderDao orderDao, StoreDao storeDao, GoodsDao goodsDao, AddressDao addressDao,
                        CouponDao couponDao, ReviewDao reviewDao, UserDao userDao, RefundDao refundDao,
                        ObjectMapper objectMapper, CartItemMapper cartItemMapper, RiderDao riderDao,
                        GoodsSpecDao specDao, SeckillDao seckillDao, HotDataCacheService cache,
                        DomainEventPublisher eventPublisher,
                        ObjectProvider<StringRedisTemplate> redisProvider,
                        PaymentRecordDao paymentRecordDao) {
        this.orderDao = orderDao;
        this.storeDao = storeDao;
        this.goodsDao = goodsDao;
        this.addressDao = addressDao;
        this.couponDao = couponDao;
        this.reviewDao = reviewDao;
        this.userDao = userDao;
        this.refundDao = refundDao;
        this.paymentRecordDao = paymentRecordDao;
        this.objectMapper = objectMapper;
        this.cartItemMapper = cartItemMapper;
        this.riderDao = riderDao;
        this.specDao = specDao;
        this.seckillDao = seckillDao;
        this.cache = cache;
        this.eventPublisher = eventPublisher;
        this.redisProvider = redisProvider;
    }

    /** 创建待付款订单：只占用库存和优惠券，支付成功后才扣款。 */
    public Order.OrderView createOrder(long userId, long storeId, List<Order.OrderItem> items,
                                       long addressId, long couponId, String remark) {
        return createOrder(userId, storeId, items, addressId, couponId, remark, List.of(), "");
    }

    /** 创建订单（兼容旧签名，立即送达）。 */
    public Order.OrderView createOrder(long userId, long storeId, List<Order.OrderItem> items,
                                       long addressId, long couponId, String remark,
                                       List<Long> checkoutGoodsIds) {
        return createOrder(userId, storeId, items, addressId, couponId, remark, checkoutGoodsIds, "");
    }

    /** 创建订单：当前仅接受立即配送。 */
    public Order.OrderView createOrder(long userId, long storeId, List<Order.OrderItem> items,
                                       long addressId, long couponId, String remark,
                                       List<Long> checkoutGoodsIds, String expectTime) {
        return createOrder(userId, storeId, items, addressId, couponId, remark, checkoutGoodsIds, expectTime, "", List.of(), "");
    }

    /**
     * 创建订单完整签名：含 idempotencyKey 防重复提交。
     * 客户端生成一次性 token（如 UUID）；Redis SET NX 快速拦截连点，数据库唯一键保证持久防重。
     * Redis 不可用或缓存过期时仍由数据库保证正确性；业务失败时数据库占位随事务回滚。
     */
    public Order.OrderView createOrder(long userId, long storeId, List<Order.OrderItem> items,
                                       long addressId, long couponId, String remark,
                                       List<Long> checkoutGoodsIds, String expectTime,
                                       String idempotencyKey, List<SetmealOrder> setmeals,
                                       String deliveryType) {
        return createOrder(userId, storeId, items, addressId, couponId, remark, checkoutGoodsIds,
                expectTime, idempotencyKey, setmeals, deliveryType, false);
    }

    public Order.OrderView createOrder(long userId, long storeId, List<Order.OrderItem> items,
                                       long addressId, long couponId, String remark,
                                       List<Long> checkoutGoodsIds, String expectTime,
                                       String idempotencyKey, List<SetmealOrder> setmeals,
                                       String deliveryType, boolean distanceConfirmed) {
        var counter = idempotencyKey == null || idempotencyKey.isBlank() ? legacyCreates : keyedCreates;
        if (counter != null) counter.increment();
        long id = TransactionRetries.execute(transactions, status -> createOrderInTransaction(userId, storeId, items,
                addressId, couponId, remark, checkoutGoodsIds, expectTime, idempotencyKey, setmeals, deliveryType, distanceConfirmed),
                () -> releaseCreateMarker(userId, idempotencyKey));
        // Rendering the response must not extend inventory locks or the write transaction.
        return orderDetail(id);
    }

    private void releaseCreateMarker(long userId, String key) {
        if (key == null || key.isBlank()) return;
        StringRedisTemplate redis = redisProvider.getIfAvailable();
        if (redis != null) {
            try { redis.delete("takeout:idempotent:order:" + userId + ":" + key.trim()); }
            catch (RuntimeException failure) { log.debug("Failed to release rolled-back order marker userId={}", userId); }
        }
    }

    private long createOrderInTransaction(long userId, long storeId, List<Order.OrderItem> items,
                                       long addressId, long couponId, String remark,
                                       List<Long> checkoutGoodsIds, String expectTime,
                                       String idempotencyKey, List<SetmealOrder> setmeals,
                                       String deliveryType, boolean distanceConfirmed) {
        String normalizedExpect = normalizeExpectTime(expectTime);
        String requestKey = idempotencyKey == null ? "" : idempotencyKey.trim();
        String fingerprint = requestKey.isEmpty() ? "" : createFingerprint(storeId, items, addressId, couponId,
                remark, checkoutGoodsIds, normalizedExpect, setmeals, deliveryType);
        if (requestKey.length() > 128) {
            throw new BizException("下单请求标识不能超过128个字符");
        }
        StringRedisTemplate redis = null;
        String redisKey = null;
        if (!requestKey.isEmpty()) {
            redis = redisProvider.getIfAvailable();
            if (redis != null) {
                redisKey = "takeout:idempotent:order:" + userId + ":" + requestKey;
                Boolean first;
                try {
                    first = redis.opsForValue().setIfAbsent(redisKey, "1", Duration.ofMinutes(5));
                } catch (RuntimeException e) {
                    log.warn("[下单防重] Redis 不可用，使用数据库唯一键防重 userId={}", userId, e);
                    redisKey = null;
                    first = true;
                }
                if (Boolean.FALSE.equals(first)) {
                    orderDao.requireMatchingCreateRequest(userId, requestKey, fingerprint);
                    Long completed = completedCreateRequest(userId, requestKey);
                    if (completed != null) {
                        return completed;
                    }
                    throw unresolvedCreateRequest(userId, requestKey);
                }
            }
        }
        try {
            if (!requestKey.isEmpty()) {
                try {
                    orderDao.reserveCreateRequest(userId, requestKey);
                    orderDao.fingerprintCreateRequest(userId, requestKey, fingerprint);
                } catch (DuplicateKeyException duplicate) {
                    orderDao.requireMatchingCreateRequest(userId, requestKey, fingerprint);
                    Long completed = completedCreateRequest(userId, requestKey);
                    if (completed != null) {
                        return completed;
                    }
                    throw unresolvedCreateRequest(userId, requestKey);
                }
            }
            long created = doCreateOrder(userId, storeId, items, addressId, couponId, remark,
                    checkoutGoodsIds, normalizedExpect, setmeals, deliveryType, distanceConfirmed);
            if (!requestKey.isEmpty()) {
                orderDao.bindCreateRequest(userId, requestKey, created);
            }
            return created;
        } catch (RuntimeException e) {
            if (redisKey != null) {
                try {
                    redis.delete(redisKey);
                } catch (RuntimeException ignore) {
                    // 释放失败不掩盖原始异常；最坏退化为「同一 token 5 分钟内不能重试」
                }
            }
            throw e;
        }
    }

    private Long completedCreateRequest(long userId, String requestKey) {
        return orderDao.findCompletedCreateRequest(userId, requestKey).orElse(null);
    }

    private String createFingerprint(long storeId, List<Order.OrderItem> items, long addressId, long couponId,
                                     String remark, List<Long> checkoutGoodsIds, String expectTime,
                                     List<SetmealOrder> setmeals, String deliveryType) {
        try {
            List<List<Long>> skus = new ArrayList<>();
            for (Order.OrderItem item : items == null ? List.<Order.OrderItem>of() : items) {
                if (item == null) throw new BizException("订单商品无效");
                skus.add(List.of(item.goodsId(), item.specId(), (long) item.quantity()));
            }
            List<List<Long>> meals = new ArrayList<>();
            for (SetmealOrder meal : setmeals == null ? List.<SetmealOrder>of() : setmeals) {
                if (meal == null) throw new BizException("订单套餐无效");
                meals.add(List.of(meal.setmealId(), (long) meal.quantity()));
            }
            byte[] payload = objectMapper.writeValueAsBytes(List.of(1, storeId, skus, addressId, couponId,
                    remark == null ? "" : remark, checkoutGoodsIds == null ? List.of() : checkoutGoodsIds,
                    expectTime, meals, normalizeDeliveryType(deliveryType)));
            return java.util.HexFormat.of().formatHex(java.security.MessageDigest.getInstance("SHA-256").digest(payload));
        } catch (java.security.NoSuchAlgorithmException | com.fasterxml.jackson.core.JsonProcessingException error) {
            throw new IllegalStateException("Cannot fingerprint order request", error);
        }
    }

    private BizException unresolvedCreateRequest(long userId, String requestKey) {
        String cutoff = LocalDateTime.now().minusMinutes(5).format(FMT);
        return orderDao.isHistoricalCreateRequest(userId, requestKey, cutoff)
                ? new BizException("订单可能已提交，请在订单列表核对，不要重复下单")
                : new BizException("订单正在提交中，请稍后重试");
    }

    private long doCreateOrder(long userId, long storeId, List<Order.OrderItem> items,
                                          long addressId, long couponId, String remark,
                                          List<Long> checkoutGoodsIds, String normalizedExpect,
                                          List<SetmealOrder> setmeals, String deliveryType, boolean distanceConfirmed) {
        userDao.lockActiveCustomerLifecycle(userId);
        List<Order.OrderItem> orderItems = items == null ? List.of() : items;
        List<SetmealOrder> setmealOrders = setmeals == null ? List.of() : setmeals;
        String normalizedDeliveryType = normalizeDeliveryType(deliveryType);
        if (orderItems.isEmpty() && setmealOrders.isEmpty()) {
            throw new BizException("订单商品不能为空");
        }
        Store store = storeDao.lockForOrderAdmission(storeId, true);
        double deliveryFee = store.deliveryFee();
        Address address = addressDao.listByUser(userId).stream()
                .filter(a -> a.id() == addressId)
                .findFirst()
                .orElseThrow(() -> new BizException("收货地址不存在"));
        // 浏览不受位置限制；下单必须能用收货地址和门店坐标核验配送范围。
        if (address.latitude() == null || address.longitude() == null
                || !Double.isFinite(address.latitude()) || !Double.isFinite(address.longitude())
                || Math.abs(address.latitude()) > 90 || Math.abs(address.longitude()) > 180
                || (address.latitude() == 0 && address.longitude() == 0)) {
            throw new BizException("请先为收货地址定位，再提交订单");
        }
        if (store.distanceKmTo(address.latitude(), address.longitude()) < 0
                || (store.latitude() == 0 && store.longitude() == 0)) {
            throw new BizException("店铺尚未设置有效位置，暂时无法配送下单");
        }
        if (!store.canDeliver(address.latitude(), address.longitude())) {
            throw new BizException("超出门店配送范围，请重新选择收货地址");
        }
        if (!distanceConfirmed && store.distanceKmTo(address.latitude(), address.longitude())
                > Store.ORDER_DISTANCE_CONFIRM_KM + 1e-9) {
            throw new BizException(428, "配送距离超过5公里，请确认是否在此位置下单");
        }

        // 金额计算：商品总价 + 配送费 - 优惠（多规格取规格价，生效中的秒杀自动套用秒杀价）
        String now = LocalDateTime.now().format(FMT);
        // 一次收集整单锁集合（含套餐组件和可能赠品），任何写操作前按商品 ID 升序取得行锁。
        // 下单与取消先锁整单 goods，再操作规格、秒杀和优惠券，避免反向等待；
        // 不改变订单快照的展示顺序，也不使用 JVM/Redis 锁，适用于多个 app 实例。
        Set<Long> goodsIds = new HashSet<>();
        for (Order.OrderItem item : orderItems) {
            if (item == null || item.quantity() <= 0) {
                throw new BizException("商品数量必须大于 0");
            }
            goodsIds.add(item.goodsId());
        }
        Map<Long, Setmeal> resolvedSetmeals = new HashMap<>();
        for (SetmealOrder so : setmealOrders) {
            if (so == null || so.quantity() <= 0) {
                throw new BizException("套餐数量必须大于 0");
            }
            Setmeal setmeal = storeDao.findSetmeal(so.setmealId()).orElseThrow(() -> new BizException("套餐不存在"));
            resolvedSetmeals.put(so.setmealId(), setmeal);
            for (SetmealItem component : setmeal.items()) {
                if (component == null || component.quantity() <= 0) {
                    throw new BizException("套餐配置错误，请联系商家");
                }
                goodsIds.add(component.goodsId());
            }
        }
        List<MarketingActivity> activities = storeDao.listActiveMarketingActivities(storeId, now);
        for (MarketingActivity activity : activities) {
            if ("GIFT".equals(activity.type()) && activity.giftGoodsId() > 0) {
                goodsIds.add(activity.giftGoodsId());
            }
        }
        Goods deferredGoods = null;
        if (orderItems.size() == 1 && setmealOrders.isEmpty() && activities.isEmpty() && couponId <= 0) {
            Order.OrderItem only = orderItems.getFirst();
            boolean singleCartGoods = checkoutGoodsIds == null || checkoutGoodsIds.stream()
                    .allMatch(id -> id != null && id.longValue() == only.goodsId());
            if (only.specId() == 0 && singleCartGoods) {
                Goods preview = goodsDao.findForCart(only.goodsId()).orElse(null);
                if (preview != null && !preview.multiSpec() && seckillDao.findActiveByGoods(preview.id(), now).isEmpty()) {
                    deferredGoods = preview;
                }
            }
        }
        // Ordinary single-product checkouts do private order/snapshot writes before taking the hot stock lock.
        // Promotions/SKUs retain the goods-first protocol; the deferred path rechecks current facts before commit.
        if (deferredGoods == null) goodsDao.lockStockRows(goodsIds);
        BigDecimal goodsTotal = BigDecimal.ZERO;
        List<Order.OrderItem> normalizedItems = new ArrayList<>();
        List<StockHold> holds = new ArrayList<>();
        Set<CartSku> purchasedCartSkus = new HashSet<>();
        Map<CartSku, Integer> requestedCartItems = new HashMap<>();
        boolean cartCheckout = checkoutGoodsIds != null && !checkoutGoodsIds.isEmpty();
        for (Order.OrderItem item : orderItems) {
            if (item == null || item.quantity() <= 0) {
                throw new BizException("商品数量必须大于 0");
            }
            Goods goods = deferredGoods != null ? deferredGoods : goodsDao.findForOrder(item.goodsId())
                    .orElseThrow(() -> new BizException("商品不存在：" + item.goodsName()));
            if (goods.storeId() != storeId) {
                throw new BizException("订单包含其他店铺商品");
            }
            if (goods.status() != 1) {
                throw new BizException("商品已下架：" + goods.name());
            }
            GoodsSpec spec = resolveSpec(goods, item.specId());
            int available = spec == null ? goods.stock() : spec.stock();
            if (deferredGoods == null && available < item.quantity()) {
                throw new BizException("「" + goods.name() + "」库存不足，仅剩 " + available + " 件");
            }
            double unitPrice = spec == null ? goods.price() : spec.price();
            long seckillId = 0;
            if (spec == null && deferredGoods == null) {
                // 限时秒杀：仅在时间窗口内且仍有名额时才按秒杀价结算，占不到名额则回退原价
                Seckill seckill = seckillDao.findActiveByGoods(goods.id(), now).orElse(null);
                if (seckill != null && seckillDao.deductQuota(seckill.id(), item.quantity(), now)) {
                    unitPrice = seckill.price();
                    seckillId = seckill.id();
                }
            }
            goodsTotal = goodsTotal.add(BigDecimal.valueOf(unitPrice).multiply(BigDecimal.valueOf(item.quantity())));
            normalizedItems.add(new Order.OrderItem(goods.id(), goods.name(), unitPrice, item.quantity(),
                    goods.image(), spec == null ? 0 : spec.id(), spec == null ? "" : spec.name(), seckillId));
            holds.add(new StockHold(goods.id(), spec == null ? 0 : spec.id(), item.quantity(), seckillId));
            CartSku cartSku = new CartSku(goods.id(), spec == null ? 0 : spec.id());
            purchasedCartSkus.add(cartSku);
            if (requestedCartItems.put(cartSku, item.quantity()) != null && cartCheckout) {
                throw new BizException("购物车商品已变化，请刷新后重试");
            }
        }
        // 套餐按件分摊到分；余下的分逐件补齐，保证快照和明细表均能对账。
        for (SetmealOrder so : setmealOrders) {
            if (so.quantity() <= 0) {
                throw new BizException("套餐数量必须大于 0");
            }
            Setmeal setmeal = resolvedSetmeals.get(so.setmealId());
            if (setmeal.storeId() != storeId) {
                throw new BizException("套餐不属于该店铺");
            }
            if (setmeal.status() != 1) {
                throw new BizException("套餐已下架");
            }
            long totalQty = setmeal.items().stream().mapToLong(SetmealItem::quantity).sum();
            if (setmeal.items().isEmpty() || setmeal.items().stream().anyMatch(si -> si.quantity() <= 0)) {
                throw new BizException("套餐配置错误，请联系商家");
            }
            BigDecimal setmealPrice = BigDecimal.valueOf(setmeal.price()).setScale(2, RoundingMode.HALF_UP);
            goodsTotal = goodsTotal.add(setmealPrice.multiply(BigDecimal.valueOf(so.quantity())));
            long cents = setmealPrice.movePointRight(2).longValueExact();
            long unitCents = cents / totalQty;
            long remainder = cents % totalQty;
            for (SetmealItem si : setmeal.items()) {
                // 套餐同样必须校验当前商品事实，不能通过旧配置跨店扣库或绕过 SKU。
                Goods component = goodsDao.findForOrder(si.goodsId())
                        .orElseThrow(() -> new BizException("套餐商品已不存在，请联系商家"));
                if (component.storeId() != storeId) {
                    throw new BizException("套餐包含其他店铺商品");
                }
                if (component.status() != 1) {
                    throw new BizException("套餐商品已下架：" + component.name());
                }
                if (component.multiSpec()) {
                    throw new BizException("套餐暂不支持多规格商品，请联系商家调整套餐");
                }
                int extra = (int) Math.min(remainder, si.quantity());
                remainder -= extra;
                // 每个组件最多两行，同价数量合并，避免按购买件数展开。
                for (int part = 0; part < 2; part++) {
                    int count = part == 0 ? extra : si.quantity() - extra;
                    if (count == 0) continue;
                    int qty;
                    try {
                        qty = Math.multiplyExact(count, so.quantity());
                    } catch (ArithmeticException overflow) {
                        throw new BizException("套餐购买数量过大");
                    }
                    double price = BigDecimal.valueOf(unitCents + (part == 0 ? 1 : 0), 2).doubleValue();
                    normalizedItems.add(new Order.OrderItem(si.goodsId(), si.goodsName(), price, qty, "", 0, "", 0));
                    holds.add(new StockHold(si.goodsId(), 0, qty, 0));
                }
            }
        }
        double goodsAmount = goodsTotal.setScale(2, RoundingMode.HALF_UP).doubleValue();
        if (deferredGoods == null) validateCheckoutCart(userId, storeId, checkoutGoodsIds, requestedCartItems, null);
        if (goodsAmount < store.minOrder()) {
            String minOrder = BigDecimal.valueOf(store.minOrder()).setScale(2, RoundingMode.HALF_UP).toPlainString();
            throw new BizException("未达到店铺起送价（满" + minOrder + "元起送）");
        }
        double discount = 0;
        Coupon appliedCoupon = null;
        if (couponId > 0) {
            Coupon coupon = couponDao.listByUser(userId).stream()
                    .filter(c -> c.id() == couponId && c.status() == 0)
                    .findFirst()
                    .orElseThrow(() -> new BizException("优惠券不可用"));
            if (coupon.storeId() != 0 && coupon.storeId() != storeId) {
                throw new BizException("该优惠券不适用于当前店铺");
            }
            if (isExpired(coupon.expireTime())) {
                throw new BizException("优惠券已过期");
            }
            if (goodsAmount < coupon.threshold()) {
                throw new BizException("未达到优惠券使用门槛（满" + (long) coupon.threshold() + "元可用）");
            }
            discount = coupon.amount();
            appliedCoupon = coupon;
        }
        // Fixed order: best rate -> first successful payment at this store -> coupon.
        PromotionService.Quote pricing = promotions == null
                ? PromotionService.calculate(goodsTotal, activities, false)
                : promotions.quote(userId, storeId, goodsTotal, activities);
        double discountedGoodsAmount = pricing.goodsAfterRate().doubleValue();
        for (MarketingActivity activity : activities.stream().sorted(java.util.Comparator.comparingLong(MarketingActivity::id)).toList()) {
            if ("GIFT".equals(activity.type()) && activity.giftGoodsId() > 0
                    && discountedGoodsAmount >= activity.threshold()) {
                Goods gift = goodsDao.findForOrder(activity.giftGoodsId()).orElse(null);
                boolean already = normalizedItems.stream().anyMatch(i -> i.goodsId() == activity.giftGoodsId());
                if (gift != null && gift.storeId() == storeId && gift.status() == 1 && !gift.multiSpec()
                        && gift.stock() > 0 && !already) {
                    normalizedItems.add(new Order.OrderItem(gift.id(), gift.name(), 0, 1, gift.image(), 0, "", 0));
                    holds.add(new StockHold(gift.id(), 0, 1, 0));
                }
            }
        }
        BigDecimal couponDiscount = BigDecimal.valueOf(discount);
        discount = pricing.discount(goodsTotal, couponDiscount).doubleValue();
        double payAmount = BigDecimal.valueOf(goodsAmount).add(BigDecimal.valueOf(deliveryFee))
                .subtract(BigDecimal.valueOf(discount)).setScale(2, RoundingMode.HALF_UP).doubleValue();
        if (payAmount < 0) {
            throw new BizException("优惠金额不能超过订单金额");
        }
        if (payAmount <= 0) {
            // 券面额吃掉全部货款时实付为 0：既无法走支付扣款，也会让「已扣款」口径失真。
            // 一律拒绝，且差额不退，提示用户换一张券。
            throw new BizException(appliedCoupon == null ? "优惠后应付金额必须大于 0" : "优惠券抵扣后应付金额为 0，请更换优惠券");
        }

        // 待付款支付模型：下单只占用库存与优惠券，不扣余额；支付成功后才扣款并流转到待接单。
        if (appliedCoupon != null) {
            // 条件核销：并发下同一张券只能被一单使用，失败则回滚整单（库存/秒杀名额一并回滚）
            if (!couponDao.markUsed(appliedCoupon.id())) {
                throw new BizException("优惠券已被使用，请重新选择");
            }
        }
        // 扣减库存（乐观锁条件更新，防超卖）；任一失败整体回滚事务
        if (deferredGoods == null) {
            for (int i = 0; i < normalizedItems.size(); i++) deductStock(normalizedItems.get(i), holds.get(i));
        }

        String orderNo = genOrderNo();
        Order order = new Order(0, orderNo, userId, storeId, store.name(), 0,
                toJson(normalizedItems), toJson(new Order.AddressInfo(address.id(), address.name(), address.phone(), address.detail())),
                goodsAmount, deliveryFee, discount, payAmount,
                remark == null ? "" : requireMaxLength(remark, 255, "订单备注"), 0, 0, now, "", "", "", "", normalizedExpect,
                appliedCoupon == null ? 0 : appliedCoupon.id(), normalizedDeliveryType);
        long id = insertOrderWithUniqueRetry(order);
        orderDao.insertItems(id, normalizedItems);
        if (promotions != null) promotions.bind(userId, storeId, id, goodsTotal, couponDiscount, pricing);
        if (operations != null) operations.snapshot(id, storeId);
        // 一人一单：下单登记秒杀参与记录，唯一键(user_id, seckill_id)拦截跨单重复；重复则回滚整单
        for (StockHold hold : holds) {
            if (hold.seckillId() > 0 && !seckillDao.joinOnce(userId, hold.seckillId(), id, now)) {
                throw new BizException("该秒杀商品每人限购一次，请勿重复下单");
            }
        }
        // 浏览销量按真实支付订单派生；待付款不制造月销量。
        // 领域事件：与订单同事务写入 Outbox，提交后由中继投递到 RocketMQ
        eventPublisher.publish(DomainEventPublisher.ORDER_CREATED, id,
                Map.of("userId", userId, "storeId", storeId, "payAmount", payAmount));
        if (deferredGoods != null) {
            Goods current = goodsDao.findForOrder(deferredGoods.id())
                    .orElseThrow(() -> new BizException(409, "商品已更新，请刷新后提交"));
            if (current.storeId() != storeId || current.status() != 1 || current.multiSpec()
                    || Double.compare(current.price(), deferredGoods.price()) != 0
                    || seckillDao.findActiveByGoodsForOrder(current.id(), now).isPresent()) {
                throw new BizException(409, "商品价格、规格或活动已更新，请刷新后提交");
            }
            validateCheckoutCart(userId, storeId, checkoutGoodsIds, requestedCartItems, current);
            deductStock(normalizedItems.getFirst(), holds.getFirst());
        }
        if (cartCheckout) {
            removePurchasedCartItems(userId, purchasedCartSkus);
        }
        return id;
    }

    private void deductStock(Order.OrderItem item, StockHold hold) {
        if (!goodsDao.deductStock(item.goodsId(), item.quantity())) {
            throw new BizException("「" + item.goodsName() + "」库存不足，请减少数量或联系商家");
        }
        if (hold.specId() > 0 && !specDao.deductStock(hold.specId(), item.quantity())) {
            throw new BizException("「" + item.goodsName() + "」所选规格库存不足，请重新选择");
        }
    }

    /** 下单时占用的库存 / 秒杀名额，取消或超时取消时按此回滚。 */
    private record StockHold(long goodsId, long specId, int quantity, long seckillId) {
    }

    private record CartSku(long goodsId, long specId) {
    }

    /** 已完成权威核对的购物车结算与订单同事务删除对应 SKU。 */
    private void removePurchasedCartItems(long userId, Set<CartSku> purchasedSkus) {
        if (cartItemMapper == null) {
            return;
        }
        for (CartSku sku : purchasedSkus) {
            cartItemMapper.delete(new com.baomidou.mybatisplus.core.conditions.query.QueryWrapper<CartItemEntity>()
                    .eq("user_id", userId)
                    .eq("goods_id", sku.goodsId())
                    .eq("spec_id", sku.specId()));
        }
    }

    /**
     * 支付待付款订单：扣除用户余额并流转到待接单（1）。
     * 条件更新失败说明订单已被取消/已支付，抛异常回滚余额扣减。
     */
    public Order.OrderView payOrder(long userId, long orderId) {
        return payOrder(userId, orderId, PaymentChannels.BALANCE);
    }

    /** 余额支付在本地事务内完成；第三方支付只创建预支付，成功状态只由验签回调推进。 */
    public Order.OrderView payOrder(long userId, long orderId, String channel) {
        return payOrder(userId, orderId, channel, "QR");
    }

    public Order.OrderView payOrder(long userId, long orderId, String channel, String mode) {
        return payOrder(userId, orderId, channel, mode, null);
    }

    public Order.OrderView payOrder(long userId, long orderId, String channel, String mode, String paymentPassword) {
        String normalizedMode = ExternalPaymentService.normalizeMode(mode);
        String normalizedChannel = PaymentChannels.normalize(channel);
        if (!PaymentChannels.SUPPORTED.contains(normalizedChannel)) {
            throw new BizException("不支持的支付方式");
        }
        if (PaymentChannels.isThirdParty(normalizedChannel)) {
            return startThirdPartyPayment(userId, orderId, normalizedChannel, normalizedMode);
        }
        Order initial = requireOrder(orderId);
        if (initial.userId() != userId) throw new BizException(403, "无权操作该订单");
        ensurePayable(initial);
        User verified = userDao.findById(userId).orElseThrow(() -> new BizException("用户不存在"));
        if (verified.paymentPasswordHash() == null || verified.paymentPasswordHash().isBlank())
            throw new BizException(403, "请先在账号安全中设置支付密码");
        if (paymentPassword == null || !paymentPassword.matches("[0-9]{6}")
                || !PaymentPasswordUtil.matches(paymentPassword, verified.paymentPasswordHash()))
            throw new BizException(403, "支付密码不正确");
        long paid = TransactionRetries.execute(transactions, status -> payWithBalance(userId, orderId, verified));
        return orderDetail(paid);
    }

    private Order.OrderView startThirdPartyPayment(long userId, long orderId, String channel, String mode) {
        Order order = orderDao.findByIdForUpdate(orderId).orElseThrow(() -> new BizException("订单不存在"));
        if (order.userId() != userId) {
            throw new BizException(403, "无权操作该订单");
        }
        ensurePayable(order);
        if (externalPaymentService == null) throw new BizException(503, "真实支付渠道未配置");
        ExternalPaymentService.PaymentLaunch launch = externalPaymentService.startPayment(channel, order, mode);
        return orderDetail(orderId).withPayment(launch.channel(), launch.outTradeNo(), launch.paymentUrl(),
                launch.appOrderInfo(), launch.paymentMode(), launch.paymentSandbox());
    }

    private long payWithBalance(long userId, long orderId, User verified) {
        Order order = orderDao.findByIdForUpdate(orderId).orElseThrow(() -> new BizException("订单不存在"));
        if (order.userId() != userId) throw new BizException(403, "无权操作该订单");
        ensurePayable(order);
        if (externalPaymentService != null && externalPaymentService.hasPendingPayment(orderId)) {
            throw new BizException(409, "第三方支付正在处理，请先取消支付后使用余额");
        }
        User user = userDao.findByIdForUpdate(userId).orElseThrow(() -> new BizException("用户不存在"));
        if (user.status() != 1 || user.role() != verified.role() || !user.canUpdate()
                || !java.util.Objects.equals(user.paymentPasswordHash(), verified.paymentPasswordHash())
                || !java.util.Objects.equals(user.passwordChangedAt(), verified.passwordChangedAt()))
            throw new BizException(403, "账号或支付密码已更新，请重新验证后支付");
        if (user.balance() < order.payAmount()) {
            throw new BizException("余额不足，请选择其他支付方式");
        }
        String now = LocalDateTime.now().format(FMT);
        if (!orderDao.markPaid(orderId, now)) {
            throw new BizException("订单状态已变化，请刷新后重试");
        }
        // 原子条件扣款：余额不足（并发支付两单时抢不到余额）即抛异常回滚订单状态，绝不写负余额
        if (!userDao.deductBalance(userId, order.payAmount())) {
            throw new BizException("余额不足，请选择其他支付方式");
        }
        paymentRecordDao.insert(orderId, userId, order.payAmount(), "PAY", PaymentChannels.BALANCE, "SUCCESS", now);
        if (promotions != null) promotions.paid(orderId);
        // 支付成功后才发出事件：条件更新失败会抛异常回滚，不会产生「假支付」事件
        eventPublisher.publish(DomainEventPublisher.ORDER_PAID, orderId,
                Map.of("userId", userId, "payAmount", order.payAmount()));
        return orderId;
    }

    private void ensurePayable(Order order) {
        if (!Double.isFinite(order.payAmount()) || order.payAmount() <= 0) {
            throw new BizException("订单应付金额必须大于 0，请取消后重新下单");
        }
        if (order.status() != 0) {
            throw new BizException(order.status() == 5 ? "订单已取消，无法支付" : "订单已支付，请勿重复支付");
        }
        storeDao.lockForOrderAdmission(order.storeId(), false);
        PayDeadline deadline = payDeadline(order);
        if (deadline.epochMs() > 0 && System.currentTimeMillis() > deadline.epochMs()) {
            throw new BizException("订单已超过支付时限，请重新下单");
        }
    }

    /**
     * 待付款订单超时自动取消（定时任务入口）：超过支付时限仍未支付的订单一律取消，
     * 回滚库存、秒杀名额并释放优惠券。
     */
    public int cancelExpiredPendingOrders() {
        String deadline = LocalDateTime.now().minusMinutes(Math.max(payTimeoutMinutes, 1)).format(FMT);
        int cancelled = 0;
        long stop = System.nanoTime() + java.util.concurrent.TimeUnit.MILLISECONDS.toNanos(Math.clamp(backgroundBudgetMs, 100, 10000));
        Set<Long> visited = new HashSet<>();
        while (System.nanoTime() < stop && visited.size() < 5000) {
            List<Order> batch = orderDao.listExpiredPending(deadline);
            if (batch.isEmpty()) break;
            boolean progressed = false;
            for (Order order : batch) {
                if (System.nanoTime() >= stop) break;
                if (!visited.add(order.id())) continue;
                progressed = true;
                try {
                    // Channel I/O precedes the short per-order transaction.
                    if (externalPaymentService != null) externalPaymentService.closePendingPayment(order.id());
                    if (Boolean.TRUE.equals(TransactionRetries.execute(transactions, status ->
                            cancelPending(order, "SYSTEM", "PAYMENT_TIMEOUT", "超时未支付，订单已自动取消")))) {
                        cancelled++;
                    }
                    orderDao.clearBackgroundRetry(order.id(), "TIMEOUT");
                } catch (RuntimeException e) {
                    deferBackgroundOrder(order.id(), "TIMEOUT", e);
                    log.warn("[超时取消] 单笔事务失败 orderId={}", order.id(), e);
                }
            }
            if (!progressed) break;
        }
        return cancelled;
    }

    /** 取消待付款订单：条件更新 0→5，成功后才回滚库存/名额并释放优惠券（同一事务）。 */
    private boolean cancelPending(Order order, String source, String reasonCode, String reason) {
        if (externalPaymentService != null) {
            Order current = orderDao.findByIdForUpdate(order.id()).orElse(null);
            if (current == null || current.status() != 0) return false;
            if (externalPaymentService.hasPendingPayment(order.id()))
                throw new BizException(409, "支付请求已变化，请稍后重试取消");
        }
        if (!orderDao.cancelPending(order.id(), LocalDateTime.now().format(FMT), source, reasonCode, reason)) {
            return false;
        }
        rollbackStock(order);
        if (promotions != null) promotions.releaseUnpaid(order.id());
        if (order.couponId() > 0) {
            couponDao.release(order.couponId(), LocalDateTime.now().format(FMT));
        }
        eventPublisher.publish(DomainEventPublisher.ORDER_CANCELLED, order.id(),
                Map.of("userId", order.userId(), "reason", reason == null ? "" : reason));
        return true;
    }


    private void validateCheckoutCart(long userId, long storeId, List<Long> checkoutGoodsIds,
                                      Map<CartSku, Integer> requestedCartItems, Goods lockedGoods) {
        if (checkoutGoodsIds == null || checkoutGoodsIds.isEmpty()) {
            return;
        }
        if (cartItemMapper == null) {
            throw new BizException("购物车商品已变化，请刷新后重试");
        }
        Set<Long> selectedIds = new HashSet<>();
        for (Long goodsId : checkoutGoodsIds) {
            if (goodsId == null || goodsId <= 0) {
                throw new BizException("购物车商品已变化，请刷新后重试");
            }
            selectedIds.add(goodsId);
        }
        List<CartItemEntity> cartItems = cartItemMapper.selectList(
                new com.baomidou.mybatisplus.core.conditions.query.LambdaQueryWrapper<CartItemEntity>()
                        .eq(CartItemEntity::getUserId, userId)
                        .in(CartItemEntity::getGoodsId, selectedIds)
                        .orderByAsc(CartItemEntity::getGoodsId, CartItemEntity::getSpecId)
                        .last("FOR UPDATE"));
        Map<CartSku, Integer> authoritativeItems = new HashMap<>();
        for (CartItemEntity cartItem : cartItems) {
            Goods goods = lockedGoods != null && lockedGoods.id() == cartItem.getGoodsId() ? lockedGoods : goodsDao.findForOrder(cartItem.getGoodsId())
                    .orElseThrow(() -> new BizException("购物车商品已不存在，请刷新后重试"));
            if (cartItem.getQuantity() == null || cartItem.getQuantity() <= 0) {
                throw new BizException("购物车商品数量无效，请刷新后重试");
            }
            if (goods.storeId() != storeId) {
                continue;
            }
            CartSku sku = new CartSku(cartItem.getGoodsId(), cartItem.getSpecId() == null ? 0 : cartItem.getSpecId());
            if (authoritativeItems.put(sku, cartItem.getQuantity()) != null) {
                throw new BizException("购物车商品已变化，请刷新后重试");
            }
        }
        if (!authoritativeItems.equals(requestedCartItems)) {
            throw new BizException("购物车商品已变化，请刷新后重试");
        }
    }

    public List<Order.OrderView> userOrders(long userId) {
        return orderDao.listByUser(userId).stream().map(this::toView).toList();
    }

    public OrderPage userOrders(long userId, Integer status, int page, int pageSize) {
        validatePageStatus(status);
        int size = Math.clamp(pageSize, 1, 100);
        int current = Math.max(page, 1);
        int total = orderDao.countByUser(userId, status);
        long offset = (long) (current - 1) * size;
        List<Order.OrderView> list = orderDao.listByUser(userId, status, size, offset).stream()
                .map(this::toView).toList();
        return new OrderPage(list, total, current, size, (long) current * size < total);
    }

    /**
     * 商户订单：仅可见自己店铺的订单
     * 待付款（status=0）订单尚未支付，不计入商户待处理列表（超时由定时任务自动取消）
     */
    public List<Order.OrderView> merchantOrders(long ownerId) {
        List<Store> stores = storeDao.listAccessibleByMerchant(ownerId);
        List<Long> storeIds = stores.stream().map(Store::id).toList();
        if (storeIds.isEmpty()) {
            return List.of();
        }
        return storeIds.stream()
                .flatMap(sid -> orderDao.listByStore(sid).stream())
                .filter(order -> order.status() != 0)
                .sorted((a, b) -> Long.compare(b.id(), a.id()))
                // 商户需要看到是谁接的单：骑手抢单后商户不再负责配送，界面上要能显示骑手并禁用商户侧流转按钮
                .map(order -> toViewWithRider(order, 1))
                .toList();
    }

    public OrderPage merchantOrders(long ownerId, Integer status, int page, int pageSize) {
        validatePageStatus(status);
        int size = Math.clamp(pageSize, 1, 100);
        int current = Math.max(page, 1);
        int total = orderDao.countByMerchant(ownerId, status);
        long offset = (long) (current - 1) * size;
        List<Order.OrderView> list = orderDao.listByMerchant(ownerId, status, size, offset).stream()
                .map(row -> orderViewWithRider(row.order(), row.riderName(), row.riderPhone(), row.readyTime()))
                .toList();
        return new OrderPage(list, total, current, size, (long) current * size < total);
    }

    public Order.OrderView orderDetail(long id) {
        Order order = orderDao.findById(id).orElseThrow(() -> new BizException("订单不存在"));
        return withPaymentDetails(order, toViewWithRider(order));
    }

    /** 管理端列表已通过 JOIN 批量读取骑手信息，避免逐订单查询骑手和出餐时间。 */
    public Order.OrderView adminOrderView(OrderDao.AdminOrderRow row) {
        Order order = row.order();
        PayDeadline deadline = payDeadline(order);
        return withCapabilities(order, order.toView(parseItems(order.items()), parseAddress(order.address()), deadline.text(),
                deadline.epochMs(), row.riderName(), row.riderPhone(), row.readyTime() == null ? "" : row.readyTime()), 2);
    }

    public Order.OrderView orderDetail(long requesterId, int role, long id) {
        Order order = requireOrder(id);
        if (order.userId() != requesterId && (role != 1 || !storeDao.hasMerchantAccess(requesterId, order.storeId()))) {
            throw new BizException(403, "无权查看该订单");
        }
        return role == 0 ? withPaymentDetails(order, toViewWithRider(order)) : toViewWithRider(order, role);
    }

    /** 用户主动查单只接受支付平台的签名响应，仍不能由客户端声明支付成功。 */
    public Order.OrderView refreshPaymentStatus(long userId, long orderId) {
        Order order = requireOrder(orderId);
        if (order.userId() != userId) throw new BizException(403, "无权操作该订单");
        if (order.status() == 0 && externalPaymentService != null) {
            externalPaymentService.refreshPayment(orderId);
        }
        return orderDetail(orderId);
    }

    private Order.OrderView withPaymentDetails(Order order, Order.OrderView view) {
        if (externalPaymentService == null) return view;
        ExternalPaymentService.PaymentLaunch payment = externalPaymentService.paymentDetails(order.id());
        boolean pending = order.status() == 0 && payment != null && "PENDING".equals(payment.status());
        return payment == null ? view : view.withPayment(payment.channel(), payment.outTradeNo(),
                pending ? payment.paymentUrl() : "", pending ? payment.appOrderInfo() : "",
                payment.paymentMode(), payment.paymentSandbox());
    }

    // ============ 状态流转 ============

    public Order.OrderView cancelOrder(long userId, long orderId) {
        Order initial = TransactionRetries.execute(transactions, status -> {
            Order found = orderDao.findByIdForUpdate(orderId).orElseThrow(() -> new BizException("订单不存在"));
            if (found.userId() != userId) throw new BizException(403, "无权操作该订单");
            return found;
        });
        if (initial.status() == 0 && externalPaymentService != null) externalPaymentService.closePendingPayment(orderId);
        Order.OrderView result = TransactionRetries.execute(transactions, status -> cancelCustomerInTransaction(userId, orderId));
        var pending = pendingExternalCancellation(orderId);
        return pending.isPresent() ? recoverCancellation(pending.get()) : result;
    }

    private Order.OrderView cancelCustomerInTransaction(long userId, long orderId) {
        // Current reads preserve order -> payment lock ordering without establishing a stale RR snapshot.
        Order order = orderDao.findByIdForUpdate(orderId).orElseThrow(() -> new BizException("订单不存在"));
        if (order.userId() != userId) {
            throw new BizException(403, "无权操作该订单");
        }
        var pending = pendingExternalCancellation(orderId);
        if (pending.isPresent()) return orderDetail(orderId);
        return cancelOrder(order, "USER", "USER_CANCELLED", "用户取消订单", 1, userId);
    }

    /** 仅供已通过管理端权限校验的内部调用；与用户取消共用状态迁移和资源处理。 */
    public Order.OrderView cancelOrderByAdmin(long orderId) {
        Order initial = requireOrder(orderId);
        if (initial.status() == 0 && externalPaymentService != null) externalPaymentService.closePendingPayment(orderId);
        Order.OrderView result = TransactionRetries.execute(transactions, status -> cancelAdminInTransaction(orderId));
        var pending = pendingExternalCancellation(orderId);
        return pending.isPresent() ? recoverCancellation(pending.get()) : result;
    }

    private Order.OrderView cancelAdminInTransaction(long orderId) {
        Order order = orderDao.findByIdForUpdate(orderId).orElseThrow(() -> new BizException("订单不存在"));
        var pending = pendingExternalCancellation(orderId);
        if (pending.isPresent()) return orderDetail(orderId);
        return cancelOrder(order, "ADMIN", "PLATFORM_CANCELLED", "平台取消订单", 3, 0);
    }

    private Order.OrderView cancelOrder(Order order, String source, String reasonCode, String reason,
                                        int maxCancelableStatus, long operatorId) {
        long orderId = order.id();
        requireCancelableStatus(order.status(), maxCancelableStatus);
        if (order.status() == 0 && externalPaymentService != null) {
            if (externalPaymentService.hasPendingPayment(orderId)) throw new BizException(409, "支付请求已变化，请重试取消");
        }
        requireCancelableStatus(order.status(), maxCancelableStatus);
        // 待付款订单：尚未扣款，直接释放库存/秒杀名额与优惠券（escrow 保持未托管）
        if (order.status() == 0) {
            if (!cancelPending(order, source, reasonCode, reason)) {
                throw new BizException("订单状态已变化，请刷新后重试");
            }
            return orderDetail(orderId);
        }
        var cancellation = new ExternalRefundAttemptService.Cancellation(source, reasonCode, reason, operatorId, "", 0, 0);
        if (order.escrowStatus() != 0) throw new BizException("订单资金已处理，不能重复退款");
        if (externalPaymentService != null && !externalPaymentService.prepareCancellationRefund(order, cancellation))
            return orderDetail(orderId);
        // 仅在托管状态下退款，条件更新避免重复退回余额。
        if (!orderDao.refundEscrow(orderId)) {
            throw new BizException("订单资金已处理，不能重复退款");
        }
        // 状态必须仍停留在取消时读到的状态：若期间已被骑手/商户推进到已送达，
        // 条件更新失败即抛异常回滚本事务的退款，避免「餐已送达还全额退款」。
        if (!orderDao.cancelPaidFrom(orderId, order.status(), LocalDateTime.now().format(FMT), source,
                reasonCode, reason, operatorId)) {
            throw new BizException("订单状态已变化，请刷新后重试");
        }
        // 接单前恢复可售库存；制作/配送的餐品已耗用，不得重新出售。
        if (order.status() <= 1) rollbackStock(order);
        if (!"USER".equals(source) && order.couponId() > 0) {
            couponDao.release(order.couponId(), LocalDateTime.now().format(FMT));
        }
        refundOrderPayment(order, new ExternalRefundAttemptService.Cancellation(source, reasonCode, reason, operatorId, "", 0, 0));
        eventPublisher.publish(DomainEventPublisher.ORDER_CANCELLED, orderId,
                Map.of("userId", order.userId(), "reason", reason + "，已按原支付渠道退款"));
        return orderDetail(orderId);
    }

    /** 商家在接单前拒单：退款、资源恢复、拒单元数据与 Outbox 同事务提交。 */
    public Order.OrderView merchantReject(long merchantId, long orderId, String reasonCode, String note,
                                           Long goodsId, Long specId) {
        Order.OrderView result = TransactionRetries.execute(transactions, status -> merchantRejectInTransaction(merchantId, orderId, reasonCode, note, goodsId, specId));
        var pending = pendingExternalCancellation(orderId);
        return pending.isPresent() ? recoverCancellation(pending.get()) : result;
    }

    private Order.OrderView merchantRejectInTransaction(long merchantId, long orderId, String reasonCode, String note,
                                                       Long goodsId, Long specId) {
        Order order = orderDao.findByIdForUpdate(orderId).orElseThrow(() -> new BizException("订单不存在"));
        if (!storeDao.hasMerchantAccess(merchantId, order.storeId())) {
            throw new BizException(403, "无权操作该订单");
        }
        var pending = pendingExternalCancellation(orderId);
        if (pending.isPresent()) return orderDetail(orderId);
        return merchantRejectInternal(order, merchantId, reasonCode, note, goodsId, specId);
    }

    private Order.OrderView merchantRejectInternal(Order order, long merchantId, String reasonCode, String note,
                                                  Long goodsId, Long specId) {
        long orderId = order.id();
        if (order.status() == 5 && "MERCHANT".equals(order.cancelSource())) {
            return orderDetail(orderId);
        }
        if (order.status() != 1 || order.escrowStatus() != 0) {
            throw new BizException("仅待接单且资金托管中的订单可拒单");
        }

        MerchantRejectReason rejectReason = MerchantRejectReason.fromCode(reasonCode);
        String safeNote = requireMaxLength(note == null ? "" : note.trim(), 255, "拒单备注");
        long rejectedGoodsId = 0;
        long rejectedSpecId = 0;
        Order.OrderItem unavailableItem = null;
        String reason = rejectReason.message;
        if (rejectReason == MerchantRejectReason.ITEM_UNAVAILABLE) {
            if (goodsId == null || goodsId <= 0 || specId == null || specId < 0) {
                throw new BizException("缺货拒单请选择订单内的商品和规格");
            }
            rejectedGoodsId = goodsId;
            rejectedSpecId = specId;
            long targetGoodsId = rejectedGoodsId;
            long targetSpecId = rejectedSpecId;
            unavailableItem = parseItems(order.items()).stream()
                    .filter(item -> item.goodsId() == targetGoodsId && item.specId() == targetSpecId)
                    .findFirst()
                    .orElseThrow(() -> new BizException("缺货商品或规格不属于该订单"));
            reason = "「" + unavailableItem.displayName() + "」暂时缺货";
        }

        var cancellation = new ExternalRefundAttemptService.Cancellation("MERCHANT", rejectReason.name(), reason,
                merchantId, safeNote, rejectedGoodsId, rejectedSpecId);
        if (externalPaymentService != null && !externalPaymentService.prepareCancellationRefund(order, cancellation))
            return orderDetail(orderId);
        String now = LocalDateTime.now().format(FMT);
        if (!orderDao.rejectByMerchant(orderId, merchantId, rejectReason.name(), reason, safeNote,
                rejectedGoodsId, rejectedSpecId, now)) {
            throw new BizException("订单状态已变化，请刷新后重试");
        }
        rollbackStock(order);
        if (order.couponId() > 0) {
            couponDao.release(order.couponId(), now);
        }
        refundOrderPayment(order, new ExternalRefundAttemptService.Cancellation("MERCHANT", rejectReason.name(), reason,
                merchantId, safeNote, rejectedGoodsId, rejectedSpecId));
        if (unavailableItem != null) {
            disableUnavailableSku(order.storeId(), unavailableItem);
        }
        eventPublisher.publish(DomainEventPublisher.ORDER_CANCELLED, orderId,
                Map.of("userId", order.userId(), "source", "MERCHANT", "reasonCode", rejectReason.name(),
                        "reason", reason, "note", safeNote));
        return orderDetail(orderId);
    }

    private void disableUnavailableSku(long storeId, Order.OrderItem item) {
        if (item.specId() <= 0) {
            goodsDao.disableForStore(item.goodsId(), storeId);
            return;
        }
        specDao.disable(item.goodsId(), item.specId());
        List<GoodsSpec> activeSpecs = specDao.listByGoods(item.goodsId());
        if (activeSpecs.isEmpty()) {
            goodsDao.disableForStore(item.goodsId(), storeId);
            return;
        }
        double minPrice = activeSpecs.stream().mapToDouble(GoodsSpec::price).min().orElse(0);
        int stock = activeSpecs.stream().mapToInt(GoodsSpec::stock).sum();
        goodsDao.syncFromSpecs(item.goodsId(), minPrice, stock);
    }

    private enum MerchantRejectReason {
        ITEM_UNAVAILABLE("部分商品暂时缺货"),
        STORE_OVER_CAPACITY("商家当前订单较多，暂时无法接单"),
        STORE_TEMPORARILY_CLOSED("商家临时歇业，暂时无法接单"),
        OTHER("商家暂时无法接单");

        private final String message;

        MerchantRejectReason(String message) {
            this.message = message;
        }

        private static MerchantRejectReason fromCode(String code) {
            if (code == null || code.isBlank()) {
                throw new BizException("请选择拒单原因");
            }
            try {
                return valueOf(code.trim().toUpperCase(java.util.Locale.ROOT));
            } catch (IllegalArgumentException e) {
                throw new BizException("拒单原因无效");
            }
        }
    }

    private static void requireCancelableStatus(int status, int maxCancelableStatus) {
        if (maxCancelableStatus == 1 && status == 2) {
            throw new BizException("订单已进入制作，如需处理请联系平台");
        }
        if (maxCancelableStatus == 1 && status == 3) {
            throw new BizException("订单已进入配送，如需处理请联系平台");
        }
        if (status < 0 || status > maxCancelableStatus) {
            throw new BizException("当前状态不可取消");
        }
    }

    /** Recovery uses persisted authority and reason, without re-authorizing a possibly removed employee. */
    public Order.OrderView recoverCancellation(ExternalRefundAttemptService.Attempt attempt) {
        if (!"CANCEL".equals(attempt.kind())) throw new IllegalArgumentException("Not a cancellation intent");
        externalPaymentService.executeRefund(attempt);
        return TransactionRetries.execute(transactions, status -> finishCancellation(attempt));
    }

    private Order.OrderView finishCancellation(ExternalRefundAttemptService.Attempt attempt) {
        Order order = orderDao.findByIdForUpdate(attempt.orderId()).orElseThrow(() -> new BizException("订单不存在"));
        if (order.status() == 5 && order.escrowStatus() == 2) {
            refundAttempts.completeInTransaction(attempt.refundNo());
            return orderDetail(order.id());
        }
        var original = refundAttempts.cancellation(attempt);
        if ("MERCHANT".equals(original.source())) return merchantRejectInternal(order, original.operatorId(),
                original.reasonCode(), original.note(), original.goodsId(), original.specId());
        return cancelOrder(order, original.source(), original.reasonCode(), original.reason(),
                "USER".equals(original.source()) ? 1 : 3, original.operatorId());
    }

    <T> T inTransaction(java.util.function.Supplier<T> work) {
        return TransactionRetries.execute(transactions, status -> work.get());
    }

    /** All refund callers share the original payment channel; external charges are never credited as wallet balance. */
    public void refundOrderPayment(Order order) {
        refundOrderPayment(order, new ExternalRefundAttemptService.Cancellation("ADMIN", "PLATFORM_CANCELLED", "平台取消订单", 0, "", 0, 0));
    }

    private void refundOrderPayment(Order order, ExternalRefundAttemptService.Cancellation cancellation) {
        String channel = externalPaymentService == null ? PaymentChannels.BALANCE
                : externalPaymentService.refundOriginalPayment(order, cancellation);
        if (PaymentChannels.BALANCE.equals(channel)) userDao.addBalance(order.userId(), order.payAmount());
        paymentRecordDao.insert(order.id(), order.userId(), order.payAmount(), "REFUND", channel, "SUCCESS",
                LocalDateTime.now().format(FMT));
    }

    /** 售后规则统一由 AfterSalesService 执行，所有客户端共享同一政策。 */
    @Autowired
    private AfterSalesService afterSalesService;

    void configureAfterSales(AfterSalesService service) { this.afterSalesService = service; }

    @Transactional
    public RefundRecord applyRefund(long userId, long orderId, String reason) {
        return applyRefund(userId, orderId, null, reason);
    }

    @Transactional
    public RefundRecord applyRefund(long userId, long orderId, String reasonType, String reason) {
        return applyRefund(userId, orderId, reasonType, reason, null);
    }

    public List<RefundRecord> refundHistory(long userId, long orderId) {
        return afterSalesService.history(userId, orderId);
    }

    @Transactional
    public RefundRecord applyRefund(long userId, long orderId, String reasonType, String reason, String idempotencyKey) {
        return applyRefund(userId, orderId, reasonType, reason, idempotencyKey, null, List.of());
    }

    @Transactional
    public RefundRecord applyRefund(long userId, long orderId, String reasonType, String reason,
                                    String idempotencyKey, BigDecimal amount, List<String> evidenceImages) {
        return afterSalesService.apply(userId, orderId, reasonType, reason, idempotencyKey, amount, evidenceImages);
    }

    @Transactional
    public RefundRecord appealRefund(long userId, long orderId, long refundId, String reason, List<String> evidenceImages) {
        return afterSalesService.appeal(userId, orderId, refundId, reason, evidenceImages);
    }


    /** 回滚订单商品库存与秒杀名额（取消/退款时调用，必须在条件更新成功后的同一事务内）。 */
    void rollbackStock(Order order) {
        List<Order.OrderItem> items = parseItems(order.items());
        goodsDao.lockStockRows(items.stream().map(Order.OrderItem::goodsId).toList());
        for (Order.OrderItem item : items) {
            goodsDao.restoreStock(item.goodsId(), item.quantity());
            if (item.specId() > 0) {
                specDao.restoreStock(item.specId(), item.quantity());
            }
            if (item.seckillId() > 0) {
                seckillDao.restoreQuota(item.seckillId(), item.quantity());
                seckillDao.releaseOnce(order.userId(), item.seckillId());
            }
        }
        // 库存与秒杀名额已归还，让展示层重新读取真实余量
    }

    /**
     * 校验并解析下单所用规格：多规格菜品必须带 specId，无规格菜品不得带 specId。
     */
    private GoodsSpec resolveSpec(Goods goods, long specId) {
        if (goods.multiSpec()) {
            if (specId <= 0) {
                throw new BizException("「" + goods.name() + "」请先选择规格");
            }
            return goods.specs().stream()
                    .filter(item -> item.id() == specId)
                    .findFirst()
                    .orElseThrow(() -> new BizException("「" + goods.name() + "」所选规格已下架，请重新选择"));
        }
        if (specId > 0) {
            throw new BizException("「" + goods.name() + "」不支持规格选择");
        }
        return null;
    }

    @Transactional
    public Order.OrderView merchantFlow(long ownerId, long orderId, String action) {
        Order order = orderDao.findByIdForUpdate(orderId).orElseThrow(() -> new BizException("订单不存在"));
        requireNoExternalCancellation(orderId);
        if (!storeDao.hasMerchantAccess(ownerId, order.storeId())) {
            throw new BizException(403, "无权操作该订单");
        }
        String now = LocalDateTime.now().format(FMT);
        switch (action) {
            case "accept" -> {          // 商户接单：1 → 2
                requireStatus(order, 1);
                storeDao.lockForOrderAdmission(order.storeId(), false);
                requireStatusUpdated(orderDao.updateStatusFrom(orderId, 1, 2, "accept_time", now));
            }
            case "ready" -> {           // 出餐完成：写 ready_time，进入骑手待取餐池（数字状态仍为 2）
                requireStatus(order, 2);
                if (!orderDao.markReady(orderId, now)) {
                    throw new BizException("该订单已出餐，请勿重复操作");
                }
            }
            case "deliver" -> {         // 出餐配送：2 → 3（仅未分配骑手的订单，避免与骑手流程冲突）
                requireStatus(order, 2);
                requireNoRider(orderId);
                if (operations != null) {
                    operations.requireMode(orderId, "MERCHANT");
                    if (orderDao.findReadyTime(orderId).isBlank()) throw new BizException("请先确认出餐");
                }
                requireStatusUpdated(orderDao.merchantDeliver(orderId, now));
            }
            case "complete" -> {        // 确认送达：3 → 4（仅未分配骑手的订单）
                requireStatus(order, 3);
                requireNoRider(orderId);
                if (operations != null) operations.requireMode(orderId, "MERCHANT");
                requireStatusUpdated(orderDao.merchantComplete(orderId, now));
            }
            default -> throw new BizException("不支持的操作：" + action);
        }
        Order latest = requireOrder(orderId);
        return toViewWithRider(latest, 1);
    }

    // ============ 四端改造：骑手配送 ============

    /**
     * 待取餐池：已出餐且尚未分配骑手，且**门店落在该骑手配送半径内**。
     * 平台配单要求订单同时满足两侧半径：商家半径（用户地址到门店，下单时已校验，超距直接拒绝下单）
     * 与骑手半径（骑手设置的接单位置到门店）。骑手未设置接单位置时无法判定，返回空池（前端提示去设置）。
     */
    public List<Order.OrderView> riderPool(long riderId) {
        return riderPool(riderId, 1, 30).list();
    }

    public OrderPage riderPool(long riderId, int page, int pageSize) {
        int current = Math.max(1, page);
        int size = Math.clamp(pageSize, 1, 100);
        Rider rider = riderDao.findById(riderId).orElse(null);
        if (rider == null || rider.status() != 1 || rider.online() != 1 || !rider.hasLocation()) {
            return new OrderPage(List.of(), 0, current, size, false);
        }
        int radius = rider.deliveryRadius();
        int total = orderDao.countRiderPool(rider.latitude(), rider.longitude(), radius);
        List<Order.OrderView> list = riderPoolViews(orderDao.listRiderPool(rider.latitude(), rider.longitude(), radius,
                size, (long) (current - 1) * size));
        return new OrderPage(list, total, current, size, (long) current * size < total);
    }

    public record RiderPoolSlice(List<Order.OrderView> list, boolean hasMore, long nextAfterId) {}

    public RiderPoolSlice riderPoolAfter(long riderId, long afterId, int pageSize) {
        if (afterId < 0) { throw new BizException("订单列表位置无效，请刷新后重试"); }
        int size = Math.clamp(pageSize, 1, 100);
        Rider rider = riderDao.findById(riderId).orElse(null);
        if (rider == null || rider.status() != 1 || rider.online() != 1 || !rider.hasLocation()) {
            return new RiderPoolSlice(List.of(), false, 0);
        }
        int radius = rider.deliveryRadius();
        List<OrderDao.RiderPoolRow> rows = orderDao.listRiderPoolAfter(rider.latitude(), rider.longitude(), radius,
                size + 1, afterId);
        boolean hasMore = rows.size() > size;
        List<Order.OrderView> list = riderPoolViews(hasMore ? rows.subList(0, size) : rows);
        return new RiderPoolSlice(list, hasMore, hasMore ? list.getLast().id() : 0);
    }

    private List<Order.OrderView> riderPoolViews(List<OrderDao.RiderPoolRow> rows) {
        return rows.stream()
                .map(row -> {
                    Order order = row.order();
                    Order.OrderView view = order.toView(List.of(), new Order.AddressInfo(0, "", "", ""), "", 0L, "", "", row.readyTime());
                    if (operations != null) {
                        view = view.withCapabilities(operations.capabilities(order, row.readyTime(), 3, "RIDER", 0));
                    }
                    return view.forRiderPool().withCapabilities(view.capabilities());
                })
                .toList();
    }

    /** 该门店是否在骑手配送半径内（圆心=骑手接单位置）。 */
    private boolean riderCanServe(Rider rider, long storeId) {
        if (!rider.hasLocation()) {
            return false;
        }
        Store store = storeDao.findForDispatch(storeId).orElse(null);
        if (store == null) {
            return false;
        }
        double distanceKm = store.distanceKmTo(rider.latitude(), rider.longitude());
        if (distanceKm < 0) {
            return false;
        }
        return distanceKm <= rider.deliveryRadius() / 1000.0 + 1e-9;
    }

    /** 抢单/取餐/送达前校验骑手未被平台停用（控制器已做在线校验，服务层做独立防御）。 */
    private Rider requireActiveRider(long riderId) {
        Rider rider = riderDao.findById(riderId).orElseThrow(() -> new BizException("骑手不存在"));
        if (rider.status() != 1) {
            throw new BizException(403, "骑手账号已停用，请联系平台管理员");
        }
        return rider;
    }

    /** 骑手抢单：范围校验不持锁；只在最终裁决阶段短暂占用订单行，竞争失败立即返回。 */
    @Transactional(isolation = org.springframework.transaction.annotation.Isolation.READ_COMMITTED)
    public Order.OrderView riderGrab(long riderId, long orderId) {
        Rider rider = requireActiveRider(riderId);
        if (rider.online() != 1) {
            throw new BizException("请先上线后再接单");
        }
        Order order = requireOrder(orderId);
        // 抢单也要过半径判定：否则用订单 id 直接调用接口就能绕开派单范围
        if (!riderCanServe(rider, order.storeId())) {
            // 失败路径也保留退款恢复/配送方式的错误优先级，但无需占用订单行。
            requireNoExternalCancellation(orderId);
            if (operations != null) operations.requireMode(orderId, "RIDER");
            throw new BizException("该订单不在您的配送范围内，请调整接单范围或接单位置");
        }
        order = orderDao.findByIdForGrab(orderId)
                .orElseThrow(() -> new BizException(409, "该订单正在被处理，请刷新订单池后重试"));
        requireNoExternalCancellation(orderId);
        if (operations != null) operations.requireMode(orderId, "RIDER");
        // 响应丢失后的本人重试返回原接单结果，不能误报为被其他骑手接走。
        if (order.status() == 2 && orderDao.findRiderId(orderId) == riderId) {
            return toRiderView(order);
        }
        if (!orderDao.tryAssignRider(orderId, riderId)) {
            throw new BizException(409, "手慢了，该订单已被其他骑手接走或已不支持接单");
        }
        return toRiderView(requireOrder(orderId));
    }

    /** 骑手取餐：2 → 3（仅本人接单的订单）。 */
    @Transactional
    public Order.OrderView riderPickup(long riderId, long orderId) {
        requireActiveRider(riderId);
        orderDao.findByIdForUpdate(orderId).orElseThrow(() -> new BizException("订单不存在"));
        requireNoExternalCancellation(orderId);
        if (operations != null) operations.requireMode(orderId, "RIDER");
        String now = LocalDateTime.now().format(FMT);
        if (!orderDao.riderPickup(orderId, riderId, now)) {
            throw new BizException("无法取餐：请确认已接单且商家已出餐");
        }
        return toRiderView(requireOrder(orderId));
    }

    /** 骑手送达：3 → 4（仅本人配送的订单），单量与配送收入在同一事务内累加。 */
    @Transactional
    public Order.OrderView riderDeliver(long riderId, long orderId) {
        requireActiveRider(riderId);
        orderDao.findByIdForUpdate(orderId).orElseThrow(() -> new BizException("订单不存在"));
        requireNoExternalCancellation(orderId);
        if (operations != null) operations.requireMode(orderId, "RIDER");
        String now = LocalDateTime.now().format(FMT);
        if (!orderDao.riderDeliver(orderId, riderId, now)) {
            throw new BizException("无法送达：请确认已取餐且由你配送");
        }
        // 与订单状态同事务：否则订单已置 4 而收入累加失败时，重试会被条件更新拒绝，
        // 骑手单量/收入永久少记一笔且无补偿路径。
        Order order = orderDao.findById(orderId).orElseThrow(() -> new BizException("订单不存在"));
        riderDao.addCompleted(riderId, Math.min(order.deliveryFee(), order.payAmount()));
        return toRiderView(order);
    }

    /** 骑手的配送单列表。 */
    public List<Order.OrderView> riderOrders(long riderId) {
        return orderDao.listByRider(riderId).stream().map(this::toRiderView).toList();
    }

    public OrderPage riderOrders(long riderId, int page, int pageSize) {
        int size = Math.clamp(pageSize, 1, 100);
        int current = Math.max(page, 1);
        int total = orderDao.countByRider(riderId);
        long offset = (long) (current - 1) * size;
        List<Order.OrderView> list = orderDao.listByRider(riderId, size, offset).stream()
                .map(this::toRiderView).toList();
        return new OrderPage(list, total, current, size, (long) current * size < total);
    }

    private Order.OrderView toRiderView(Order order) {
        Order.OrderView view = toView(order, 3);
        return order.status() == 2 || order.status() == 3 ? view : view.forRiderHistory().withCapabilities(view.capabilities());
    }

    private void validatePageStatus(Integer status) {
        if (status != null && (status < 0 || status > 6)) {
            throw new BizException("订单状态筛选不合法");
        }
    }

    private Order.OrderView orderViewWithRider(Order order, String riderName, String riderPhone, String readyTime) {
        PayDeadline deadline = payDeadline(order);
        return withCapabilities(order, order.toView(parseItems(order.items()), parseAddress(order.address()), deadline.text(),
                deadline.epochMs(), riderName, riderPhone, readyTime == null ? "" : readyTime), 1);
    }

    public record OrderPage(List<Order.OrderView> list, int total, int page, int pageSize, boolean hasMore) {
    }

    @Transactional
    public Order.OrderView confirmOrder(long userId, long orderId) {
        Order order = orderDao.findByIdForUpdate(orderId).orElseThrow(() -> new BizException("订单不存在"));
        if (order.userId() != userId) {
            throw new BizException(403, "无权操作该订单");
        }
        if (order.status() != 4) {
            throw new BizException("订单尚未完成，不能确认收货");
        }
        if (!orderDao.releaseEscrow(orderId)) {
            throw new BizException("订单款项已结算或退款，不能重复确认");
        }
        settleMerchant(order, false);
        return orderDetail(orderId);
    }

    private double merchantSettlementAmount(Order order) {
        BigDecimal original = BigDecimal.valueOf(order.payAmount()).subtract(BigDecimal.valueOf(order.deliveryFee())).max(BigDecimal.ZERO);
        BigDecimal refunded = afterSalesService == null ? BigDecimal.ZERO : afterSalesService.merchantRefunded(order);
        return original.subtract(refunded).max(BigDecimal.ZERO).setScale(2, RoundingMode.HALF_UP).doubleValue();
    }

    @Transactional
    public boolean autoConfirmOrder(long orderId) {
        Order order = orderDao.findByIdForUpdate(orderId).orElse(null);
        if (order == null || order.status() != 4 || order.escrowStatus() != 0 || !orderDao.releaseEscrow(orderId)) {
            return false;
        }
        settleMerchant(order, true);
        return true;
    }

    private void settleMerchant(Order order, boolean automatic) {
        Store store = storeDao.findById(order.storeId()).orElseThrow(() -> new BizException("店铺不存在"));
        User merchant = userDao.findById(store.ownerId()).orElseThrow(() -> new BizException("商户不存在"));
        double settled = merchantSettlementAmount(order);
        if (afterSalesService != null) afterSalesService.payMerchantSettlement(order, BigDecimal.valueOf(settled));
        else userDao.addBalance(merchant.id(), settled);
        eventPublisher.publish(DomainEventPublisher.ORDER_SETTLED, order.id(),
                Map.of("merchantId", merchant.id(), "amount", settled, "automatic", automatic));
    }

    public int autoConfirmDeliveredOrders(int hours) {
        int settled = 0;
        long stop = System.nanoTime() + java.util.concurrent.TimeUnit.MILLISECONDS.toNanos(Math.clamp(backgroundBudgetMs, 100, 10000));
        Set<Long> visited = new HashSet<>();
        while (System.nanoTime() < stop && visited.size() < 5000) {
            List<Long> batch = orderDao.listAutoConfirmCandidates(hours);
            if (batch.isEmpty()) break;
            boolean progressed = false;
            for (long orderId : batch) {
                if (System.nanoTime() >= stop) break;
                if (!visited.add(orderId)) continue;
                progressed = true;
                try {
                    Boolean result = TransactionRetries.execute(transactions, status -> autoConfirmOrder(orderId));
                    if (Boolean.TRUE.equals(result)) settled++;
                    orderDao.clearBackgroundRetry(orderId, "CONFIRM");
                } catch (RuntimeException e) {
                    deferBackgroundOrder(orderId, "CONFIRM", e);
                    log.warn("[自动确认收货] 单笔结算失败 orderId={} exception={}", orderId,
                            e.getClass().getSimpleName(), e);
                }
            }
            if (!progressed) break;
        }
        return settled;
    }

    private void deferBackgroundOrder(long orderId, String task, RuntimeException original) {
        try { orderDao.deferBackgroundOrder(orderId, task); }
        catch (RuntimeException failure) { original.addSuppressed(failure); }
    }

    /**
     * 评价已完成订单（兼容旧签名，默认评价订单内第一个商品）
     */
    @Transactional(isolation = org.springframework.transaction.annotation.Isolation.READ_COMMITTED)
    public Review reviewOrder(long userId, long orderId, int rating, String content, List<String> tags) {
        return reviewOrder(userId, orderId, 0, rating, content, tags, List.of(), 0);
    }

    /** 评价已完成订单中的一个具体商品（兼容旧签名，无图、非匿名）。 */
    @Transactional(isolation = org.springframework.transaction.annotation.Isolation.READ_COMMITTED)
    public Review reviewOrder(long userId, long orderId, long goodsId, int rating, String content, List<String> tags) {
        return reviewOrder(userId, orderId, goodsId, rating, content, tags, List.of(), 0);
    }

    /**
     * 按菜品评价：一个订单内的每个商品可分别评价，评价后重算店铺/商品评分；
     * 订单内全部商品评价完才将 orders.reviewed 置 1。
     */
    @Transactional(isolation = org.springframework.transaction.annotation.Isolation.READ_COMMITTED)
    public Review reviewOrder(long userId, long orderId, long goodsId, int rating, String content,
                              List<String> tags, List<String> images, int anonymous) {
        List<String> reviewImages = ImageUploadValidator.validateUrls(images, 20, "评价图片");
        Order order = orderDao.findByIdForUpdate(orderId).orElseThrow(() -> new BizException("订单不存在"));
        if (order.userId() != userId) {
            throw new BizException(403, "无权评价该订单");
        }
        if (order.status() != 4 || order.escrowStatus() != 1) {
            throw new BizException("确认收货并结算后才能评价商品");
        }
        if (rating < 1 || rating > 5) {
            throw new BizException("评分范围 1-5");
        }
        User user = userDao.findById(userId).orElseThrow(() -> new BizException("用户不存在"));
        List<Order.OrderItem> orderItems = parseItems(order.items());
        long targetGoodsId = goodsId;
        if (targetGoodsId <= 0 && !orderItems.isEmpty()) {
            targetGoodsId = orderItems.get(0).goodsId();
        }
        final long selectedGoodsId = targetGoodsId;
        orderItems.stream()
                .filter(item -> item.goodsId() == selectedGoodsId)
                .findFirst()
                .orElseThrow(() -> new BizException("评价商品不在该订单中"));
        if (reviewDao.existsByOrderGoods(orderId, selectedGoodsId)) {
            throw new BizException("该商品已评价");
        }
        String now = LocalDateTime.now().format(FMT);
        long reviewId = reviewDao.insert(orderId, order.storeId(), selectedGoodsId, userId, user.username(),
                rating, requireMaxLength(content, 512, "评价内容"), toJson(tags == null ? List.of() : tags),
                toJson(reviewImages), anonymous == 0 ? 0 : 1, now);
        // 评价后重算店铺与商品平均评分
        storeDao.lockForRating(order.storeId());
        goodsDao.updateRating(selectedGoodsId, round1(reviewDao.avgGoodsRating(selectedGoodsId)));
        storeDao.updateRatingFromReviews(order.storeId());
        DomainEventPublisher.afterCommit(() -> {
            cache.evictByPattern("stores:*");
            cache.evict(HotDataCacheService.Keys.storeSource(order.storeId()));
        });
        // 订单内全部商品评价完才标记整单已评价
        long distinctGoods = orderItems.stream().map(Order.OrderItem::goodsId).distinct().count();
        if (reviewDao.countByOrder(orderId) >= distinctGoods) {
            orderDao.markReviewed(orderId);
        }
        return reviewDao.findById(reviewId).orElseThrow(() -> new BizException("评价失败"));
    }

    // ============ 商户统计 ============

    /**
     * 商户统计：固定返回今日/本周/本月三档（周一为一周起点，与前端 AppStorageManager 口径一致）。
     * 不接收 range 参数——历史上它被声明过却从未使用，非法值还会被静默忽略，
     * 与其留一个骗人的入参，不如让接口签名如实反映"三档一起返回"。
     */
    public MerchantStats merchantStats(long ownerId, long storeId) {
        List<Store> stores = storeDao.listAccessibleByMerchant(ownerId);
        if (stores.isEmpty()) {
            return MerchantStats.empty();
        }
        long sid = storeId > 0 ? storeId : stores.get(0).id();
        boolean owned = stores.stream().anyMatch(s -> s.id() == sid);
        if (!owned) {
            throw new BizException(403, "无权查看该店铺统计");
        }
        LocalDate today = LocalDate.now();
        LocalDate weekStart = today.minusDays(today.getDayOfWeek().getValue() - 1);
        LocalDate monthStart = today.withDayOfMonth(1);
        String todayStart = today.atStartOfDay().format(FMT);
        String tomorrowStart = today.plusDays(1).atStartOfDay().format(FMT);
        List<String> dayStarts = new ArrayList<>();
        for (int i = 6; i >= 0; i--) {
            dayStarts.add(today.minusDays(i).atStartOfDay().format(FMT));
        }
        OrderDao.MerchantStatsAggregate aggregate = orderDao.aggregateMerchantStats(sid, todayStart,
                tomorrowStart, weekStart.atStartOfDay().format(FMT), monthStart.atStartOfDay().format(FMT), dayStarts);
        return new MerchantStats(aggregate.todayCompleted(), aggregate.todayIncome(), aggregate.todayOrders(),
                aggregate.weekCompleted(), aggregate.weekIncome(), aggregate.weekOrders(), aggregate.monthCompleted(),
                aggregate.monthIncome(), aggregate.monthOrders(), aggregate.totalOrders(), aggregate.totalIncome(),
                aggregate.dayIncome(), aggregate.statusCounts());
    }

    public record MerchantStats(long todayCount, double todayIncome, long todayOrderCount, long weekCount,
                                double weekIncome, long weekOrderCount, long monthCount, double monthIncome,
                                long monthOrderCount, long totalCount, double totalIncome,
                                List<Double> weekRevenue, List<Long> todayStatus) {
        public static MerchantStats empty() {
            return new MerchantStats(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                    List.of(0d, 0d, 0d, 0d, 0d, 0d, 0d), List.of(0L, 0L, 0L, 0L, 0L));
        }
    }

    // ============ 工具 ============

    private Order requireOrder(long orderId) {
        return orderDao.findById(orderId).orElseThrow(() -> new BizException("订单不存在"));
    }

    private boolean isExpired(String expireTime) {
        try {
            return LocalDateTime.parse(expireTime, FMT).isBefore(LocalDateTime.now());
        } catch (Exception e) {
            // 含 null：券过期时间缺失一律按已过期处理，不能抛 NPE 变成 500
            return true;
        }
    }

    private void requireStatus(Order order, int expected) {
        if (order.status() != expected) {
            throw new BizException("订单状态不允许该操作（当前状态码 " + order.status() + "）");
        }
    }

    /** 条件状态更新失败 = 期间已被其它操作改变（用户取消/骑手接单），必须回滚整单。 */
    private void requireStatusUpdated(boolean updated) {
        if (!updated) {
            throw new BizException("订单状态已变化，请刷新后重试");
        }
    }

    /** 长度上限校验：列宽有限，超长会在写库时抛 500，这里提前给出可读的 400 提示。 */
    private static String requireMaxLength(String value, int max, String field) {
        String safe = value == null ? "" : value;
        if (safe.length() > max) {
            throw new BizException(field + "最多 " + max + " 个字符");
        }
        return safe;
    }

    /** 四端改造：订单一旦分配骑手，配送与送达只能由骑手完成，商户不得再操作。 */
    private void requireNoRider(long orderId) {
        if (orderDao.findRiderId(orderId) > 0) {
            throw new BizException("该订单已由骑手配送，商户无需操作");
        }
    }

    /** 当前 MVP 仅支持外卖配送；先拒绝自取单，避免订单进入不存在的履约状态机。 */
    private static String normalizeDeliveryType(String deliveryType) {
        String t = deliveryType == null ? "" : deliveryType.trim().toUpperCase();
        if ("PICKUP".equals(t)) {
            throw new BizException("当前版本暂不支持到店自取，请选择外卖配送");
        }
        return "DELIVERY";
    }

    /** 当前未建设预约容量与改期规则，只接受立即配送。 */
    private static String normalizeExpectTime(String expectTime) {
        if (expectTime == null || expectTime.isBlank() || "立即送达".equals(expectTime.trim())) {
            return "";
        }
        throw new BizException("当前仅支持立即配送，暂不支持预约送达");
    }

    private Order.OrderView withCapabilities(Order order, Order.OrderView view, int role) {
        return operations == null ? view : view.withCapabilities(operations.capabilities(order, view.readyTime(), role));
    }

    private Order.OrderView toView(Order order) { return toView(order, 0); }

    private Order.OrderView toView(Order order, int role) {
        List<Order.OrderItem> items = parseItems(order.items());
        Order.AddressInfo address = parseAddress(order.address());
        var deadline = payDeadline(order);
        return withCapabilities(order, order.toView(items, address, deadline.text, deadline.epochMs, "", "", orderDao.findReadyTime(order.id())), role);
    }

    /** 待付款订单的支付截止时间（前端倒计时用）；非待付款返回空串和0。 */
    private record PayDeadline(String text, long epochMs) {}

    private PayDeadline payDeadline(Order order) {
        if (order.status() != 0) {
            return new PayDeadline("", 0L);
        }
        try {
            var deadline = LocalDateTime.parse(order.createTime(), FMT)
                    .plusMinutes(Math.max(payTimeoutMinutes, 1));
            long epochMs = deadline.atZone(java.time.ZoneId.systemDefault()).toInstant().toEpochMilli();
            return new PayDeadline(deadline.format(FMT), epochMs);
        } catch (DateTimeParseException e) {
            return new PayDeadline("", 0L);
        }
    }

    /** 订单详情视图：附带骑手姓名/电话（未分配骑手时为空）与出餐时间（未出餐为空）。 */
    private Order.OrderView toViewWithRider(Order order) { return toViewWithRider(order, 0); }

    private Order.OrderView toViewWithRider(Order order, int role) {
        List<Order.OrderItem> items = parseItems(order.items());
        Order.AddressInfo address = parseAddress(order.address());
        String riderName = "";
        String riderPhone = "";
        if (riderDao != null) {
            long riderId = orderDao.findRiderId(order.id());
            if (riderId > 0) {
                Rider rider = riderDao.findById(riderId).orElse(null);
                if (rider != null) {
                    riderName = rider.name();
                    riderPhone = rider.phone();
                }
            }
        }
        var deadline = payDeadline(order);
        return withCapabilities(order, order.toView(items, address, deadline.text, deadline.epochMs, riderName, riderPhone,
                orderDao.findReadyTime(order.id())), role);
    }

    private List<Order.OrderItem> parseItems(String json) {
        try {
            return objectMapper.readValue(json, new TypeReference<List<Order.OrderItem>>() {
            });
        } catch (Exception e) {
            return List.of();
        }
    }

    private Order.AddressInfo parseAddress(String json) {
        try {
            return objectMapper.readValue(json, Order.AddressInfo.class);
        } catch (Exception e) {
            return new Order.AddressInfo(0, "", "", "");
        }
    }

    private String toJson(Object obj) {
        try {
            return objectMapper.writeValueAsString(obj);
        } catch (Exception e) {
            throw new BizException("数据序列化失败");
        }
    }

    private String genOrderNo() {
        return BusinessIdGenerator.nextId();
    }

    /**
     * 落库订单，遇订单号唯一键冲突换号重试一次。
     *
     * <p>完整雪花 ID 配合独立配置的 workerId 发号；唯一索引仍作为最后防线，
     * 换号重试仍冲突时停止，避免掩盖节点配置或时钟异常。</p>
     *
     * <p><b>注意</b>：本方法必须在事务内调用，且重试仅针对本行 INSERT。MySQL 的唯一键冲突
     * 只回滚该语句，不影响同事务内已完成的库存扣减与秒杀名额占用。</p>
     */
    private long insertOrderWithUniqueRetry(Order order) {
        try {
            return orderDao.insert(order);
        } catch (DuplicateKeyException e) {
            if (!isOrderNoDuplicate(e)) {
                throw e;
            }
            log.warn("[下单] 订单号冲突，换号重试一次 orderNo={} workerId={}",
                    order.orderNo(), BusinessIdGenerator.workerId());
            try {
                return orderDao.insert(order.withOrderNo(genOrderNo()));
            } catch (DuplicateKeyException retryFailure) {
                // 连续两次撞号已不是概率问题，直接失败让上层/用户重试，避免掩盖真实故障
                log.warn("[下单] 换号重试仍冲突 orderNo={} workerId={}",
                        order.orderNo(), BusinessIdGenerator.workerId());
                throw new BizException("订单号生成冲突，请重试");
            }
        }
    }

    /** 判断唯一键冲突是否来自 order_no（而非同事务其他表的唯一键）。 */
    private boolean isOrderNoDuplicate(DuplicateKeyException e) {
        String message = e.getMostSpecificCause().getMessage();
        return message != null && message.toLowerCase().contains("order_no");
    }

    private static double round1(double v) {
        return Math.round(v * 10.0) / 10.0;
    }
}
