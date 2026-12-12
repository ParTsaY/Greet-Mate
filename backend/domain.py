import hashlib
import json
import secrets
from datetime import UTC, date, datetime
from pathlib import Path
from time import time
from zoneinfo import ZoneInfo

from fastapi import HTTPException

MOSCOW = ZoneInfo("Europe/Moscow")
DAY = 86400
CONSENT_VERSION = "prototype-1"
GOALS = {
    "COMMUNICATION": "Общение",
    "JOINT_LEISURE": "Совместный досуг",
    "ROMANTIC": "Романтические знакомства",
}
CITIES = ("Петрозаводск", "Кондопога", "Сортавала", "Медвежьегорск", "Костомукша")
TAGS = (
    "Кино", "Музыка", "Путешествия", "Книги", "Кофе", "Фотография",
    "Походы", "Готовка", "Настолки", "Дизайн", "Спорт", "Концерты",
    "Видеоигры", "Рисование", "Велосипед", "Прогулки", "Собаки", "Театр",
)
AVATARS = ("iris", "peach", "mint", "night")
DEMO_PEOPLE = (
    ("Лера", 22, "iris", ("Кино", "Кофе", "Дизайн", "Музыка"),
     "Собираю плейлисты под настроение и знаю, где в Петрозаводске самый вкусный фильтр. Ищу компанию на кино и долгие прогулки."),
    ("Миша", 23, "mint", ("Настолки", "Походы", "Кофе", "Книги"),
     "В субботу могу уехать в лес, а в воскресенье собрать друзей на настолки. Всегда рад новым маршрутам вокруг города."),
    ("Аня", 21, "peach", ("Фотография", "Кино", "Концерты", "Дизайн"),
     "Учусь и снимаю на плёнку. Люблю небольшие концерты, вечерние прогулки и фильмы, которые хочется обсудить после титров."),
    ("Саша", 24, "night", ("Музыка", "Готовка", "Велосипед", "Кино"),
     "По будням учусь, по вечерам ищу новые альбомы. Могу часами обсуждать фильмы и готовлю отличную пасту."),
)
DEMO_PHOTOS = Path(__file__).parent / "demo_photos"


def now():
    return int(time())


def today():
    return datetime.now(MOSCOW).date()


def years(birth, at=None):
    if isinstance(birth, str):
        birth = date.fromisoformat(birth)
    at = at or today()
    return at.year - birth.year - ((at.month, at.day) < (birth.month, birth.day))


def iso(timestamp):
    return datetime.fromtimestamp(timestamp, UTC).isoformat().replace("+00:00", "Z")


def error(status, code, message):
    raise HTTPException(status, {"code": code, "message": message})


def digest(token):
    return hashlib.sha256(token.encode()).hexdigest()


def session(db, user_id):
    token = secrets.token_urlsafe(32)
    db.execute(
        "INSERT INTO sessions VALUES (?, ?, ?)", (digest(token), user_id, now() + DAY)
    )
    return {"access_token": token, "expires_in": DAY}


def profile(db, user_id):
    return db.execute(
        """SELECT p.*, a.birth_date, a.email, a.is_demo, f.id AS photo_id
           FROM profiles p JOIN accounts a ON a.id = p.user_id
           LEFT JOIN photos f ON f.owner_id = a.id WHERE p.user_id = ?""",
        (user_id,),
    ).fetchone()


def published(p):
    return bool(
        p and years(p["birth_date"]) >= 18 and len(p["name"]) >= 2
        and p["city"] in CITIES and len(p["bio"]) >= 20
        and len(json.loads(p["interests"])) >= 3
    )


def get_chat(db, actor, chat_id):
    row = db.execute(
        "SELECT * FROM chats WHERE id = ? AND ? IN (low_user, high_user)",
        (chat_id, actor),
    ).fetchone()
    if not row:
        error(404, "CHAT_NOT_FOUND", "Чат не найден.")
    target = row["high_user"] if row["low_user"] == actor else row["low_user"]
    return row, target


def ordered_pair(actor, target):
    return tuple(sorted((actor, target)))


def blocked(db, actor, target):
    return db.execute(
        """SELECT 1 FROM blocks WHERE (actor = ? AND target = ?) OR
           (actor = ? AND target = ?)""", (actor, target, target, actor)
    ).fetchone() is not None


def guard(db, actor, target):
    low, high = ordered_pair(actor, target)
    existing = db.execute(
        """SELECT mode, closed_at FROM chats WHERE low_user = ? AND high_user = ?""",
        (low, high),
    ).fetchall()
    if any(chat["mode"] == "NORMAL" for chat in existing):
        return False
    if any(chat["mode"] == "BLIND" and chat["closed_at"] is None for chat in existing):
        return True
    return db.execute(
        "SELECT 1 FROM blind_pair_guards WHERE low_user=? AND high_user=? AND expires_at>?",
        (low, high, now()),
    ).fetchone() is not None


def can_discover(db, viewer, candidate, mode):
    return bool(
        published(viewer) and published(candidate) and viewer["user_id"] != candidate["user_id"]
        and same_audience(viewer, candidate)
        and not blocked(db, viewer["user_id"], candidate["user_id"])
        and (mode != "NORMAL" or not guard(db, viewer["user_id"], candidate["user_id"]))
    )


def compatible(viewer, other):
    return viewer["city"] == other["city"] and viewer["goal"] == other["goal"]


def ranked_cards(db, viewer, mode, min_age, max_age, tag):
    if not published(viewer):
        error(403, "PROFILE_REQUIRED", "Заполните анкету, чтобы увидеть рекомендации.")
    actor = viewer["user_id"]
    ids = db.execute(
        """SELECT p.user_id FROM profiles p JOIN accounts a ON p.user_id = a.id
           WHERE p.city=? AND p.goal=? AND p.user_id<>? AND a.is_demo=?
             AND NOT EXISTS (SELECT 1 FROM reactions r WHERE r.actor=? AND r.target=p.user_id
                   AND r.mode=? AND (r.action='LIKE' OR r.updated_at>?))
             AND NOT EXISTS (SELECT 1 FROM chats c WHERE c.mode=? AND
                   ((c.low_user=? AND c.high_user=p.user_id) OR
                    (c.high_user=? AND c.low_user=p.user_id)))""",
        (viewer["city"], viewer["goal"], actor, viewer["is_demo"], actor, mode,
         now() - 30 * DAY, mode, actor, actor),
    ).fetchall()
    cards = []
    for row in ids:
        candidate = profile(db, row["user_id"])
        if can_discover(db, viewer, candidate, mode):
            item = card(candidate, mode, viewer)
            if min_age <= item["age"] <= max_age and (not tag or tag in item["interests"]):
                cards.append(item)
    day = today().isoformat()
    cards.sort(key=lambda item: (-len(item["common_interests"]), digest(f'{actor}:{item["id"]}:{day}')))
    return cards


def reaction_result(chat_id):
    result_id = str(chat_id) if chat_id is not None else None
    return {"is_match": result_id is not None, "match_id": result_id, "chat_id": result_id}


def apply_reaction(db, actor, target, mode, action, timestamp, *, source):
    low, high = ordered_pair(actor, target)
    changed = db.execute(
        """INSERT INTO reactions(actor,target,mode,action,updated_at,source) VALUES (?,?,?,?,?,?)
           ON CONFLICT(actor,target,mode) DO UPDATE SET action=excluded.action,
               updated_at=excluded.updated_at, source=excluded.source
           WHERE reactions.action<>excluded.action OR
                 (excluded.source='DAILY' AND reactions.source<>'DAILY') OR
                 (reactions.action='PASS' AND reactions.updated_at <= ?)""",
        (actor, target, mode, action, timestamp, source, timestamp - 30 * DAY),
    ).rowcount
    if changed and mode == "BLIND" and action == "LIKE":
        db.execute(
            """INSERT INTO blind_pair_guards VALUES (?, ?, ?)
               ON CONFLICT(low_user,high_user) DO UPDATE SET expires_at=excluded.expires_at""",
            (low, high, timestamp + 30 * DAY),
        )
    if action != "LIKE":
        return None

    mutual = db.execute(
        "SELECT 1 FROM reactions WHERE actor=? AND target=? AND mode=? AND action='LIKE'",
        (target, actor, mode),
    ).fetchone()
    if mutual:
        db.execute(
            """INSERT INTO chats(low_user,high_user,mode) VALUES (?,?,?)
               ON CONFLICT(low_user,high_user,mode) DO NOTHING""",
            (low, high, mode),
        )
    chat = db.execute(
        "SELECT id FROM chats WHERE low_user=? AND high_user=? AND mode=? AND closed_at IS NULL",
        (low, high, mode),
    ).fetchone()
    return chat["id"] if chat else None


def card(p, mode, viewer=None):
    interests = json.loads(p["interests"])
    common = set(json.loads(viewer["interests"])) if viewer is not None else set()
    data = {
        "id": str(p["user_id"]),
        "name": p["name"],
        "age": years(p["birth_date"]),
        "city": p["city"],
        "goal": p["goal"],
        "bio": p["bio"],
        "interests": interests,
        "common_interests": [tag for tag in interests if tag in common],
    }
    if mode == "NORMAL":
        data.update(avatar=p["avatar"], photo_id=str(p["photo_id"]) if p["photo_id"] else None)
    return data


def self_card(p):
    data = card(p, "NORMAL")
    incomplete = []
    if len(p["name"]) < 2:
        incomplete.append("name")
    if p["city"] not in CITIES:
        incomplete.append("city")
    if len(p["bio"]) < 20:
        incomplete.append("bio")
    if len(data["interests"]) < 3:
        incomplete.append("interests")
    data.update(
        birth_date=p["birth_date"],
        status="ACTIVE" if published(p) else "ONBOARDING",
        email=p["email"],
        demo=bool(p["is_demo"]),
        completion=40 + 10 * ("name" not in incomplete) + 10 * ("city" not in incomplete)
        + 15 * ("bio" not in incomplete) + 15 * ("interests" not in incomplete),
        completion_tasks=incomplete,
    )
    return data


def create_account(db, birth, email, password_hash, demo=False):
    user_id = db.execute(
        """INSERT INTO accounts(email, password_hash, birth_date, consent_version, consent_at, is_demo)
           VALUES (?, ?, ?, ?, ?, ?)""",
        (email, password_hash, birth.isoformat(), CONSENT_VERSION, now(), int(demo)),
    ).lastrowid
    db.execute("INSERT INTO profiles(user_id) VALUES (?)", (user_id,))
    return user_id


def demo_session(db):
    # A browser session gets its own candidates. Other demos and real accounts are invisible to it.
    group = secrets.token_hex(12)
    anchor = today()

    def adult_birth(age):
        return date(anchor.year - age, 1, 1)

    viewer = create_account(db, adult_birth(22), f"{group}.viewer@demo.invalid", None, demo=True)
    db.execute(
        """UPDATE profiles SET name = 'Женя', city = ?, bio = ?, interests = ?,
           avatar = 'peach' WHERE user_id = ?""",
        (CITIES[0], "Люблю кино, дизайн и тёплые разговоры за чашкой кофе.",
         json.dumps(["Кино", "Кофе", "Дизайн", "Музыка"]), viewer),
    )
    for index, (name, age, avatar, interests, bio) in enumerate(DEMO_PEOPLE):
        candidate = create_account(db, adult_birth(age), f"{group}.{index}@demo.invalid", None, demo=True)
        db.execute(
            "UPDATE profiles SET name=?, city=?, bio=?, interests=?, avatar=? WHERE user_id=?",
            (name, CITIES[0], bio, json.dumps(interests), avatar, candidate),
        )
        photo_name = ("lera", "misha", "anya", "sasha")[index]
        db.execute(
            "INSERT INTO photos(owner_id,image) VALUES (?,?)",
            (candidate, (DEMO_PHOTOS / f"{photo_name}.jpg").read_bytes()),
        )
        db.executemany(
            "INSERT INTO reactions(actor,target,mode,action,updated_at) VALUES (?, ?, ?, 'LIKE', ?)",
            [(candidate, viewer, mode, now()) for mode in ("NORMAL", "BLIND")],
        )
    return session(db, viewer)


def same_audience(left, right):
    if left["is_demo"] != right["is_demo"]:
        return False
    return not left["is_demo"] or left["email"].split(".")[0] == right["email"].split(".")[0]
