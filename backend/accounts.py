import logging
import os
import secrets
import smtplib
import ssl
from email.message import EmailMessage

from . import domain as d

COOKIE = "greet_session"
COOKIE_PATH = "/api/v1"
CODE_LIFETIME = 15 * 60
CODE_COOLDOWN = 60
log = logging.getLogger("uvicorn.error")


def set_session_cookie(request, response, session):
    secure = request.url.scheme == "https" or os.getenv("GREET_SECURE_COOKIES") == "1"
    response.set_cookie(
        COOKIE, session["access_token"], max_age=session["expires_in"],
        httponly=True, secure=secure, samesite="strict", path=COOKIE_PATH,
    )
    response.headers["Cache-Control"] = "no-store"
    return session


def discard_session_cookie(request, response):
    secure = request.url.scheme == "https" or os.getenv("GREET_SECURE_COOKIES") == "1"
    response.delete_cookie(COOKIE, path=COOKIE_PATH, httponly=True, secure=secure, samesite="strict")


def issue_code(db, user_id, purpose):
    timestamp = d.now()
    previous = db.execute(
        "SELECT created_at FROM account_codes WHERE user_id=%s AND purpose=%s", (user_id, purpose),
    ).fetchone()
    if previous and timestamp < previous["created_at"] + CODE_COOLDOWN:
        return None
    code = secrets.token_urlsafe(24)
    db.execute(
        """INSERT INTO account_codes VALUES (%s,%s,%s,%s,%s)
           ON CONFLICT(user_id,purpose) DO UPDATE SET code_hash=excluded.code_hash,
               created_at=excluded.created_at, expires_at=excluded.expires_at""",
        (user_id, purpose, d.digest(code), timestamp, timestamp + CODE_LIFETIME),
    )
    return code


def consume_code(db, user_id, purpose, code):
    consumed = db.execute(
        """DELETE FROM account_codes WHERE user_id=%s AND purpose=%s AND code_hash=%s AND expires_at>%s
           RETURNING user_id""",
        (user_id, purpose, d.digest(code), d.now()),
    ).fetchone()
    if consumed is None:
        d.error(422, "INVALID_CODE", "Код неверный или истёк. Запросите новый.")


def send_code(email, purpose, code):
    host = os.getenv("GREET_SMTP_HOST")
    if not host:
        if os.getenv("GREET_MAIL_MODE") == "console":
            log.info("Greet dev mail to %s (%s): %s", email, purpose, code)
            return True
        return False
    subject = "Подтверждение почты" if purpose == "VERIFY_EMAIL" else "Сброс пароля"
    message = EmailMessage()
    message["From"] = os.environ["GREET_SMTP_FROM"]
    message["To"] = email
    message["Subject"] = f"Greet & Mate — {subject}"
    message.set_content(f"Код: {code}\n\nКод действует 15 минут.")
    context = ssl.create_default_context()
    with smtplib.SMTP(host, int(os.getenv("GREET_SMTP_PORT", "587")), timeout=8) as smtp:
        smtp.starttls(context=context)
        if user := os.getenv("GREET_SMTP_USER"):
            smtp.login(user, os.environ["GREET_SMTP_PASSWORD"])
        smtp.send_message(message)
    return True


def deliver_code(database, user_id, email, purpose, code):
    if code is None:
        return False
    try:
        if send_code(email, purpose, code):
            return True
    except (OSError, ValueError, KeyError) as error:
        log.warning("Greet email delivery failed: %s", type(error).__name__)
    with database.transaction(write=True) as db:
        db.execute(
            "DELETE FROM account_codes WHERE user_id=%s AND purpose=%s AND code_hash=%s",
            (user_id, purpose, d.digest(code)),
        )
    return False


def is_moderator(user):
    email = user["email"] if user else None
    allowed = {value.strip().casefold() for value in os.getenv("GREET_MODERATOR_EMAILS", "").split(",")}
    return bool(email and user["email_verified_at"] is not None and not user["is_demo"] and email in allowed)
