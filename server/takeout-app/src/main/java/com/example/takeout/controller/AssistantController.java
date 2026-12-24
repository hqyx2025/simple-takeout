package com.example.takeout.controller;

import com.example.takeout.common.ApiResponse;
import com.example.takeout.common.BizException;
import com.example.takeout.service.AssistantAiClient;
import com.example.takeout.service.AssistantHistoryService;
import com.example.takeout.service.AssistantService;
import org.springframework.web.bind.annotation.DeleteMapping;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestAttribute;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;

import java.util.List;

/**
 * 用户端助手接口；身份由认证拦截器提供，不接受客户端指定用户。
 * 与其他业务接口口径一致：需要登录，用户身份从 JWT 解析出的 userId 取。
 */
@RestController
@RequestMapping("/api/assistant")
public class AssistantController {

    private final AssistantService assistantService;
    private final AssistantHistoryService history;

    public AssistantController(AssistantService assistantService, AssistantHistoryService history) {
        this.assistantService = assistantService;
        this.history = history;
    }

    public record AskRequest(String question, List<AssistantAiClient.Message> history) {
    }

    @PostMapping("/chat")
    public ApiResponse<AssistantService.AssistantReply> chat(@RequestAttribute("userId") long userId,
                                                             @RequestAttribute("role") int role,
                                                             @RequestBody AskRequest req) {
        requireCustomer(role);
        String question = req == null || req.question() == null ? "" : req.question().trim();
        // 旧客户端仍会附带历史。验证请求上限，上下文仅取当前账号已经保存的对话。
        AssistantAiClient.validateInput(question, req == null ? null : req.history());
        var reply = assistantService.reply(userId, question, history.context(userId));
        if (!question.isBlank()) {
            history.append(userId, new AssistantHistoryService.Turn(question, reply));
        }
        return ApiResponse.ok(reply);
    }

    @GetMapping("/history")
    public ApiResponse<List<AssistantHistoryService.Turn>> history(@RequestAttribute("userId") long userId,
                                                                    @RequestAttribute("role") int role) {
        requireCustomer(role);
        return ApiResponse.ok(history.recent(userId));
    }

    @DeleteMapping("/history")
    public ApiResponse<String> clearHistory(@RequestAttribute("userId") long userId,
                                             @RequestAttribute("role") int role) {
        requireCustomer(role);
        history.clear(userId);
        return ApiResponse.ok("已清空对话");
    }

    private static void requireCustomer(int role) {
        if (role != 0) throw new BizException(403, "仅用户身份可使用个人助手");
    }
}
