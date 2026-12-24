package com.example.takeout.service;

import com.fasterxml.jackson.databind.ObjectMapper;
import org.junit.jupiter.api.Test;
import static org.junit.jupiter.api.Assertions.*;
import static org.mockito.Mockito.*;

class AssistantWeatherServiceTest {
    @Test void campusWeatherUsesObservationWithTimestampAndNeverGuesses() throws Exception {
        var provider = mock(AmapClient.class);
        var service = new AssistantWeatherService(provider);
        var mapper = new ObjectMapper();
        assertNull(service.current("解释天气预报的原理"));
        assertNull(service.current("查看我的订单"));
        verifyNoInteractions(provider);
        when(provider.checked(eq("/v3/geocode/geo"), any())).thenReturn(
                mapper.readTree("{\"geocodes\":[{\"adcode\":\"450109\"}]}"));
        when(provider.checked(eq("/v3/weather/weatherInfo"), any())).thenReturn(
                mapper.readTree("""
                {"lives":[{"city":"邕宁区","temperature":"22","weather":"晴","reporttime":"12:30"}]}
                """),mapper.readTree("{}"));
        String report = service.current("今天南宁学院天气是什么，温度呢。");
        assertTrue(report.contains("南宁学院（邕宁区）"));
        assertTrue(report.contains("22℃"));
        assertTrue(report.contains("12:30"));
        assertFalse(service.current("南宁学院今天天气怎么样").contains("℃"));
    }
}
