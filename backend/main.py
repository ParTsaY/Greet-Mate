import io
import os
import re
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
from psycopg.errors import UniqueViolation
from psycopg_pool import PoolTimeout
from pydantic import BaseModel, ConfigDict, Field, field_validator

from . import accounts, daily, domain as d, social
from .db import Database

Mode = Literal["NORMAL", "BLIND"]
Action = Literal["LIKE", "PASS"]
Id = Annotated[int, Field(gt=0, lt=2**63)]
MAX_UPLOAD = 10 * 1024 * 1024
PASSWORDS = PasswordHasher()
DUMMY_PASSWORD = PASSWORDS.hash("unknown-user-demo-placeholder")
BEARER = HTTPBearer(auto_error=False)
api = APIRouter(prefix="/api/v1")


class Input(BaseModel):
    model_config = ConfigDict(extra="forbid")

    @field_validator("*", mode="before")
    @classmethod
    def reject_null_byte(cls, value):
        if isinstance(value, str) and "\x00" in value:
            raise ValueError("Недопустимый символ в строке")
        return value


class EmailAddress(Input):
    email: Annotated[str, Field(max_length=254)]

    @field_validator("email")
    @classmethod
    def normalize_email(cls, value):
        email = value.strip().casefold()
        if not re.fullmatch(r"[^\s@]+@[^\s@]+\.[^\s@]+", email) or email.endswith(".invalid"):
            raise ValueError("Введите корректный email")
        return email


class Credentials(EmailAddress):
    password: Annotated[str, Field(min_length=12, max_length=128)]


class Code(Input):
    code: Annotated[str, Field(min_length=32, max_length=32, pattern=r"^[A-Za-z0-9_-]+$")]


class ResetPassword(Credentials, Code):
    pass


class Visibility(Input):
    visible: bool


class DeleteAccount(Input):
    confirm: Literal[True]
    password: Annotated[str, Field(min_length=12, max_length=128)] | None = None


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
    action_type: Action


class DailyResponse(Input):
    action_type: Action


class SearchPreferences(Input):
    city: str | None = None
    min_age: int = Field(default=18, ge=18, le=99)
    max_age: int = Field(default=99, ge=18, le=99)
    tags: list[str] = Field(default_factory=list, max_length=5)

    def checked(self):
        if self.min_age > self.max_age or any(tag not in d.TAGS for tag in self.tags):
            d.error(422, "INVALID_FILTER", "Проверьте диапазон возраста и интересы.")
        if self.city is not None and self.city not in d.CITIES:
            d.error(422, "INVALID_FILTER", "Выберите город из списка.")
        return {**self.model_dump(), "tags": list(dict.fromkeys(self.tags))}


class FeedFilters(BaseModel):
    mode: Mode = "NORMAL"
    min_age: int | None = Field(default=None, ge=18, le=99)
    max_age: int | None = Field(default=None, ge=18, le=99)
    tag: str | None = None

    def effective(self, connection, actor):
        saved = d.search_preferences(connection, actor, self.mode)
        if self.min_age is not None:
            saved["min_age"] = self.min_age
        if self.max_age is not None:
            saved["max_age"] = self.max_age
        if self.tag is not None:
            saved["tags"] = [self.tag]
        return {"mode": self.mode, **SearchPreferences(**saved).checked()}


class Message(Input):
    client_message_id: UUID
    text: Annotated[str, Field(min_length=1, max_length=2000)]

    @field_validator("text")
    @classmethod
    def not_blank(cls, value):
        if not value.strip():
            raise ValueError("Введите сообщение")
        return value


class ReadChat(Input):
    message_id: Id | None = None


class ReportMessage(Input):
    reason: Literal["HARASSMENT", "SPAM", "UNSAFE", "OTHER"]
    comment: Annotated[str, Field(max_length=500)] = ""


class ReviewReport(Input):
    status: Literal["RESOLVED", "DISMISSED"]


class PhotoRequest(Input):
    owner_user_id: Id


class PhotoDecision(Input):
    status: Literal["APPROVED", "REJECTED", "REVOKED"]


def get_db(request: Request):
    return request.app.state.db


Db = Annotated[Database, Depends(get_db)]


def require_session(request: Request, credentials: Annotated[HTTPAuthorizationCredentials | None, Depends(BEARER)], db: Db):
    token = credentials.credentials if credentials else request.cookies.get(accounts.COOKIE)
    if token:
        if not credentials and request.method not in {"GET", "HEAD", "OPTIONS"}:
            origin = request.headers.get("origin")
            configured = os.getenv("GREET_PUBLIC_ORIGIN", "").rstrip("/")
            allowed = {str(request.base_url).rstrip("/"), configured} - {""}
            if request.headers.get("sec-fetch-site") == "cross-site" or (origin and origin not in allowed):
                d.error(403, "ORIGIN_DENIED", "Запрос с этого сайта не разрешён.")
        with db.transaction() as connection:
            token_hash = d.digest(token)
            row = connection.execute(
                "SELECT user_id FROM sessions WHERE token_hash=%s AND expires_at>%s",
                (token_hash, d.now()),
            ).fetchone()
            if row:
                expected_actor = request.headers.get("X-Greet-Account")
                if expected_actor and expected_actor != str(row["user_id"]):
                    d.error(401, "SESSION_CHANGED", "Аккаунт в этой вкладке сменился. Войдите заново.")
                return row["user_id"], token_hash
    d.error(401, "AUTH_REQUIRED", "Войдите в аккаунт.")


Session = Annotated[tuple[int, str], Depends(require_session)]


def session_reply(request, response, session):
    if request.headers.get("X-Greet-Session") == "cookie":
        return accounts.set_session_cookie(request, response, session)
    response.headers["Cache-Control"] = "no-store"
    return session


@api.get("/health")
def health(db: Db):
    with db.transaction() as connection:
        connection.execute("SELECT 1 FROM accounts LIMIT 1").fetchone()
    return {"status": "ok"}


@api.get("/catalog")
def catalog():
    return {"cities": d.CITIES, "goals": d.GOALS, "tags": d.TAGS, "avatars": d.AVATARS}


@api.post("/auth/register", status_code=201)
def register(form: Registration, db: Db, request: Request, response: Response):
    if not 18 <= d.years(form.birth_date) <= 99:
        d.error(422, "AGE_NOT_SUPPORTED", "В прототипе доступны знакомства с 18 до 99 лет.")
    password_hash = PASSWORDS.hash(form.password)
    with db.transaction(write=True) as connection:
        try:
            actor = d.create_account(connection, form.birth_date, form.email, password_hash)
        except UniqueViolation:
            d.error(409, "EMAIL_IN_USE", "Аккаунт с этим email уже существует.")
        session = d.session(connection, actor)
        code = accounts.issue_code(connection, actor, "VERIFY_EMAIL")
    sent = accounts.deliver_code(db, actor, form.email, "VERIFY_EMAIL", code)
    return session_reply(request, response, {**session, "email_sent": sent})


@api.post("/auth/login")
def login(form: Credentials, db: Db, request: Request, response: Response):
    with db.transaction() as connection:
        account = connection.execute(
            "SELECT id, password_hash FROM accounts WHERE email = %s AND NOT is_demo", (form.email,)
        ).fetchone()
    try:
        PASSWORDS.verify(account["password_hash"] if account else DUMMY_PASSWORD, form.password)
    except VerifyMismatchError:
        d.error(401, "INVALID_LOGIN", "Проверьте email и пароль.")
    if not account:
        d.error(401, "INVALID_LOGIN", "Проверьте email и пароль.")
    with db.transaction(write=True) as connection:
        # A concurrent reset must not issue a session using the old password.
        current = connection.execute(
            "SELECT password_hash FROM accounts WHERE id=%s FOR UPDATE", (account["id"],),
        ).fetchone()
        if not current or current["password_hash"] != account["password_hash"]:
            d.error(401, "INVALID_LOGIN", "Проверьте email и пароль.")
        return session_reply(request, response, d.session(connection, account["id"]))


@api.post("/auth/demo", status_code=201)
def demo(db: Db, request: Request, response: Response):
    with db.transaction(write=True) as connection:
        return session_reply(request, response, d.demo_session(connection))


@api.post("/auth/logout", status_code=204)
def logout(auth: Session, db: Db, request: Request, response: Response):
    with db.transaction(write=True) as connection:
        connection.execute("DELETE FROM sessions WHERE token_hash = %s", (auth[1],))
    accounts.discard_session_cookie(request, response)
    response.status_code = 204
    return response


@api.post("/auth/email/resend")
def resend_email(auth: Session, db: Db):
    actor = auth[0]
    with db.transaction(write=True) as connection:
        d.lock_accounts(connection, actor)
        user = d.profile(connection, actor)
        if d.verified(user):
            return {"sent": False, "verified": True}
        code = accounts.issue_code(connection, actor, "VERIFY_EMAIL")
    if code is None:
        d.error(429, "CODE_COOLDOWN", "Подождите минуту до повторного запроса.")
    sent = accounts.deliver_code(db, actor, user["email"], "VERIFY_EMAIL", code)
    if not sent:
        d.error(503, "EMAIL_UNAVAILABLE", "Не удалось отправить письмо. Повторите попытку позже.")
    return {"sent": True, "verified": False}


@api.post("/auth/email/verify", status_code=204)
def verify_email(form: Code, auth: Session, db: Db):
    with db.transaction(write=True) as connection:
        d.lock_accounts(connection, auth[0])
        accounts.consume_code(connection, auth[0], "VERIFY_EMAIL", form.code)
        connection.execute("UPDATE accounts SET email_verified_at=%s WHERE id=%s", (d.now(), auth[0]))
    return Response(status_code=204)


@api.post("/auth/password-reset/request", status_code=202)
def request_password_reset(form: EmailAddress, db: Db):
    with db.transaction(write=True) as connection:
        account = connection.execute(
            "SELECT id FROM accounts WHERE email=%s AND NOT is_demo FOR UPDATE", (form.email,),
        ).fetchone()
        code = accounts.issue_code(connection, account["id"], "RESET_PASSWORD") if account else None
    if account:
        accounts.deliver_code(db, account["id"], form.email, "RESET_PASSWORD", code)
    return {"accepted": True}


@api.post("/auth/password-reset/confirm", status_code=204)
def confirm_password_reset(form: ResetPassword, db: Db):
    password_hash = PASSWORDS.hash(form.password)
    with db.transaction(write=True) as connection:
        account = connection.execute(
            "SELECT id FROM accounts WHERE email=%s AND NOT is_demo FOR UPDATE", (form.email,),
        ).fetchone()
        if not account:
            d.error(422, "INVALID_CODE", "Код неверный или истёк. Запросите новый.")
        actor = account["id"]
        accounts.consume_code(connection, actor, "RESET_PASSWORD", form.code)
        connection.execute(
            "UPDATE accounts SET password_hash=%s, email_verified_at=COALESCE(email_verified_at, %s) WHERE id=%s",
            (password_hash, d.now(), actor),
        )
        connection.execute("DELETE FROM account_codes WHERE user_id=%s AND purpose='VERIFY_EMAIL'", (actor,))
        connection.execute("DELETE FROM sessions WHERE user_id=%s", (actor,))
    return Response(status_code=204)


@api.get("/users/me")
def me(auth: Session, db: Db, response: Response):
    with db.transaction() as connection:
        return current_profile(d.profile(connection, auth[0]), response)


@api.patch("/users/me")
def edit_profile(form: ProfileEdit, auth: Session, db: Db, response: Response,
                 if_match: Annotated[str | None, Header()] = None):
    if if_match is None:
        d.error(428, "VERSION_REQUIRED", "Сначала обновите анкету.")
    with db.transaction(write=True) as connection:
        d.lock_accounts(connection, auth[0])
        user = d.profile(connection, auth[0])
        if if_match != f'"{user["version"]}"':
            d.error(412, "PROFILE_CHANGED", "Анкета изменилась. Обновите её и повторите.")
        connection.execute(
            """UPDATE profiles SET name=%s, city=%s, goal=%s, bio=%s, interests=%s, avatar=%s,
               version=version+1 WHERE user_id=%s""",
            (form.name, form.city, form.goal, form.bio, form.interests, form.avatar, auth[0]),
        )
        updated = d.profile(connection, auth[0])
        if (form.goal != user["goal"] or form.city != user["city"]
                or (d.published(user) and not d.published(updated))):
            daily.invalidate_profile(connection, auth[0])
        return current_profile(updated, response)


def current_profile(user, response):
    if user is None:
        d.error(401, "AUTH_REQUIRED", "Войдите в аккаунт.")
    response.headers["ETag"] = f'"{user["version"]}"'
    response.headers["Cache-Control"] = "no-store"
    return {**d.self_card(user), "moderator": accounts.is_moderator(user)}


@api.put("/users/me/visibility")
def update_visibility(form: Visibility, auth: Session, db: Db, response: Response):
    with db.transaction(write=True) as connection:
        d.lock_accounts(connection, auth[0])
        actor = auth[0]
        changed = connection.execute(
            "UPDATE profiles SET visible=%s, version=version+1 WHERE user_id=%s AND visible<>%s RETURNING user_id",
            (form.visible, actor, form.visible),
        ).fetchone()
        if changed and not form.visible:
            daily.invalidate_profile(connection, actor)
        return current_profile(d.profile(connection, actor), response)


@api.delete("/users/me", status_code=204)
def remove_account(form: DeleteAccount, auth: Session, db: Db, request: Request, response: Response):
    with db.transaction(write=True) as connection:
        account = connection.execute(
            "SELECT password_hash,is_demo FROM accounts WHERE id=%s FOR UPDATE", (auth[0],),
        ).fetchone()
        if not account:
            d.error(401, "AUTH_REQUIRED", "Войдите в аккаунт.")
        if not account["is_demo"]:
            try:
                PASSWORDS.verify(account["password_hash"], form.password or "")
            except VerifyMismatchError:
                d.error(403, "INVALID_PASSWORD", "Неверный пароль.")
        connection.execute("DELETE FROM accounts WHERE id=%s", (auth[0],))
    accounts.discard_session_cookie(request, response)
    response.status_code = 204
    return response


@api.get("/users/me/search-preferences/{mode}")
def get_search_preferences(mode: Mode, auth: Session, db: Db):
    with db.transaction() as connection:
        return d.search_preferences(connection, auth[0], mode)


@api.put("/users/me/search-preferences/{mode}")
def update_search_preferences(mode: Mode, form: SearchPreferences, auth: Session, db: Db):
    preferences = form.checked()
    with db.transaction(write=True) as connection:
        d.lock_accounts(connection, auth[0])
        connection.execute(
            """INSERT INTO search_preferences VALUES (%s,%s,%s,%s,%s,%s)
               ON CONFLICT(user_id,mode) DO UPDATE SET city=excluded.city, min_age=excluded.min_age,
                   max_age=excluded.max_age, tags=excluded.tags""",
            (auth[0], mode, preferences["city"], preferences["min_age"], preferences["max_age"],
             preferences["tags"]),
        )
    return preferences


@api.get("/recommendations")
def recommendations(auth: Session, db: Db, filters: Annotated[FeedFilters, Query()]):
    with db.transaction() as connection:
        viewer = d.profile(connection, auth[0])
        cards = d.ranked_cards(connection, viewer, **filters.effective(connection, auth[0]))
        return {"items": cards, "next_cursor": None}


@api.get("/daily-recommendation")
def daily_recommendation(auth: Session, db: Db, filters: Annotated[FeedFilters, Query()], response: Response):
    response.headers["Cache-Control"] = "no-store"
    # First access can issue an offer. Serialize selection and insertion for competing requests.
    with db.transaction(write=True) as connection:
        d.lock_accounts(connection, auth[0])
        return daily.recommendation(connection, auth[0], **filters.effective(connection, auth[0]))


@api.post("/daily-recommendation/{offer_id}/response")
def daily_response(offer_id: Id, form: DailyResponse, auth: Session, db: Db):
    with db.transaction(write=True) as connection:
        result = daily.respond(connection, auth[0], offer_id, form.action_type)
    if result is None:
        d.error(409, "DAILY_UNAVAILABLE", "Анкета дня больше недоступна.")
    return result


@api.get("/users/{user_id}/profile")
def public_profile(user_id: Id, auth: Session, db: Db, mode: Mode = "NORMAL"):
    with db.transaction() as connection:
        viewer, target = d.profile(connection, auth[0]), d.profile(connection, user_id)
        if not d.can_discover(connection, viewer, target, mode) or not d.search_compatible(connection, viewer, target, mode):
            d.error(404, "PROFILE_NOT_FOUND", "Анкета недоступна.")
        return d.card(target, mode, viewer)


@api.put("/users/{user_id}/reaction")
def react(user_id: Id, form: Reaction, auth: Session, db: Db):
    actor = auth[0]
    mode, action = form.mode, form.action_type
    with db.transaction(write=True) as connection:
        d.lock_accounts(connection, actor, user_id)
        viewer, target = d.profile(connection, actor), d.profile(connection, user_id)
        if not d.can_discover(connection, viewer, target, mode) or not d.search_compatible(connection, viewer, target, mode):
            d.error(404, "PROFILE_NOT_FOUND", "Анкета недоступна.")
        chat_id = d.apply_reaction(connection, actor, user_id, mode, action, d.now(), source="FEED")
        return d.reaction_result(chat_id)


@api.get("/chats")
@api.get("/matches")
def chats(auth: Session, db: Db):
    with db.transaction() as connection:
        items = social.chat_cards(connection, auth[0])
        return {"items": items, "next_cursor": None, "unread_count": sum(item["unread_count"] for item in items)}


@api.get("/chats/{chat_id}")
def chat_details(chat_id: Id, auth: Session, db: Db):
    with db.transaction() as connection:
        items = social.chat_cards(connection, auth[0], chat_id)
        if not items:
            d.error(404, "CHAT_NOT_FOUND", "Чат не найден.")
        return items[0]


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
            """SELECT * FROM messages WHERE chat_id=%s AND (%s::bigint IS NULL OR id<%s)
               ORDER BY id DESC LIMIT 31""", (chat_id, before_message_id, before_message_id),
        ).fetchall()
        return {"items": [message_data(row) for row in reversed(rows[:30])], "has_more": len(rows) > 30}


@api.put("/chats/{chat_id}/read", status_code=204)
def read_chat(chat_id: Id, form: ReadChat, auth: Session, db: Db):
    with db.transaction(write=True) as connection:
        d.get_chat(connection, auth[0], chat_id)
        social.read_chat(connection, auth[0], chat_id, form.message_id)
    return Response(status_code=204)


@api.get("/notifications")
def notifications(auth: Session, db: Db, response: Response,
                  since: Annotated[int | None, Query(ge=0, lt=2**63)] = None):
    response.headers["Cache-Control"] = "no-store"
    with db.transaction() as connection:
        return social.inbox(connection, auth[0], since)


@api.put("/notifications/{notification_id}/read", status_code=204)
def read_notification(notification_id: Id, auth: Session, db: Db):
    with db.transaction(write=True) as connection:
        if not connection.execute(
            """UPDATE notifications SET read_at=COALESCE(read_at, %s) WHERE id=%s AND user_id=%s RETURNING id""",
            (d.now(), notification_id, auth[0]),
        ).fetchone():
            d.error(404, "NOTIFICATION_NOT_FOUND", "Уведомление не найдено.")
    return Response(status_code=204)


@api.post("/chats/{chat_id}/messages", status_code=201)
def send_message(chat_id: Id, form: Message, auth: Session, db: Db, response: Response):
    actor = auth[0]
    client_id = str(form.client_message_id)
    with db.transaction(write=True) as connection:
        d.lock_chat_users(connection, actor, chat_id)
        d.get_chat(connection, actor, chat_id)
        existing = connection.execute(
            "SELECT * FROM messages WHERE sender_id=%s AND client_message_id=%s", (actor, client_id)
        ).fetchone()
        if existing:
            if existing["chat_id"] != chat_id or existing["text"] != form.text:
                d.error(409, "IDEMPOTENCY_CONFLICT", "Идентификатор уже занят другим сообщением.")
            response.status_code = 200
            return message_data(existing)
        _, other = active_chat(connection, actor, chat_id)
        item = connection.execute(
            """INSERT INTO messages(chat_id,sender_id,client_message_id,text,sent_at)
               VALUES (%s,%s,%s,%s,%s) RETURNING *""",
            (chat_id, actor, client_id, form.text, d.now()),
        ).fetchone()
        d.notify(connection, other, chat_id, "MESSAGE", item["id"])
        if d.profile(connection, actor)["is_demo"] and not connection.execute(
            "SELECT 1 FROM messages WHERE chat_id=%s AND sender_id=%s", (chat_id, other)
        ).fetchone():
            reply = connection.execute(
                """INSERT INTO messages(chat_id,sender_id,client_message_id,text,sent_at)
                   VALUES (%s,%s,%s,%s,%s) RETURNING id""",
                (chat_id, other, f"demo-{item['id']}",
                 "Привет! Рада знакомству 👋 Чем любишь заниматься на выходных?", d.now()),
            ).fetchone()
            d.notify(connection, actor, chat_id, "MESSAGE", reply["id"])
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


@api.post("/messages/{message_id}/report")
def report_message(message_id: Id, form: ReportMessage, auth: Session, db: Db):
    with db.transaction(write=True) as connection:
        return social.report_message(connection, auth[0], message_id, form.reason, form.comment)


def require_moderator(connection, actor):
    if not accounts.is_moderator(d.profile(connection, actor)):
        d.error(403, "MODERATOR_REQUIRED", "Доступно только модераторам.")


@api.get("/moderation/reports")
def moderation_queue(auth: Session, db: Db, response: Response):
    response.headers["Cache-Control"] = "no-store"
    with db.transaction() as connection:
        require_moderator(connection, auth[0])
        return social.moderation_queue(connection)


@api.patch("/moderation/reports/{report_id}")
def review_report(report_id: Id, form: ReviewReport, auth: Session, db: Db):
    with db.transaction(write=True) as connection:
        require_moderator(connection, auth[0])
        return social.review_report(connection, auth[0], report_id, form.status)


def close_chats(connection, ids):
    connection.executemany("UPDATE chats SET closed_at=COALESCE(closed_at, %s) WHERE id=%s",
                           [(d.now(), chat_id) for chat_id in ids])
    connection.executemany(
        """UPDATE photo_requests SET status='REVOKED', resolved_at=%s WHERE chat_id=%s
           AND status IN ('PENDING','APPROVED')""", [(d.now(), chat_id) for chat_id in ids],
    )


@api.delete("/matches/{chat_id}", status_code=204)
def close_chat(chat_id: Id, auth: Session, db: Db):
    with db.transaction(write=True) as connection:
        d.lock_chat_users(connection, auth[0], chat_id)
        close_chats(connection, [chat_id])
    return Response(status_code=204)


@api.put("/users/{user_id}/block", status_code=204)
def block(user_id: Id, auth: Session, db: Db):
    actor = auth[0]
    with db.transaction(write=True) as connection:
        d.lock_accounts(connection, actor, user_id)
        target = d.profile(connection, user_id)
        if actor == user_id or not target or not d.same_audience(d.profile(connection, actor), target):
            d.error(404, "PROFILE_NOT_FOUND", "Анкета недоступна.")
        connection.execute("INSERT INTO blocks VALUES (%s,%s,%s) ON CONFLICT DO NOTHING", (actor, user_id, d.now()))
        low, high = d.ordered_pair(actor, user_id)
        ids = connection.execute(
            "SELECT id FROM chats WHERE low_user=%s AND high_user=%s", (low, high)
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
        d.lock_accounts(connection, owner)
        connection.execute("DELETE FROM photos WHERE owner_id=%s", (owner,))
        connection.execute(
            """UPDATE photo_requests SET status='REVOKED', resolved_at=%s
               WHERE owner=%s AND status IN ('PENDING','APPROVED')""", (d.now(), owner)
        )
        if image is None:
            return
        photo_id = connection.execute(
            "INSERT INTO photos(owner_id,image) VALUES (%s,%s) RETURNING id", (owner, image)
        ).fetchone()["id"]
        return {"id": str(photo_id)}


@api.delete("/users/me/photos", status_code=204)
def delete_photo(auth: Session, db: Db):
    replace_photo(db, auth[0], None)
    return Response(status_code=204)


@api.get("/media/photos/{photo_id}")
def get_photo(photo_id: Id, auth: Session, db: Db, mode: Mode = "NORMAL", chat_id: Id | None = None):
    actor = auth[0]
    with db.transaction() as connection:
        row = connection.execute("SELECT * FROM photos WHERE id=%s", (photo_id,)).fetchone()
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
               WHERE r.requester=%s AND r.owner=%s AND r.photo_id=%s AND r.chat_id=%s
                 AND r.status='APPROVED' AND c.mode='BLIND' AND c.closed_at IS NULL""",
            (actor, owner, photo_id, chat_id),
        ).fetchone())
    viewer, target = d.profile(connection, actor), d.profile(connection, owner)
    if d.can_discover(connection, viewer, target, "NORMAL") and d.search_compatible(connection, viewer, target, "NORMAL"):
        return True
    low, high = d.ordered_pair(actor, owner)
    return bool(connection.execute(
        """SELECT 1 FROM chats WHERE low_user=%s AND high_user=%s AND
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
            "SELECT * FROM photo_requests WHERE chat_id=%s ORDER BY id DESC", (chat_id,)
        ).fetchall()
        return {"items": [photo_request_data(row, auth[0]) for row in rows]}


@api.post("/chats/{chat_id}/photo-requests", status_code=201)
def request_photo(chat_id: Id, form: PhotoRequest, auth: Session, db: Db, response: Response):
    actor = auth[0]
    with db.transaction(write=True) as connection:
        d.lock_chat_users(connection, actor, chat_id)
        chat, owner = active_chat(connection, actor, chat_id)
        if chat["mode"] != "BLIND" or owner != form.owner_user_id:
            d.error(404, "PHOTO_REQUEST_NOT_FOUND", "Запрос фото недоступен.")
        photo_id = d.profile(connection, owner)["photo_id"]
        if not photo_id:
            d.error(409, "NO_PHOTO", "У собеседника нет фотографии.")
        last = connection.execute(
            """SELECT * FROM photo_requests WHERE chat_id=%s AND requester=%s AND photo_id=%s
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
                    "UPDATE photo_requests SET status='REVOKED', resolved_at=%s WHERE id=%s",
                    (d.now(), last["id"]),
                )
        row = connection.execute(
            """INSERT INTO photo_requests(chat_id,requester,owner,photo_id,status,created_at)
               VALUES (%s,%s,%s,%s,'PENDING',%s) RETURNING *""",
            (chat_id, actor, owner, photo_id, d.now()),
        ).fetchone()
        return photo_request_data(row, actor)


@api.patch("/photo-requests/{request_id}")
def decide_photo(request_id: Id, form: PhotoDecision, auth: Session, db: Db):
    actor = auth[0]
    with db.transaction(write=True) as connection:
        d.lock_accounts(connection, actor)
        row = connection.execute(
            "SELECT * FROM photo_requests WHERE id=%s AND owner=%s", (request_id, actor)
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
            "UPDATE photo_requests SET status=%s, resolved_at=%s WHERE id=%s RETURNING *",
            (form.status, d.now(), request_id),
        ).fetchone()
        return photo_request_data(updated, actor)


def create_app(dsn=None):
    db = Database(dsn)

    @asynccontextmanager
    async def startup(_app):
        try:
            await run_in_threadpool(db.open)
            await run_in_threadpool(db.migrate)
            yield
        finally:
            await run_in_threadpool(db.close)

    application = FastAPI(title="Greet & Mate Prototype", version="0.1.0", lifespan=startup)
    application.state.db = db
    cors_origins = [origin.strip() for origin in os.getenv("GREET_CORS_ORIGINS", "").split(",") if origin.strip()]
    if cors_origins:
        application.add_middleware(CORSMiddleware, allow_origins=cors_origins,
                                   allow_methods=["GET", "POST", "PUT", "PATCH", "DELETE"],
                                   allow_headers=["Authorization", "Content-Type", "If-Match",
                                                  "X-Greet-Account", "X-Greet-Session"],
                                   expose_headers=["ETag"])

    @application.exception_handler(PoolTimeout)
    async def database_busy(_request: Request, _error: PoolTimeout):
        return JSONResponse({"detail": {"message": "База данных занята. Повторите попытку."}}, status_code=503)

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
