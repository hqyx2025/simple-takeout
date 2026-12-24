package com.example.takeout.controller;

import com.example.takeout.common.ApiResponse;
import com.example.takeout.common.BizException;
import com.fasterxml.jackson.databind.JsonNode;
import com.example.takeout.service.AmapClient;
import org.springframework.http.MediaType;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;
import org.springframework.web.util.UriComponentsBuilder;
import java.util.Locale;

/** Server-side proxy for Amap Web Service APIs; the REST key never reaches the app. */
@RestController
@RequestMapping("/api/location")
public class LocationController {

    private final AmapClient amap;

    public LocationController(AmapClient amap) {
        this.amap = amap;
    }

    /** Browser coordinates are WGS84; convert before querying Amap or saving GCJ02 data. */
    @GetMapping("/reverse")
    public ApiResponse<BrowserLocation> reverse(@RequestParam double longitude, @RequestParam double latitude) {
        validateCoordinate(longitude, latitude);
        JsonNode converted = amap.checked("/v3/assistant/coordinate/convert", UriComponentsBuilder.newInstance()
                .queryParam("locations", String.format(Locale.ROOT, "%.7f,%.7f", longitude, latitude))
                .queryParam("coordsys", "gps"));
        String[] coordinates = converted.path("locations").asText().split(",");
        if (coordinates.length != 2) throw new BizException(503, "地图坐标转换失败，请重试或搜索地点");
        double lng;
        double lat;
        try { lng = Double.parseDouble(coordinates[0]); lat = Double.parseDouble(coordinates[1]); }
        catch (NumberFormatException e) { throw new BizException(503, "地图坐标转换失败，请重试或搜索地点"); }
        validateCoordinate(lng, lat);
        JsonNode result = amap.checked("/v3/geocode/regeo", UriComponentsBuilder.newInstance()
                .queryParam("location", String.format(Locale.ROOT, "%.7f,%.7f", lng, lat))
                .queryParam("extensions", "base"));
        String address = result.path("regeocode").path("formatted_address").asText("");
        if (address.isBlank()) throw new BizException(503, "当前位置暂无可用地址，请手动搜索地点");
        return ApiResponse.ok(new BrowserLocation(lng, lat, address));
    }

    public record BrowserLocation(double longitude, double latitude, String address) {}

    @GetMapping(value = "/nearby", produces = MediaType.APPLICATION_JSON_VALUE)
    public ApiResponse<JsonNode> nearby(@RequestParam double longitude, @RequestParam double latitude,
                                        @RequestParam(defaultValue = "1") int page) {
        validateCoordinate(longitude, latitude);
        if (page < 1 || page > 100) throw new BizException("附近地点页码无效");
        return amap.proxy("/v3/place/around", UriComponentsBuilder.newInstance()
                .queryParam("location", "%.6f,%.6f".formatted(longitude, latitude))
                .queryParam("radius", 1000).queryParam("sortrule", "distance")
                .queryParam("offset", 20).queryParam("page", page));
    }

    @GetMapping(value = "/search", produces = MediaType.APPLICATION_JSON_VALUE)
    public ApiResponse<JsonNode> search(@RequestParam String keyword) {
        String value = keyword == null ? "" : keyword.trim();
        if (value.isEmpty() || value.length() > 80) throw new BizException("搜索关键词无效");
        return amap.proxy("/v3/place/text", UriComponentsBuilder.newInstance()
                .queryParam("keywords", value).queryParam("offset", 20).queryParam("page", 1)
                .queryParam("extensions", "all"));
    }

    @GetMapping(value = "/geocode", produces = MediaType.APPLICATION_JSON_VALUE)
    public ApiResponse<JsonNode> geocode(@RequestParam String address) {
        String value = address == null ? "" : address.trim();
        if (value.isEmpty() || value.length() > 160) throw new BizException("地址关键词无效");
        return amap.proxy("/v3/geocode/geo", UriComponentsBuilder.newInstance()
                .queryParam("address", value).queryParam("output", "JSON"));
    }

    /** 返回下一层行政区，省、市、区均使用地图服务的真实编码。 */
    @GetMapping(value = "/districts", produces = MediaType.APPLICATION_JSON_VALUE)
    public ApiResponse<JsonNode> districts(@RequestParam(defaultValue = "中国") String parent) {
        if (!"中国".equals(parent) && !parent.matches("[0-9]{6}")) {
            throw new BizException("行政区编码无效");
        }
        return ApiResponse.ok(amap.checked("/v3/config/district", UriComponentsBuilder.newInstance()
                .queryParam("keywords", parent).queryParam("subdistrict", 1)
                .queryParam("extensions", "base")));
    }

    private void validateCoordinate(double longitude, double latitude) {
        if (!Double.isFinite(longitude) || !Double.isFinite(latitude)
                || longitude < -180 || longitude > 180 || latitude < -90 || latitude > 90
                || (longitude == 0 && latitude == 0)) {
            throw new BizException("定位坐标无效");
        }
    }
}
