package com.example.takeout.config;

import org.junit.jupiter.api.Test;

import static org.junit.jupiter.api.Assertions.*;

class DemoMenuTest {
    @Test
    void everyMenuHasDistinctNamedDishesAndUsableSections() {
        assertEquals(40, DemoMenu.BY_STORE.values().stream().filter(m -> !m.campus()).count());
        assertEquals(12, DemoMenu.BY_STORE.values().stream().filter(DemoMenu::campus).count());
        for (DemoMenu menu : DemoMenu.BY_STORE.values()) {
            assertEquals(menu.campus() ? 3 : 30, menu.dishes().size(), menu.store());
            assertEquals(menu.dishes().size(), menu.dishes().stream().map(DemoMenu.Dish::name).distinct().count(), menu.store());
            assertTrue(menu.dishes().stream().map(menu::section).distinct().count() >= 2, menu.store());
            for (DemoMenu.Dish dish : menu.dishes()) {
                assertFalse(dish.name().matches(".*(菜品|经典单品|加料升级|特色主食|人气小吃|时令饮品|招牌套餐).*"), dish.name());
                assertTrue(dish.price() > 0 && dish.price() < 60, dish.name());
                assertFalse(dish.description().isBlank());
            }
        }
    }

    @Test
    void riceShopHasTwoMealsAndTeaIsNotAStaple() {
        var dishes = DemoMenu.BY_STORE.get("黄焖鸡米饭").dishes();
        assertEquals("香菇黄焖鸡米饭", dishes.getFirst().name());
        assertEquals("香辣黄焖鸡米饭", dishes.getLast().name());
        assertEquals(41, dishes.get(0).price() + dishes.get(1).price() - 3);
        assertTrue(DemoMenu.BY_STORE.get("星巴克咖啡").dishes().stream().noneMatch(d -> d.section().equals("人气主食")));
        assertEquals(7, DemoMenu.BY_STORE.get("老王饺子馆").category());
    }
}
