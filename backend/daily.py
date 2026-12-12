import json

from . import domain as d


def invalidate_profile(db, user_id):
    db.execute(
        """UPDATE daily_recommendations SET unavailable=1
           WHERE expires_at>? AND unavailable=0 AND (viewer_id=? OR target_id=?)""",
        (d.now(), user_id, user_id),
    )


def available_profile(db, offer, viewer):
    if offer["unavailable"]:
        return None
    target = d.profile(db, offer["target_id"])
    if d.can_discover(db, viewer, target, offer["mode"]):
        snapshot = json.loads(offer["filter_snapshot"])
        if d.compatible(viewer, target, snapshot["city"]) and viewer["goal"] == snapshot["goal"]:
            return target
    db.execute("UPDATE daily_recommendations SET unavailable=1 WHERE id=?", (offer["id"],))
    return None


def recommendation(db, actor, mode, min_age, max_age, tags, city=None):
    timestamp = d.now()
    viewer = d.profile(db, actor)
    offer = db.execute(
        """SELECT * FROM daily_recommendations WHERE viewer_id=? AND expires_at>?
           ORDER BY issued_at DESC LIMIT 1""",
        (actor, timestamp),
    ).fetchone()
    if offer is None:
        cards = d.ranked_cards(db, viewer, mode, min_age, max_age, tags, city)
        if not cards:
            return {"server_now": d.iso(timestamp), "recommendation": None}
        snapshot = json.dumps({
            "city": city or viewer["city"], "goal": viewer["goal"],
            "min_age": min_age, "max_age": max_age, "tags": tags,
        }, ensure_ascii=False)
        offer = db.execute(
            """INSERT INTO daily_recommendations
               (viewer_id,target_id,mode,filter_snapshot,issued_at,expires_at)
               VALUES (?,?,?,?,?,?) RETURNING *""",
            (actor, int(cards[0]["id"]), mode, snapshot, timestamp, timestamp + d.DAY),
        ).fetchone()
        profile_card = cards[0]
    else:
        target = available_profile(db, offer, viewer)
        profile_card = d.card(target, offer["mode"], viewer) if target else None

    status = "UNAVAILABLE" if profile_card is None else ("RESPONDED" if offer["response"] else "ACTIVE")
    chat_id = None
    if status == "RESPONDED" and offer["response"] == "LIKE":
        low, high = d.ordered_pair(actor, offer["target_id"])
        chat = db.execute(
            "SELECT id FROM chats WHERE low_user=? AND high_user=? AND mode=? AND closed_at IS NULL",
            (low, high, offer["mode"]),
        ).fetchone()
        chat_id = str(chat["id"]) if chat else None
    return {
        "server_now": d.iso(timestamp),
        "recommendation": {
            "id": str(offer["id"]),
            "mode": offer["mode"],
            "issued_at": d.iso(offer["issued_at"]),
            "expires_at": d.iso(offer["expires_at"]),
            "status": status,
            "profile": profile_card,
            "response": offer["response"],
            "chat_id": chat_id,
            "responded_at": d.iso(offer["responded_at"]) if offer["responded_at"] is not None else None,
        },
    }


def respond(db, actor, offer_id, action):
    timestamp = d.now()
    offer = db.execute(
        "SELECT * FROM daily_recommendations WHERE id=? AND viewer_id=?",
        (offer_id, actor),
    ).fetchone()
    if offer is None:
        d.error(404, "DAILY_NOT_FOUND", "Анкета дня не найдена.")
    if timestamp >= offer["expires_at"]:
        d.error(409, "DAILY_EXPIRED", "Срок анкеты дня истёк.")
    if available_profile(db, offer, d.profile(db, actor)) is None:
        return None

    if offer["response"] is not None:
        if offer["response"] != action:
            d.error(409, "ALREADY_RESPONDED", "Вы уже ответили на анкету дня.")
        chat_id = offer["response_chat_id"]
    else:
        chat_id = d.apply_reaction(
            db, actor, offer["target_id"], offer["mode"], action, timestamp, source="DAILY",
        )
        db.execute(
            """UPDATE daily_recommendations SET response=?, responded_at=?, response_chat_id=?
               WHERE id=?""",
            (action, timestamp, chat_id, offer_id),
        )
    return {**d.reaction_result(chat_id), "action_type": action, "source": "DAILY"}
