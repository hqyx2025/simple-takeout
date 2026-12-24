package com.example.takeout.service;

import com.example.takeout.common.ApiResponse;
import com.example.takeout.common.BizException;
import com.fasterxml.jackson.databind.JsonNode;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.stereotype.Component;
import org.springframework.http.client.SimpleClientHttpRequestFactory;
import org.springframework.web.client.RestClient;
import org.springframework.web.client.RestClientException;
import org.springframework.web.util.UriComponentsBuilder;
import java.time.Duration;


/** Server-side proxy for Amap Web Service APIs; the REST key never reaches the app. */
@Component
public class AmapClient {

    private final RestClient client;
    private final String restKey;
    private final String securityCode;

    @Autowired
    public AmapClient(@Value("${takeout.amap.rest-key:}") String restKey,
                              @Value("${takeout.amap.security-code:}") String securityCode) {
        this(restKey, securityCode, mapClient());
    }

    public AmapClient(String restKey, String securityCode, RestClient client) {
        this.client = client;
        this.restKey = restKey == null ? "" : restKey.trim();
        this.securityCode = securityCode == null ? "" : securityCode.trim();
    }

    private static RestClient mapClient() {
        var factory = new SimpleClientHttpRequestFactory();
        factory.setConnectTimeout(Duration.ofSeconds(4));
        factory.setReadTimeout(Duration.ofSeconds(8));
        return com.example.takeout.common.JsonRestClients.builder().baseUrl("https://restapi.amap.com").requestFactory(factory).build();
    }

    public JsonNode checked(String path, UriComponentsBuilder builder) {
        JsonNode result = proxy(path, builder).data();
        if (!"1".equals(result.path("status").asText())) {
            throw new BizException(503, "地图定位服务暂不可用，请稍后重试或搜索地点");
        }
        return result;
    }

    public ApiResponse<JsonNode> proxy(String path, UriComponentsBuilder builder) {
        if (restKey.isEmpty()) throw new BizException(503, "地图服务未配置，请联系管理员");
        UriComponentsBuilder request = builder.path(path).queryParam("key", restKey);
        if (!securityCode.isEmpty()) {
            request.queryParam("jscode", securityCode);
        }
        JsonNode body;
        try { body = client.get().uri(request.scheme("https").host("restapi.amap.com").build().encode().toUri()).retrieve().body(JsonNode.class); }
        catch (RestClientException e) { throw new BizException(503, "地图服务连接失败，请稍后重试或手动输入地址"); }
        if (body == null) throw new BizException(503, "地图服务返回为空");
        return ApiResponse.ok(body);
    }
}
