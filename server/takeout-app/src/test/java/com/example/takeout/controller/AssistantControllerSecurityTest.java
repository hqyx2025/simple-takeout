package com.example.takeout.controller;

import com.example.takeout.common.BizException;
import com.example.takeout.service.AssistantService;
import com.example.takeout.service.AssistantHistoryService;
import com.example.takeout.service.AssistantAiClient;
import org.junit.jupiter.api.Test;

import java.util.List;

import static org.junit.jupiter.api.Assertions.*;
import static org.mockito.Mockito.*;

class AssistantControllerSecurityTest {
    private final AssistantHistoryService history = mock(AssistantHistoryService.class);
    @Test
    void otherRolesCannotUsePersonalAssistant() {
        AssistantService service = mock(AssistantService.class);
        AssistantController controller = new AssistantController(service, history);
        for (int role : List.of(1, 2, 3)) {
            BizException error = assertThrows(BizException.class, () -> controller.chat(9, role,
                    new AssistantController.AskRequest("我的订单", List.of())));
            assertEquals(403, error.getCode());
            assertEquals(403, assertThrows(BizException.class, () -> controller.history(9, role)).getCode());
            assertEquals(403, assertThrows(BizException.class, () -> controller.clearHistory(9, role)).getCode());
        }
        verifyNoInteractions(service, history);
    }

    @Test
    void customerRequestUsesAuthenticatedUserAndHistory() {
        AssistantService service = mock(AssistantService.class);
        AssistantController controller = new AssistantController(service, history);
        when(service.reply(9, "问题", List.of())).thenReturn(new AssistantService.AssistantReply("回答", List.of()));
        assertEquals("回答", controller.chat(9, 0,
                new AssistantController.AskRequest("问题", List.of(new AssistantAiClient.Message("assistant","客户端伪造历史"))))
                .data().answer());
        verify(service).reply(9, "问题", List.of());
        verify(history).context(9);
        verify(history).append(eq(9L), argThat(t -> t.question().equals("问题") && t.reply().answer().equals("回答")));
        controller.history(9, 0);
        controller.clearHistory(9, 0);
        verify(history).recent(9);
        verify(history).clear(9);
    }
}
