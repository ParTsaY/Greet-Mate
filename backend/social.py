from . import domain as d


def unread_messages(db, actor, chat_id):
    return db.execute(
        """SELECT COUNT(*) FROM messages WHERE chat_id=? AND sender_id<>?
           AND id>COALESCE((SELECT last_message_id FROM chat_reads WHERE user_id=? AND chat_id=?), 0)""",
        (chat_id, actor, actor, chat_id),
    ).fetchone()[0]


def read_chat(db, actor, chat_id, message_id):
    if message_id is not None:
        if not db.execute("SELECT 1 FROM messages WHERE id=? AND chat_id=?", (message_id, chat_id)).fetchone():
            d.error(404, "MESSAGE_NOT_FOUND", "Сообщение не найдено.")
        db.execute(
            """INSERT INTO chat_reads VALUES (?,?,?)
               ON CONFLICT(user_id,chat_id) DO UPDATE SET last_message_id=MAX(last_message_id, excluded.last_message_id)""",
            (actor, chat_id, message_id),
        )
    db.execute(
        """UPDATE notifications SET read_at=? WHERE user_id=? AND chat_id=? AND read_at IS NULL
           AND (kind='MATCH' OR message_id<=?)""",
        (d.now(), actor, chat_id, message_id),
    )


def inbox(db, actor, since=None):
    count = db.execute(
        "SELECT COUNT(*) FROM notifications WHERE user_id=? AND read_at IS NULL", (actor,),
    ).fetchone()[0]
    latest = db.execute("SELECT MAX(id) FROM notifications WHERE user_id=?", (actor,)).fetchone()[0]
    if since is None:
        rows = db.execute(
            "SELECT * FROM notifications WHERE user_id=? ORDER BY id DESC LIMIT 50", (actor,),
        ).fetchall()
    else:
        rows = db.execute(
            "SELECT * FROM notifications WHERE user_id=? AND id>? ORDER BY id LIMIT 50", (actor, since),
        ).fetchall()
    return {
        "unread_count": count,
        "cursor": str(rows[-1]["id"] if since is not None and rows else latest or 0),
        "items": [
            {"id": str(row["id"]), "chat_id": str(row["chat_id"]), "kind": row["kind"],
             "created_at": d.iso(row["created_at"]), "read": row["read_at"] is not None}
            for row in rows
        ],
    }


def report_message(db, actor, message_id, reason, comment):
    row = db.execute(
        """SELECT m.sender_id FROM messages m JOIN chats c ON c.id=m.chat_id
           WHERE m.id=? AND ? IN (c.low_user,c.high_user) AND m.sender_id<>?""",
        (message_id, actor, actor),
    ).fetchone()
    if row is None:
        d.error(404, "MESSAGE_NOT_FOUND", "Сообщение не найдено.")
    db.execute(
        """INSERT INTO message_reports(reporter_id,message_id,reason,comment,created_at) VALUES (?,?,?,?,?)
           ON CONFLICT(reporter_id,message_id) DO NOTHING""",
        (actor, message_id, reason, comment.strip(), d.now()),
    )
    report = db.execute(
        "SELECT id,status FROM message_reports WHERE reporter_id=? AND message_id=?", (actor, message_id),
    ).fetchone()
    return {"id": str(report["id"]), "status": report["status"]}


def moderation_queue(db):
    rows = db.execute(
        """SELECT r.id,r.status,r.reason,r.comment,r.created_at,m.text,
                  reporter.name AS reporter_name,author.name AS author_name
           FROM message_reports r JOIN messages m ON m.id=r.message_id
           JOIN profiles reporter ON reporter.user_id=r.reporter_id
           JOIN profiles author ON author.user_id=m.sender_id
           WHERE r.status='OPEN' ORDER BY r.id LIMIT 50""",
    ).fetchall()
    return {"items": [{**dict(row), "id": str(row["id"]), "created_at": d.iso(row["created_at"])}
                      for row in rows]}


def review_report(db, actor, report_id, status):
    if not db.execute(
        """UPDATE message_reports SET status=?,reviewer_id=?,reviewed_at=?
           WHERE id=? AND status='OPEN' RETURNING id""",
        (status, actor, d.now(), report_id),
    ).fetchone():
        d.error(409, "REPORT_NOT_OPEN", "Жалоба уже разобрана или недоступна.")
    return {"id": str(report_id), "status": status}
