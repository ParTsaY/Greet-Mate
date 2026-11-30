import io
import json
import os
import re
import sqlite3
import unicodedata
from contextlib import asynccontextmanager
from datetime import date
from pathlib import Path
from typing import Annotated, Literal
from uuid import UUID

from argon2 import PasswordHasher
from argon2.exceptions import VerifyMismatchError
from fastapi import APIRouter, Depends, FastAPI, File, Header, Query, Request, Response, UploadFile
from fastapi.concurrency import run_in_threadpool
from fastapi.exceptions import RequestValidationError
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import JSONResponse
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from fastapi.staticfiles import StaticFiles
from PIL import Image, ImageOps, UnidentifiedImageError
from pydantic import BaseModel, ConfigDict, Field, field_validator

from . import domain as d
from .db import Database

Mode = Literal["NORMAL", "BLIND"]
Id = Annotated[int, Field(gt=0, lt=2**63)]
MAX_UPLOAD = 10 * 1024 * 1024
PASSWORDS = PasswordHasher()
DUMMY_PASSWORD = PASSWORDS.hash("unknown-user-demo-placeholder")
BEARER = HTTPBearer(auto_error=False)
api = APIRouter(prefix="/api/v1")


class Input(BaseModel):
    model_config = ConfigDict(extra="forbid")


class Credentials(Input):
    email: Annotated[str, Field(max_length=254)]
    password: Annotated[str, Field(min_length=12, max_length=128)]

    @field_validator("email")
    @classmethod
    def normalize_email(cls, value):
        email = value.strip().casefold()
        if not re.fullmatch(r"[^\s@]+@[^\s@]+\.[^\s@]+", email) or email.endswith(".invalid"):
            raise ValueError("Введите корректный email")
        return email


class Registration(Credentials):
    birth_date: date
    consent: Literal[True]
    rules_accepted: Literal[True]


class ProfileEdit(Input):
    name: Annotated[str, Field(max_length=50)]
    city: str
    goal: Literal["COMMUNICATION", "JOINT_LEISURE", "ROMANTIC"]
    bio: Annotated[str, Field(max_length=1000)]
    interests: Annotated[list[str], Field(max_length=15)]
    avatar: str

    @field_validator("name", "bio", mode="before")
    @classmethod
    def normalize_text(cls, value):
        return unicodedata.normalize("NFC", value.strip()) if isinstance(value, str) else value

    @field_validator("city", "avatar")
    @classmethod
    def check_catalogue(cls, value, info):
        choices = ("", *d.CITIES) if info.field_name == "city" else d.AVATARS
        if value not in choices:
            raise ValueError("Выберите значение из списка")
        return value

    @field_validator("interests")
    @classmethod
    def check_tags(cls, value):
        if len(set(value)) != len(value) or any(tag not in d.TAGS for tag in value):
            raise ValueError("Выберите уникальные интересы из списка")
        return value


class Reaction(Input):
    mode: Mode
    action_type: Literal["LIKE", "PASS"]


class Message(Input):
    client_message_id: UUID
    text: Annotated[str, Field(min_length=1, max_length=2000)]

    @field_validator("text")
    @classmethod
    def not_blank(cls, value):
        if not value.strip():
            raise ValueError("Введите сообщение")
        return value


class PhotoRequest(Input):
    owner_user_id: Id


class PhotoDecision(Input):
    status: Literal["APPROVED", "REJECTED", "REVOKED"]


def get_db(request: Request):
    return request.app.state.db


Db = Annotated[Database, Depends(get_db)]


def require_session(credentials: Annotated[HTTPAuthorizationCredentials | None, Depends(BEARER)], db: Db):
    if credentials:
        with db.transaction() as connection:
            token_hash = d.digest(credentials.credentials)
            row = connection.execute(
                "SELECT user_id FROM sessions WHERE token_hash=? AND expires_at>?",
                (token_hash, d.now()),
            ).fetchone()
            if row:
                return row["user_id"], token_hash
    d.error(401, "AUTH_REQUIRED", "Войдите в аккаунт.")


Session = Annotated[tuple[int, str], Depends(require_session)]


@api.get("/health")
def health(db: Db):
    with db.transaction() as connection:
        connection.execute("SELECT 1 FROM accounts LIMIT 1").fetchone()
    return {"status": "ok"}


@api.get("/catalog")
def catalog():
    return {"cities": d.CITIES, "goals": d.GOALS, "tags": d.TAGS, "avatars": d.AVATARS}


@api.post("/auth/register", status_code=201)
def register(form: Registration, db: Db):
    if not 18 <= d.years(form.birth_date) <= 99:
        d.error(422, "AGE_NOT_SUPPORTED", "В прототипе доступны знакомства с 18 до 99 лет.")
    password_hash = PASSWORDS.hash(form.password)
    with db.transaction(write=True) as connection:
        try:
            actor = d.create_account(connection, form.birth_date, form.email, password_hash)
        except sqlite3.IntegrityError:
            d.error(409, "EMAIL_IN_USE", "Аккаунт с этим email уже существует.")
        return d.session(connection, actor)


@api.post("/auth/login")
def login(form: Credentials, db: Db):
    with db.transaction() as connection:
        account = connection.execute(
            "SELECT id, password_hash FROM accounts WHERE email = ? AND is_demo = 0", (form.email,)
        ).fetchone()
    try:
        PASSWORDS.verify(account["password_hash"] if account else DUMMY_PASSWORD, form.password)
    except VerifyMismatchError:
        d.error(401, "INVALID_LOGIN", "Проверьте email и пароль.")
    if not account:
        d.error(401, "INVALID_LOGIN", "Проверьте email и пароль.")
    with db.transaction(write=True) as connection:
        return d.session(connection, account["id"])


@api.post("/auth/demo", status_code=201)
def demo(db: Db):
    with db.transaction(write=True) as connection:
        return d.demo_session(connection)


@api.post("/auth/logout", status_code=204)
def logout(auth: Session, db: Db):
    with db.transaction(write=True) as connection:
        connection.execute("DELETE FROM sessions WHERE token_hash = ?", (auth[1],))
    return Response(status_code=204)


@api.get("/users/me")
def me(auth: Session, db: Db, response: Response):
    with db.transaction() as connection:
        return current_profile(connection, auth[0], response)


@api.patch("/users/me")
def edit_profile(form: ProfileEdit, auth: Session, db: Db, response: Response,
                 if_match: Annotated[str | None, Header()] = None):
    if if_match is None:
        d.error(428, "VERSION_REQUIRED", "Сначала обновите анкету.")
    with db.transaction(write=True) as connection:
        user = d.profile(connection, auth[0])
        if if_match != f'"{user["version"]}"':
            d.error(412, "PROFILE_CHANGED", "Анкета изменилась. Обновите её и повторите.")
        connection.execute(
            """UPDATE profiles SET name=?, city=?, goal=?, bio=?, interests=?, avatar=?,
               version=version+1 WHERE user_id=?""",
            (form.name, form.city, form.goal, form.bio, json.dumps(form.interests), form.avatar, auth[0]),
        )
        return current_profile(connection, auth[0], response)


def current_profile(connection, actor, response):
    user = d.profile(connection, actor)
    response.headers["ETag"] = f'"{user["version"]}"'
    return d.self_card(user)


def compatible(viewer, other):
    return viewer["city"] == other["city"] and viewer["goal"] == other["goal"]


@api.get("/recommendations")
def recommendations(
    auth: Session, db: Db, mode: Mode = "NORMAL",
    min_age: Annotated[int, Query(ge=18, le=99)] = 18,
    max_age: Annotated[int, Query(ge=18, le=99)] = 99,
    tag: str | None = None,
):
    if min_age > max_age or (tag is not None and tag not in d.TAGS):
        d.error(422, "INVALID_FILTER", "Проверьте диапазон возраста и интерес.")
    with db.transaction() as connection:
        actor = auth[0]
        viewer = d.profile(connection, actor)
        if not d.published(viewer):
            d.error(403, "PROFILE_REQUIRED", "Заполните анкету, чтобы увидеть рекомендации.")
        ids = connection.execute(
            """SELECT p.user_id FROM profiles p JOIN accounts a ON p.user_id = a.id
               WHERE p.city=? AND p.goal=? AND p.user_id<>? AND a.is_demo=?
                 AND NOT EXISTS (SELECT 1 FROM reactions r WHERE r.actor=? AND r.target=p.user_id
                       AND r.mode=? AND (r.action='LIKE' OR r.updated_at>?))
                 AND NOT EXISTS (SELECT 1 FROM chats c WHERE c.mode=? AND
                       ((c.low_user=? AND c.high_user=p.user_id) OR
                        (c.high_user=? AND c.low_user=p.user_id)))""",
            (viewer["city"], viewer["goal"], actor, viewer["is_demo"], actor, mode,
             d.now() - 30 * d.DAY, mode, actor, actor),
        ).fetchall()
        cards = []
        for row in ids:
            candidate = d.profile(connection, row["user_id"])
            if d.can_discover(connection, viewer, candidate, mode):
                item = d.card(candidate, mode, viewer)
                if min_age <= item["age"] <= max_age and (not tag or tag in item["interests"]):
                    cards.append(item)
        cards.sort(key=lambda item: (
            -len(item["common_interests"]),
            d.digest(f'{actor}:{item["id"]}:{d.today().isoformat()}'),
        ))
        return {"items": cards[:20], "next_cursor": None}


@api.get("/users/{user_id}/profile")
def public_profile(user_id: Id, auth: Session, db: Db, mode: Mode = "NORMAL"):
    with db.transaction() as connection:
        viewer, target = d.profile(connection, auth[0]), d.profile(connection, user_id)
        if not d.can_discover(connection, viewer, target, mode) or not compatible(viewer, target):
            d.error(404, "PROFILE_NOT_FOUND", "Анкета недоступна.")
        return d.card(target, mode, viewer)


@api.put("/users/{user_id}/reaction")
def react(user_id: Id, form: Reaction, auth: Session, db: Db):
    actor = auth[0]
    mode, action = form.mode, form.action_type
    with db.transaction(write=True) as connection:
        viewer, target = d.profile(connection, actor), d.profile(connection, user_id)
        if not d.can_discover(connection, viewer, target, mode) or not compatible(viewer, target):
            d.error(404, "PROFILE_NOT_FOUND", "Анкета недоступна.")
        timestamp = d.now()
        low, high = d.ordered_pair(actor, user_id)
        changed = connection.execute(
            """INSERT INTO reactions VALUES (?, ?, ?, ?, ?)
               ON CONFLICT(actor,target,mode) DO UPDATE SET action=excluded.action, updated_at=excluded.updated_at
               WHERE reactions.action<>excluded.action OR
                     (reactions.action='PASS' AND reactions.updated_at <= ?)""",
            (actor, user_id, mode, action, timestamp, timestamp - 30 * d.DAY),
        ).rowcount
        if changed and mode == "BLIND" and action == "LIKE":
            connection.execute(
                """INSERT INTO blind_pair_guards VALUES (?, ?, ?)
                   ON CONFLICT(low_user,high_user) DO UPDATE SET expires_at=excluded.expires_at""",
                (low, high, timestamp + 30 * d.DAY),
            )
        mutual = connection.execute(
            """SELECT 1 FROM reactions WHERE actor=? AND target=? AND mode=? AND action='LIKE'""",
            (user_id, actor, mode),
        ).fetchone()
        if action == "LIKE" and mutual:
            connection.execute(
                """INSERT INTO chats(low_user,high_user,mode) VALUES (?,?,?)
                   ON CONFLICT(low_user,high_user,mode) DO NOTHING""", (low, high, mode),
            )
        chat = connection.execute(
            "SELECT id, closed_at FROM chats WHERE low_user=? AND high_user=? AND mode=?",
            (low, high, mode),
        ).fetchone()
        chat_id = str(chat["id"]) if action == "LIKE" and chat and chat["closed_at"] is None else None
        return {"is_match": chat_id is not None, "match_id": chat_id, "chat_id": chat_id}


def chat_card(connection, chat, viewer, other):
    last = connection.execute(
        "SELECT text, sent_at FROM messages WHERE chat_id=? ORDER BY id DESC LIMIT 1", (chat["id"],)
    ).fetchone()
    return {
        "id": str(chat["id"]), "mode": chat["mode"], "closed": chat["closed_at"] is not None,
        "partner": d.card(other, chat["mode"], viewer),
        "last_message": last["text"] if last else None,
        "last_message_at": d.iso(last["sent_at"]) if last else None,
    }


@api.get("/chats")
@api.get("/matches")
def chats(auth: Session, db: Db):
    actor = auth[0]
    with db.transaction() as connection:
        viewer = d.profile(connection, actor)
        rows = connection.execute(
            """SELECT c.* FROM chats c WHERE ? IN (low_user, high_user)
               ORDER BY (SELECT MAX(m.id) FROM messages m WHERE m.chat_id=c.id) DESC, c.id DESC""",
            (actor,),
        ).fetchall()
        items = []
        for chat in rows:
            other = chat["high_user"] if chat["low_user"] == actor else chat["low_user"]
            card = chat_card(connection, chat, viewer, d.profile(connection, other))
            if d.blocked(connection, actor, other):
                card["partner"] = {"id": str(other), "name": "Контакт заблокирован"}
            items.append(card)
        return {"items": items, "next_cursor": None}


@api.get("/chats/{chat_id}")
def chat_details(chat_id: Id, auth: Session, db: Db):
    actor = auth[0]
    with db.transaction() as connection:
        chat, other = d.get_chat(connection, actor, chat_id)
        data = chat_card(connection, chat, d.profile(connection, actor), d.profile(connection, other))
        if d.blocked(connection, actor, other):
            data["partner"] = {"id": str(other), "name": "Контакт заблокирован"}
        return data


def active_chat(connection, actor, chat_id):
    chat, other = d.get_chat(connection, actor, chat_id)
    if chat["closed_at"] is not None or d.blocked(connection, actor, other):
        d.error(409, "CHAT_CLOSED", "Чат закрыт.")
    return chat, other


def message_data(row):
    return {
        "id": str(row["id"]), "chat_id": str(row["chat_id"]), "sender_id": str(row["sender_id"]),
        "client_message_id": row["client_message_id"], "text": row["text"],
        "sent_at": d.iso(row["sent_at"]), "status": "SENT",
    }


@api.get("/chats/{chat_id}/messages")
def messages(chat_id: Id, auth: Session, db: Db,
             before_message_id: Annotated[int | None, Query(gt=0, lt=2**63)] = None):
    with db.transaction() as connection:
        d.get_chat(connection, auth[0], chat_id)
        rows = connection.execute(
            """SELECT * FROM messages WHERE chat_id=? AND (? IS NULL OR id<?)
               ORDER BY id DESC LIMIT 31""", (chat_id, before_message_id, before_message_id),
        ).fetchall()
        return {"items": [message_data(row) for row in reversed(rows[:30])], "has_more": len(rows) > 30}


@api.post("/chats/{chat_id}/messages", status_code=201)
def send_message(chat_id: Id, form: Message, auth: Session, db: Db, response: Response):
    actor = auth[0]
    client_id = str(form.client_message_id)
    with db.transaction(write=True) as connection:
        d.get_chat(connection, actor, chat_id)
        existing = connection.execute(
            "SELECT * FROM messages WHERE sender_id=? AND client_message_id=?", (actor, client_id)
        ).fetchone()
        if existing:
            if existing["chat_id"] != chat_id or existing["text"] != form.text:
                d.error(409, "IDEMPOTENCY_CONFLICT", "Идентификатор уже занят другим сообщением.")
            response.status_code = 200
            return message_data(existing)
        _, other = active_chat(connection, actor, chat_id)
        item = connection.execute(
            """INSERT INTO messages(chat_id,sender_id,client_message_id,text,sent_at)
               VALUES (?,?,?,?,?) RETURNING *""",
            (chat_id, actor, client_id, form.text, d.now()),
        ).fetchone()
        if d.profile(connection, actor)["is_demo"] and not connection.execute(
            "SELECT 1 FROM messages WHERE chat_id=? AND sender_id=?", (chat_id, other)
        ).fetchone():
            connection.execute(
                """INSERT INTO messages(chat_id,sender_id,client_message_id,text,sent_at)
                   VALUES (?,?,?,?,?)""",
                (chat_id, other, f"demo-{item['id']}",
                 "Привет! Рада знакомству 👋 Чем любишь заниматься на выходных?", d.now()),
            )
        return message_data(item)


@api.get("/chats/{chat_id}/suggestions")
def suggestions(chat_id: Id, auth: Session, db: Db):
    actor = auth[0]
    with db.transaction() as connection:
        _, other = active_chat(connection, actor, chat_id)
        card = d.card(d.profile(connection, other), "BLIND", d.profile(connection, actor))
        texts = [f"У тебя в интересах «{tag}». Расскажешь, что тебе особенно нравится?"
                 for tag in card["common_interests"][:3]]
        return {"items": texts or ["Привет! Как тебе нравится проводить выходные?"]}


def close_chats(connection, ids):
    connection.executemany("UPDATE chats SET closed_at=COALESCE(closed_at, ?) WHERE id=?",
                           [(d.now(), chat_id) for chat_id in ids])
    connection.executemany(
        """UPDATE photo_requests SET status='REVOKED', resolved_at=? WHERE chat_id=?
           AND status IN ('PENDING','APPROVED')""", [(d.now(), chat_id) for chat_id in ids],
    )


@api.delete("/matches/{chat_id}", status_code=204)
def close_chat(chat_id: Id, auth: Session, db: Db):
    with db.transaction(write=True) as connection:
        d.get_chat(connection, auth[0], chat_id)
        close_chats(connection, [chat_id])
    return Response(status_code=204)


@api.put("/users/{user_id}/block", status_code=204)
def block(user_id: Id, auth: Session, db: Db):
    actor = auth[0]
    with db.transaction(write=True) as connection:
        target = d.profile(connection, user_id)
        if actor == user_id or not target or not d.same_audience(d.profile(connection, actor), target):
            d.error(404, "PROFILE_NOT_FOUND", "Анкета недоступна.")
        connection.execute("INSERT OR IGNORE INTO blocks VALUES (?,?,?)", (actor, user_id, d.now()))
        low, high = d.ordered_pair(actor, user_id)
        ids = connection.execute(
            "SELECT id FROM chats WHERE low_user=? AND high_user=?", (low, high)
        ).fetchall()
        close_chats(connection, [row["id"] for row in ids])
    return Response(status_code=204)


def sanitize_photo(raw):
    try:
        with Image.open(io.BytesIO(raw)) as image:
            if image.format not in {"JPEG", "PNG", "WEBP"} or image.width * image.height > 20_000_000:
                raise ValueError
            image = ImageOps.exif_transpose(image).convert("RGB")
            image.thumbnail((1600, 1600), Image.Resampling.LANCZOS)
            output = io.BytesIO()
            image.save(output, format="JPEG", quality=84)
            return output.getvalue()
    except (ValueError, OSError, UnidentifiedImageError, Image.DecompressionBombError):
        d.error(422, "INVALID_IMAGE", "Выберите JPEG, PNG или WebP размером до 20 Мп.")


@api.post("/users/me/photos", status_code=201)
async def put_photo(auth: Session, db: Db, file: Annotated[UploadFile, File()]):
    raw = await file.read(MAX_UPLOAD + 1)
    if len(raw) > MAX_UPLOAD:
        d.error(413, "IMAGE_TOO_LARGE", "Размер фото должен быть до 10 МБ.")
    image = await run_in_threadpool(sanitize_photo, raw)
    return await run_in_threadpool(replace_photo, db, auth[0], image)


def replace_photo(db, owner, image):
    with db.transaction(write=True) as connection:
        connection.execute("DELETE FROM photos WHERE owner_id=?", (owner,))
        connection.execute(
            """UPDATE photo_requests SET status='REVOKED', resolved_at=?
               WHERE owner=? AND status IN ('PENDING','APPROVED')""", (d.now(), owner)
        )
        if image is None:
            return
        photo_id = connection.execute(
            "INSERT INTO photos(owner_id,image) VALUES (?,?)", (owner, image)
        ).lastrowid
        return {"id": str(photo_id)}


@api.delete("/users/me/photos", status_code=204)
def delete_photo(auth: Session, db: Db):
    replace_photo(db, auth[0], None)
    return Response(status_code=204)


@api.get("/media/photos/{photo_id}")
def get_photo(photo_id: Id, auth: Session, db: Db, mode: Mode = "NORMAL", chat_id: Id | None = None):
    actor = auth[0]
    with db.transaction() as connection:
        row = connection.execute("SELECT * FROM photos WHERE id=?", (photo_id,)).fetchone()
        if row and photo_access(connection, actor, row["owner_id"], photo_id, mode, chat_id):
            return Response(row["image"], media_type="image/jpeg",
                            headers={"Cache-Control": "private, no-store", "Vary": "Authorization",
                                     "X-Content-Type-Options": "nosniff"})
        d.error(404, "PHOTO_NOT_FOUND", "Фото недоступно.")


def photo_access(connection, actor, owner, photo_id, mode, chat_id):
    if actor == owner:
        return True
    if d.blocked(connection, actor, owner):
        return False
    if mode == "BLIND":
        return bool(connection.execute(
            """SELECT 1 FROM photo_requests r JOIN chats c ON c.id=r.chat_id
               WHERE r.requester=? AND r.owner=? AND r.photo_id=? AND r.chat_id=?
                 AND r.status='APPROVED' AND c.mode='BLIND' AND c.closed_at IS NULL""",
            (actor, owner, photo_id, chat_id),
        ).fetchone())
    viewer, target = d.profile(connection, actor), d.profile(connection, owner)
    if d.can_discover(connection, viewer, target, "NORMAL") and compatible(viewer, target):
        return True
    low, high = d.ordered_pair(actor, owner)
    return bool(connection.execute(
        """SELECT 1 FROM chats WHERE low_user=? AND high_user=? AND
           mode='NORMAL' AND closed_at IS NULL""", (low, high),
    ).fetchone())


def photo_request_data(row, actor):
    status = row["status"]
    if status == "PENDING" and d.now() >= row["created_at"] + 7 * d.DAY:
        status = "EXPIRED"
    return {"id": str(row["id"]), "status": status, "incoming": row["owner"] == actor,
            "photo_id": str(row["photo_id"]) if status == "APPROVED" else None}


@api.get("/chats/{chat_id}/photo-requests")
def list_photo_requests(chat_id: Id, auth: Session, db: Db):
    with db.transaction() as connection:
        d.get_chat(connection, auth[0], chat_id)
        rows = connection.execute(
            "SELECT * FROM photo_requests WHERE chat_id=? ORDER BY id DESC", (chat_id,)
        ).fetchall()
        return {"items": [photo_request_data(row, auth[0]) for row in rows]}


@api.post("/chats/{chat_id}/photo-requests", status_code=201)
def request_photo(chat_id: Id, form: PhotoRequest, auth: Session, db: Db, response: Response):
    actor = auth[0]
    with db.transaction(write=True) as connection:
        chat, owner = active_chat(connection, actor, chat_id)
        if chat["mode"] != "BLIND" or owner != form.owner_user_id:
            d.error(404, "PHOTO_REQUEST_NOT_FOUND", "Запрос фото недоступен.")
        photo_id = d.profile(connection, owner)["photo_id"]
        if not photo_id:
            d.error(409, "NO_PHOTO", "У собеседника нет фотографии.")
        last = connection.execute(
            """SELECT * FROM photo_requests WHERE chat_id=? AND requester=? AND photo_id=?
               ORDER BY id DESC LIMIT 1""", (chat_id, actor, photo_id),
        ).fetchone()
        if last:
            previous = photo_request_data(last, actor)["status"]
            if previous in {"PENDING", "APPROVED"}:
                response.status_code = 200
                return photo_request_data(last, actor)
            if previous == "REJECTED" and d.now() < last["resolved_at"] + d.DAY:
                d.error(409, "PHOTO_COOLDOWN", "Повторить запрос можно через сутки после отказа.")
            if previous == "EXPIRED":
                connection.execute(
                    "UPDATE photo_requests SET status='REVOKED', resolved_at=? WHERE id=?",
                    (d.now(), last["id"]),
                )
        row = connection.execute(
            """INSERT INTO photo_requests(chat_id,requester,owner,photo_id,status,created_at)
               VALUES (?,?,?,?,'PENDING',?) RETURNING *""",
            (chat_id, actor, owner, photo_id, d.now()),
        ).fetchone()
        return photo_request_data(row, actor)


@api.patch("/photo-requests/{request_id}")
def decide_photo(request_id: Id, form: PhotoDecision, auth: Session, db: Db):
    actor = auth[0]
    with db.transaction(write=True) as connection:
        row = connection.execute(
            "SELECT * FROM photo_requests WHERE id=? AND owner=?", (request_id, actor)
        ).fetchone()
        if not row:
            d.error(404, "PHOTO_REQUEST_NOT_FOUND", "Запрос фото недоступен.")
        active_chat(connection, actor, row["chat_id"])
        previous = photo_request_data(row, actor)["status"]
        if previous == form.status:
            return photo_request_data(row, actor)
        required = "APPROVED" if form.status == "REVOKED" else "PENDING"
        if previous != required or row["photo_id"] != d.profile(connection, actor)["photo_id"]:
            d.error(409, "PHOTO_REQUEST_INACTIVE", "Запрос уже закрыт.")
        updated = connection.execute(
            "UPDATE photo_requests SET status=?, resolved_at=? WHERE id=? RETURNING *",
            (form.status, d.now(), request_id),
        ).fetchone()
        return photo_request_data(updated, actor)


def create_app(path=None):
    db = Database(path)

    @asynccontextmanager
    async def startup(_app):
        await run_in_threadpool(db.migrate)
        yield

    application = FastAPI(title="Greet & Mate Prototype", version="0.1.0", lifespan=startup)
    application.state.db = db
    cors_origins = [origin.strip() for origin in os.getenv("GREET_CORS_ORIGINS", "").split(",") if origin.strip()]
    if cors_origins:
        application.add_middleware(CORSMiddleware, allow_origins=cors_origins,
                                   allow_methods=["GET", "POST", "PUT", "PATCH", "DELETE"],
                                   allow_headers=["Authorization", "Content-Type", "If-Match"],
                                   expose_headers=["ETag"])

    @application.exception_handler(RequestValidationError)
    async def validation_error(_request: Request, error: RequestValidationError):
        details = [{key: item[key] for key in ("loc", "msg", "type")} for item in error.errors()]
        return JSONResponse({"detail": details}, status_code=422)

    @application.middleware("http")
    async def reject_large_upload(request: Request, call_next):
        if request.url.path == "/api/v1/users/me/photos" and request.method == "POST":
            length = request.headers.get("content-length", "")
            if not length.isascii() or not length.isdecimal() or len(length) > 10:
                return JSONResponse({"detail": {"message": "Укажите размер загрузки."}}, status_code=411)
            if int(length) > MAX_UPLOAD + 65_536:
                return JSONResponse({"detail": {"message": "Размер фото должен быть до 10 МБ."}}, status_code=413)
        return await call_next(request)

    application.include_router(api)
    web = Path(__file__).resolve().parent.parent / "mobile" / "build" / "web"
    if (web / "index.html").is_file():
        application.mount("/", StaticFiles(directory=web, html=True), name="flutter")
    return application


app = create_app()
