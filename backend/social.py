from . import domain as d


def chat_cards(db, actor, chat_id=None):
    viewer = d.profile(db, actor)
    rows = db.execute(
        """SELECT c.id, c.mode, c.closed_at, p.*, last.text, last.sent_at,
                  pair_blocked(%(actor)s, p.user_id) AS blocked,
                  (SELECT count(*) FROM messages m
                   WHERE m.chat_id=c.id AND m.sender_id<>%(actor)s
                     AND m.id>coalesce(r.last_message_id,0)) AS unread_count
           FROM chats c
           JOIN profile_details p ON p.user_id=CASE WHEN c.low_user=%(actor)s
                                                     THEN c.high_user ELSE c.low_user END
           LEFT JOIN chat_reads r ON r.user_id=%(actor)s AND r.chat_id=c.id
           LEFT JOIN LATERAL (
               SELECT id, text, sent_at FROM messages WHERE chat_id=c.id ORDER BY id DESC LIMIT 1
           ) last ON true
           WHERE %(actor)s IN (c.low_user,c.high_user)
             AND (%(chat)s::bigint IS NULL OR c.id=%(chat)s)
           ORDER BY last.id DESC NULLS LAST, c.id DESC""",
        {"actor": actor, "chat": chat_id},
    ).fetchall()
    items = []
    for row in rows:
        if row["blocked"]:
            partner = {"id": str(row["user_id"]), "name": "Контакт заблокирован"}
        else:
            partner = d.card(row, row["mode"], viewer)
        items.append({
            "id": str(row["id"]), "mode": row["mode"], "closed": row["closed_at"] is not None,
            "partner": partner, "last_message": row["text"], "unread_count": row["unread_count"],
            "last_message_at": d.iso(row["sent_at"]) if row["sent_at"] is not None else None,
        })
    return items


def read_chat(db, actor, chat_id, message_id):
    if message_id is not None:
        if not db.execute("SELECT 1 FROM messages WHERE id=%s AND chat_id=%s", (message_id, chat_id)).fetchone():
            d.error(404, "MESSAGE_NOT_FOUND", "Сообщение не найдено.")
        db.execute(
            """INSERT INTO chat_reads VALUES (%s,%s,%s)
               ON CONFLICT(user_id,chat_id) DO UPDATE
               SET last_message_id=GREATEST(chat_reads.last_message_id, excluded.last_message_id)""",
            (actor, chat_id, message_id),
        )
    db.execute(
        """UPDATE notifications SET read_at=%s WHERE user_id=%s AND chat_id=%s AND read_at IS NULL
           AND (kind='MATCH' OR message_id<=%s)""",
        (d.now(), actor, chat_id, message_id),
    )


def inbox(db, actor, since=None):
    count = db.execute(
        "SELECT COUNT(*) AS total FROM notifications WHERE user_id=%s AND read_at IS NULL", (actor,),
    ).fetchone()["total"]
    latest = db.execute("SELECT MAX(id) AS latest FROM notifications WHERE user_id=%s", (actor,)).fetchone()["latest"]
    if since is None:
        rows = db.execute(
            "SELECT * FROM notifications WHERE user_id=%s ORDER BY id DESC LIMIT 50", (actor,),
        ).fetchall()
    else:
        rows = db.execute(
            "SELECT * FROM notifications WHERE user_id=%s AND id>%s ORDER BY id LIMIT 50", (actor, since),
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
           WHERE m.id=%s AND %s IN (c.low_user,c.high_user) AND m.sender_id<>%s""",
        (message_id, actor, actor),
    ).fetchone()
    if row is None:
        d.error(404, "MESSAGE_NOT_FOUND", "Сообщение не найдено.")
    db.execute(
        """INSERT INTO message_reports(reporter_id,message_id,reason,comment,created_at) VALUES (%s,%s,%s,%s,%s)
           ON CONFLICT(reporter_id,message_id) DO NOTHING""",
        (actor, message_id, reason, comment.strip(), d.now()),
    )
    report = db.execute(
        "SELECT id,status FROM message_reports WHERE reporter_id=%s AND message_id=%s", (actor, message_id),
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
        """UPDATE message_reports SET status=%s,reviewer_id=%s,reviewed_at=%s
           WHERE id=%s AND status='OPEN' RETURNING id""",
        (status, actor, d.now(), report_id),
    ).fetchone():
        d.error(409, "REPORT_NOT_OPEN", "Жалоба уже разобрана или недоступна.")
    return {"id": str(report_id), "status": status}
