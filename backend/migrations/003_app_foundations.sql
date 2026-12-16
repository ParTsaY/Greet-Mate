ALTER TABLE accounts ADD COLUMN email_verified_at INTEGER;
ALTER TABLE profiles ADD COLUMN visible INTEGER NOT NULL DEFAULT 1 CHECK (visible IN (0, 1));

CREATE TABLE account_codes (
    user_id INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    purpose TEXT NOT NULL CHECK (purpose IN ('VERIFY_EMAIL', 'RESET_PASSWORD')),
    code_hash TEXT NOT NULL UNIQUE,
    created_at INTEGER NOT NULL,
    expires_at INTEGER NOT NULL,
    PRIMARY KEY (user_id, purpose)
);

CREATE TABLE search_preferences (
    user_id INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    mode TEXT NOT NULL CHECK (mode IN ('NORMAL', 'BLIND')),
    city TEXT,
    min_age INTEGER NOT NULL CHECK (min_age BETWEEN 18 AND 99),
    max_age INTEGER NOT NULL CHECK (max_age BETWEEN min_age AND 99),
    tags TEXT NOT NULL,
    PRIMARY KEY (user_id, mode)
);

CREATE TABLE chat_reads (
    user_id INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    chat_id INTEGER NOT NULL REFERENCES chats(id) ON DELETE CASCADE,
    last_message_id INTEGER NOT NULL CHECK (last_message_id > 0),
    PRIMARY KEY (user_id, chat_id)
);

CREATE TABLE notifications (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    user_id INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    chat_id INTEGER NOT NULL REFERENCES chats(id) ON DELETE CASCADE,
    kind TEXT NOT NULL CHECK (kind IN ('MATCH', 'MESSAGE')),
    message_id INTEGER REFERENCES messages(id) ON DELETE CASCADE,
    created_at INTEGER NOT NULL,
    read_at INTEGER,
    CHECK ((kind = 'MESSAGE') = (message_id IS NOT NULL))
);
CREATE INDEX notifications_inbox ON notifications(user_id, read_at, id);

CREATE TABLE message_reports (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    reporter_id INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    message_id INTEGER NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
    reason TEXT NOT NULL CHECK (reason IN ('HARASSMENT', 'SPAM', 'UNSAFE', 'OTHER')),
    comment TEXT NOT NULL DEFAULT '',
    status TEXT NOT NULL DEFAULT 'OPEN' CHECK (status IN ('OPEN', 'RESOLVED', 'DISMISSED')),
    created_at INTEGER NOT NULL,
    reviewed_at INTEGER,
    reviewer_id INTEGER REFERENCES accounts(id) ON DELETE SET NULL,
    UNIQUE (reporter_id, message_id)
);
CREATE INDEX message_reports_queue ON message_reports(status, id);

-- Existing chat history starts as read. New messages advance only the sender's own state.
INSERT INTO chat_reads(user_id, chat_id, last_message_id)
    SELECT c.low_user, c.id, MAX(m.id) FROM chats c JOIN messages m ON m.chat_id=c.id GROUP BY c.id
    UNION ALL
    SELECT c.high_user, c.id, MAX(m.id) FROM chats c JOIN messages m ON m.chat_id=c.id GROUP BY c.id;
