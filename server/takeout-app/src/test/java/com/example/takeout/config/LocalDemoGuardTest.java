package com.example.takeout.config;

import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.config.YamlPropertiesFactoryBean;
import org.springframework.core.io.ClassPathResource;
import org.springframework.mock.env.MockEnvironment;

import static org.junit.jupiter.api.Assertions.*;

class LocalDemoGuardTest {
    private MockEnvironment profile() {
        var yaml = new YamlPropertiesFactoryBean();
        yaml.setResources(new ClassPathResource("application-local-demo.yml"));
        var env = new MockEnvironment();
        env.setActiveProfiles("local-demo");
        yaml.getObject().forEach((key, value) -> env.setProperty(key.toString(), value.toString()));
        return env;
    }

    @Test void localProfileSupportsOnlyLocalDemoServices() {
        var env = profile();
        LocalDemoGuard.validate(env);
        assertEquals("false", env.getProperty("takeout.demo.recharge-enabled"));
        assertEquals("true", env.getProperty("takeout.sms.expose-mock-code"));
    }

    @Test void rejectsOverridesBeforeCreatingClients() {
        var mixed = profile();
        mixed.addActiveProfile("production");
        assertThrows(IllegalStateException.class, () -> LocalDemoGuard.validate(mixed));
        for (String key : new String[]{"spring.datasource.url", "spring.datasource.hikari.jdbc-url",
                "spring.flyway.url", "spring.data.redis.host", "spring.data.redis.url",
                "spring.data.redis.cluster.nodes", "spring.data.redis.sentinel.master",
                "server.address", "takeout.mq.enabled", "takeout.payment.sandbox", "takeout.sms.provider",
                "takeout.security.rate-limit.enabled", "takeout.demo.recharge-enabled"}) {
            var env = profile().withProperty(key, "remote.invalid");
            var failure = assertThrows(IllegalStateException.class, () -> LocalDemoGuard.validate(env));
            assertTrue(failure.getMessage().contains(key));
        }
    }
}
