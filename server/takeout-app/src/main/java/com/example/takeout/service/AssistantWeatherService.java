package com.example.takeout.service;

import com.example.takeout.common.BizException;
import org.springframework.stereotype.Service;
import org.springframework.web.util.UriComponentsBuilder;

import java.util.regex.Pattern;

/** 只查询用户问题里明确给出的地名，不读收货地址或设备坐标。 */
@Service
public class AssistantWeatherService {
    private static final Pattern REQUEST = Pattern.compile(
            "^(?:你好|请问|请|帮我|查一下|查查|查询|看看|告诉我|今天|现在|当前|实时|[，, ])*"
            + "([\\p{IsHan}]{2,16}?)(?:今天|现在|当前|实时|的|那边|附近|[，, ])*"
            + "(?:天气|气温|多少度|下雨吗|冷吗|热吗|温度)(?:如何|怎样|怎么样|是什么|是多少|多少|呢|啊|呀|气温|温度|几度|多少度|[，,。？！?! ])*$");
    private final AmapClient amap;

    public AssistantWeatherService(AmapClient amap) { this.amap = amap; }

    public String current(String question) {
        if (question.length() > 60 || question.matches(".*(明天|后天|昨天|下周|预报|未来|订单|地址|手机|密码).*")) return null;
        var match = REQUEST.matcher(question);
        if (!match.matches()) return null;
        String place = match.group(1);
        if (place.matches("今天|现在|当地|这里|附近|当前|实时|我们这|我这边")) {
            return "想查哪个地方的天气？可以直接问“南宁学院今天天气怎么样”。";
        }
        try {
            var geo = amap.checked("/v3/geocode/geo", UriComponentsBuilder.newInstance()
                    .queryParam("address", place)).path("geocodes").path(0);
            String code = geo.path("adcode").asText("");
            if (!code.matches("[0-9]{6}")) return "没有找到这个地点，请补充所在城市后再查天气。";
            var live = amap.checked("/v3/weather/weatherInfo", UriComponentsBuilder.newInstance()
                    .queryParam("city", code).queryParam("extensions", "base")).path("lives").path(0);
            String degrees = live.path("temperature").asText("");
            String time = live.path("reporttime").asText("");
            String city = live.path("city").asText("");
            String weather = live.path("weather").asText("");
            if (!degrees.matches("-?\\d+(\\.\\d+)?") || time.isBlank() || city.isBlank() || weather.isBlank()) {
                return "暂时没有该地区的天气实况，请稍后再查。";
            }
            return place + "（" + city + "）天气实况：" + weather + "，气温 " + degrees + "℃。\n高德天气 · " + time;
        } catch (BizException ex) {
            return "暂时无法获取实时天气，请稍后再查。";
        }
    }
}
