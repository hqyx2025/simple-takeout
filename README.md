# 简单外卖

面向同城外卖的毕业设计项目，提供 HarmonyOS NEXT 原生客户端和网页端，覆盖从点餐、商户出餐到配送、评价与售后的业务流程。

[网页体验](https://hqyx.website/takeout/) · [开发参考](md/开发参考.md) · [设备实测指南](md/设备实测指南.md)

## 四端功能

| 角色 | 主要功能 |
| --- | --- |
| 用户 | 浏览和搜索店铺、选规格、加购下单、查看配送进度、评价与售后。 |
| 商户 | 管理店铺、菜单和库存，接单出餐、处理售后，查看经营数据。 |
| 骑手 | 设置接单位置和范围，抢单、取餐、配送与确认送达。 |
| 平台管理 | 审核与管理店铺、账号和订单，处理退款及配送异常。 |

网页的商户和管理端还提供采购与库存功能，用于管理供应商、包装耗材、采购及收货。不与菜品可售库存混用。

## 技术架构

| 路径 | 职责 |
| --- | --- |
| `entry/` | HarmonyOS NEXT API 26，使用 ArkTS / ArkUI，一个 HAP 承载四个角色。 |
| `server/takeout-app/` | Spring Boot / Java 25，处理账号、订单、菜品库存、支付与售后。 |
| `server/takeout-erp/` | 独立的采购与耗材服务，使用独立数据库。 |
| `server/takeout-gateway/` | 统一 API 入口，向交易与 ERP 服务转发请求。 |
| `server/takeout-common/` | 共享模型和基础组件，不单独运行。 |

MySQL 存储业务数据，Redis 用于缓存及限流，RocketMQ 与事务性 Outbox 用于异步事件。

## 开始使用

- 本地构建与运行：见[开发参考](md/开发参考.md#3-构建与运行)。
- 模拟器或真机安装、自动化验证：见[设备实测指南](md/设备实测指南.md)和[脚本说明](scripts/README.md)。
- 了解界面：[四端页面原型](md/页面原型索引.md)。

<details>
<summary>登录限流与本机排障</summary>

登录限流按请求来源和账号分别统计。每项的时间单位为秒，部署值以实际环境为准。

| 统计范围 | 次数上限 | 统计窗口 | 封禁时间 |
| --- | --- | --- | --- |
| 同来源失败 | `TAKEOUT_LOGIN_FAILURE_LIMIT` | `TAKEOUT_LOGIN_FAILURE_WINDOW_SECONDS` | `TAKEOUT_LOGIN_FAILURE_BLOCK_SECONDS` |
| 同来源全部尝试 | `TAKEOUT_LOGIN_TOTAL_LIMIT` | `TAKEOUT_LOGIN_TOTAL_WINDOW_SECONDS` | `TAKEOUT_LOGIN_TOTAL_BLOCK_SECONDS` |
| 同账号失败 | `TAKEOUT_LOGIN_ACCOUNT_LIMIT` | `TAKEOUT_LOGIN_ACCOUNT_WINDOW_SECONDS` | `TAKEOUT_LOGIN_ACCOUNT_BLOCK_SECONDS` |
| 同账号全部尝试 | `TAKEOUT_LOGIN_ACCOUNT_TOTAL_LIMIT` | `TAKEOUT_LOGIN_ACCOUNT_TOTAL_WINDOW_SECONDS` | `TAKEOUT_LOGIN_ACCOUNT_TOTAL_BLOCK_SECONDS` |

`TAKEOUT_LOGIN_VERIFY_MAX_CONCURRENT` 限制每个实例的并发验密数，`TAKEOUT_LOGIN_VERIFY_WAIT_MILLIS` 控制等待毫秒数。调整前检查 CPU 使用率和排队时长。
Redis 异常时各实例使用本地计数。重启应用会丢失该实例的全部本地窗口，并可能中断在途请求。恢复后须验证 Redis 预算是否重新跨实例共享。

</details>

项目仅供学习与非商业使用。支付宝沙箱与应用余额用于演示，不代表真实资金收付。[许可协议](LICENSE)
