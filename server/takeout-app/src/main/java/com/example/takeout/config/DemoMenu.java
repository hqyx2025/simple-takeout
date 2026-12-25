package com.example.takeout.config;

import org.springframework.core.io.ClassPathResource;

import java.io.IOException;
import java.io.UncheckedIOException;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import java.util.Collections;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;

/** 演示门店按名称选菜单，商品 ID 由各环境独立分配。 */
record DemoMenu(String store, int category, List<Dish> dishes) {
    static final Map<String, DemoMenu> BY_STORE = load();

    record Dish(String name, int price, String image, String section, String description) {}

    boolean campus() {
        return store.startsWith("【演示】南院");
    }

    String section(Dish dish) {
        return dishes.getFirst().equals(dish) ? "招牌热销" : dish.section();
    }

    private static List<String[]> rows(String file) {
        try {
            return new ClassPathResource("demo/" + file).getContentAsString(StandardCharsets.UTF_8)
                    .lines().skip(1).map(line -> line.split("\t", -1)).toList();
        } catch (IOException ex) {
            throw new UncheckedIOException(ex);
        }
    }

    private static Map<String, DemoMenu> load() {
        Map<String, Dish> dishes = new HashMap<>();
        for (String[] row : rows("dishes.tsv")) {
            String image = row[2].isEmpty() ? "" : "/uploads/catalog-photos-v1/food-" + row[2] + ".jpg";
            String description = row[4] + (image.isEmpty() ? "" : " · 同类实拍供参考");
            Dish dish = new Dish(row[0], Integer.parseInt(row[1]), image, row[3], description);
            if (dishes.put(row[0], dish) != null) throw new IllegalStateException("重复菜名 " + row[0]);
        }
        Map<String, DemoMenu> stores = new LinkedHashMap<>();
        for (String[] row : rows("menus.tsv")) {
            List<Dish> items = Arrays.stream(row[2].split(" "))
                    .map(name -> Objects.requireNonNull(dishes.get(name), name)).toList();
            DemoMenu menu = new DemoMenu(row[0], Integer.parseInt(row[1]), items);
            if (stores.put(row[0], menu) != null) throw new IllegalStateException("重复门店 " + row[0]);
        }
        return Collections.unmodifiableMap(stores);
    }
}
