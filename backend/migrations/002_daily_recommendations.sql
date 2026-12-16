ALTER TABLE reactions ADD COLUMN source TEXT NOT NULL DEFAULT 'FEED'
    CHECK (source IN ('FEED', 'DAILY'));

CREATE TABLE daily_recommendations (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    viewer_id INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    target_id INTEGER REFERENCES accounts(id) ON DELETE SET NULL,
    mode TEXT NOT NULL CHECK (mode IN ('NORMAL', 'BLIND')),
    filter_snapshot TEXT NOT NULL,
    issued_at INTEGER NOT NULL,
    expires_at INTEGER NOT NULL CHECK (expires_at = issued_at + 86400),
    unavailable INTEGER NOT NULL DEFAULT 0 CHECK (unavailable IN (0, 1)),
    response TEXT CHECK (response IN ('LIKE', 'PASS')),
    responded_at INTEGER,
    response_chat_id INTEGER REFERENCES chats(id) ON DELETE SET NULL,
    UNIQUE (viewer_id, issued_at),
    CHECK (viewer_id <> target_id),
    CHECK ((response IS NULL) = (responded_at IS NULL))
);

CREATE INDEX daily_recommendations_target ON daily_recommendations(target_id, expires_at);
