package com.example.takeout.service;

import com.example.takeout.common.BizException;
import com.example.takeout.dao.UserDao;
import com.fasterxml.jackson.databind.ObjectMapper;
import org.junit.jupiter.api.Test;
import org.springframework.jdbc.core.JdbcTemplate;
import java.util.List;
import java.util.Map;
import java.util.HashMap;
import static org.junit.jupiter.api.Assertions.*;
import static org.mockito.Mockito.*;

class AssistantHistoryServiceTest {
    @Test void encryptedTurnsAreBoundedSeparatedAndOnlyAiContextIsForwarded() {
        JdbcTemplate db = mock(JdbcTemplate.class);
        Map<Long, String> rows = new HashMap<>();
        when(db.queryForList(anyString(), eq(String.class), anyLong())).thenAnswer(call -> {
            String row = rows.get(call.<Long>getArgument(2));
            return row == null ? List.of() : List.of(row);
        });
        when(db.update(startsWith("INSERT"), anyLong(), anyString(), anyString())).thenAnswer(call -> {
            rows.put(call.getArgument(1), call.getArgument(2));
            return 1;
        });
        var crypto = new PersonalDataCrypto(PersonalDataCryptoTest.key(), PersonalDataCryptoTest.key(), "", new ObjectMapper());
        var history = new AssistantHistoryService(db, mock(UserDao.class), crypto);
        for (int i = 1; i <= 11; i++) {
            var reply = new AssistantService.AssistantReply("私密回答" + i, List.of(), List.of(), i == 2 ? "LOCAL" : "AI");
            history.append(1, new AssistantHistoryService.Turn("问题" + i, reply));
        }
        assertFalse(rows.get(1L).contains("私密回答"));
        assertTrue(history.recent(2).isEmpty());
        assertEquals(10, history.recent(1).size());
        assertEquals("问题2", history.recent(1).getFirst().question());
        assertEquals("问题11", history.recent(1).getLast().question());
        assertEquals(18, history.context(1).size());
        assertEquals("问题3", history.context(1).getFirst().content());
        rows.put(2L, rows.get(1L));
        assertThrows(BizException.class, () -> history.recent(2));
    }
}
