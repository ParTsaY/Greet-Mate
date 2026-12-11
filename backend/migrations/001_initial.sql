CREATE TABLE accounts (
    id INTEGER PRIMARY KEY,
    email TEXT UNIQUE,
    password_hash TEXT,
    birth_date TEXT NOT NULL,
    consent_version TEXT NOT NULL,
    consent_at INTEGER NOT NULL,
    is_demo INTEGER NOT NULL DEFAULT 0 CHECK (is_demo IN (0, 1))
);

CREATE TABLE profiles (
    user_id INTEGER PRIMARY KEY REFERENCES accounts(id) ON DELETE CASCADE,
    name TEXT NOT NULL DEFAULT '',
    city TEXT NOT NULL DEFAULT '',
    goal TEXT NOT NULL DEFAULT 'COMMUNICATION'
        CHECK (goal IN ('COMMUNICATION', 'JOINT_LEISURE', 'ROMANTIC')),
    bio TEXT NOT NULL DEFAULT '',
    interests TEXT NOT NULL DEFAULT '[]',
    avatar TEXT NOT NULL DEFAULT 'iris',
    version INTEGER NOT NULL DEFAULT 1
);
CREATE INDEX profiles_discovery ON profiles(city, goal);

CREATE TABLE sessions (
    token_hash TEXT PRIMARY KEY,
    user_id INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    expires_at INTEGER NOT NULL
);

CREATE TABLE photos (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    owner_id INTEGER NOT NULL UNIQUE REFERENCES accounts(id) ON DELETE CASCADE,
    image BLOB NOT NULL
);

CREATE TABLE reactions (
    actor INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    target INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    mode TEXT NOT NULL CHECK (mode IN ('NORMAL', 'BLIND')),
    action TEXT NOT NULL CHECK (action IN ('LIKE', 'PASS')),
    updated_at INTEGER NOT NULL,
    PRIMARY KEY (actor, target, mode),
    CHECK (actor <> target)
);

CREATE TABLE chats (
    id INTEGER PRIMARY KEY,
    low_user INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    high_user INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    mode TEXT NOT NULL CHECK (mode IN ('NORMAL', 'BLIND')),
    closed_at INTEGER,
    UNIQUE (low_user, high_user, mode),
    CHECK (low_user < high_user)
);

CREATE TABLE blind_pair_guards (
    low_user INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    high_user INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    expires_at INTEGER NOT NULL,
    PRIMARY KEY (low_user, high_user),
    CHECK (low_user < high_user)
);

CREATE TABLE messages (
    id INTEGER PRIMARY KEY,
    chat_id INTEGER NOT NULL REFERENCES chats(id) ON DELETE CASCADE,
    sender_id INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    client_message_id TEXT NOT NULL,
    text TEXT NOT NULL,
    sent_at INTEGER NOT NULL,
    UNIQUE (sender_id, client_message_id)
);
CREATE INDEX messages_history ON messages(chat_id, id DESC);

CREATE TABLE blocks (
    actor INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    target INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    created_at INTEGER NOT NULL,
    PRIMARY KEY (actor, target),
    CHECK (actor <> target)
);

CREATE TABLE photo_requests (
    id INTEGER PRIMARY KEY,
    chat_id INTEGER NOT NULL REFERENCES chats(id) ON DELETE CASCADE,
    requester INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    owner INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    photo_id INTEGER NOT NULL,
    status TEXT NOT NULL CHECK (status IN ('PENDING', 'APPROVED', 'REJECTED', 'REVOKED')),
    created_at INTEGER NOT NULL,
    resolved_at INTEGER,
    CHECK (requester <> owner)
);
CREATE UNIQUE INDEX photo_request_open ON photo_requests(chat_id, requester, photo_id)
    WHERE status IN ('PENDING', 'APPROVED');
