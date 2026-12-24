package com.example.takeout.service;

import com.example.takeout.dao.UserDao;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.util.ArrayList;
import java.util.List;

/** 每个用户只保存最近十轮。只将大模型的问答对作为后续模型上下文。 */
@Service
public class AssistantHistoryService {
    public static final int LIMIT = 10;
    private final JdbcTemplate jdbc;
    private final UserDao users;
    private final PersonalDataCrypto crypto;

    public AssistantHistoryService(JdbcTemplate jdbc, UserDao users, PersonalDataCrypto crypto) {
        this.jdbc = jdbc;
        this.users = users;
        this.crypto = crypto;
    }

    public record Turn(String question, AssistantService.AssistantReply reply) {}

    public List<Turn> recent(long userId) {
        var rows = jdbc.queryForList("SELECT turns_encrypted FROM assistant_history WHERE user_id=?",
                String.class, userId);
        if (rows.isEmpty()) return List.of();
        return List.of(crypto.decryptJson(rows.getFirst(), "assistant.history:" + userId, Turn[].class));
    }

    public List<AssistantAiClient.Message> context(long userId) {
        var messages = new ArrayList<AssistantAiClient.Message>();
        for (Turn turn : recent(userId)) {
            if (!"AI".equals(turn.reply().source())) continue;
            messages.add(new AssistantAiClient.Message("user", turn.question()));
            messages.add(new AssistantAiClient.Message("assistant", turn.reply().answer()));
        }
        return messages;
    }

    @Transactional
    public void append(long userId, Turn turn) {
        // 模型调用已经结束，只在短事务内串行更新同一用户的历史，与账号注销共用锁。
        users.lockActiveCustomerLifecycle(userId);
        var turns = new ArrayList<>(recent(userId));
        turns.add(turn);
        while (turns.size() > LIMIT) turns.removeFirst();
        String encrypted = crypto.encryptJson(turns, "assistant.history:" + userId);
        jdbc.update("INSERT INTO assistant_history(user_id, turns_encrypted) VALUES (?, ?) "
                + "ON DUPLICATE KEY UPDATE turns_encrypted=?", userId, encrypted, encrypted);
    }

    @Transactional
    public void clear(long userId) {
        users.lockActiveCustomerLifecycle(userId);
        jdbc.update("DELETE FROM assistant_history WHERE user_id=?", userId);
    }
}
