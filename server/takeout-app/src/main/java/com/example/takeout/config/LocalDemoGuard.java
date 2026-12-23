package com.example.takeout.config;

import org.springframework.beans.factory.config.BeanFactoryPostProcessor;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.context.annotation.Profile;
import org.springframework.core.env.Environment;

/** 在数据源、Flyway 和 Redis 客户端创建前拒绝外部连接覆盖。 */
@Configuration(proxyBeanMethods = false)
@Profile("local-demo")
class LocalDemoGuard {
    @Bean
    static BeanFactoryPostProcessor checkLocalDemo(Environment env) {
        return factory -> validate(env);
    }

    static void validate(Environment env) {
        if (env.getActiveProfiles().length != 1 || !"local-demo".equals(env.getActiveProfiles()[0])) {
            throw invalid("spring.profiles.active");
        }
        require(env, "server.address", "127.0.0.1");
        require(env, "server.port", "8087");
        require(env, "spring.datasource.url", "jdbc:mysql://127.0.0.1:3306/takeout_demo"
                + "?useSSL=false&serverTimezone=Asia/Shanghai&characterEncoding=utf8&allowPublicKeyRetrieval=true");
        require(env, "spring.datasource.username", "takeout_demo");
        require(env, "spring.data.redis.host", "127.0.0.1");
        require(env, "spring.data.redis.port", "6379");
        require(env, "spring.data.redis.database", "12");
        for (String key : new String[]{"spring.datasource.hikari.jdbc-url", "spring.datasource.jndi-name",
                "spring.flyway.url", "spring.data.redis.url", "spring.data.redis.cluster.nodes",
                "spring.data.redis.sentinel.master"}) {
            if (env.containsProperty(key)) throw invalid(key);
        }
        for (String key : new String[]{"mq.enabled", "erp.enabled", "push.enabled", "data-seed.enabled",
                "payment.real-enabled", "payment.sandbox", "payment.mock-enabled", "demo.recharge-enabled"}) {
            require(env, "takeout." + key, "false");
        }
        require(env, "takeout.sms.provider", "mock");
        require(env, "takeout.security.rate-limit.enabled", "true");
        require(env, "takeout.upload.provider", "local");
    }

    private static void require(Environment env, String key, String expected) {
        if (!expected.equals(env.getProperty(key))) throw invalid(key);
    }

    private static IllegalStateException invalid(String key) {
        return new IllegalStateException("本机演示禁止覆盖连接或启用外部服务，请检查 " + key);
    }
}
