"""Подготовить отдельную базу PostgreSQL для демонстрации Greet & Mate."""

import argparse
from dataclasses import dataclass
from datetime import date
from secrets import token_urlsafe
from uuid import uuid4

from argon2 import PasswordHasher

from . import domain as d
from .db import Database


@dataclass(frozen=True)
class Person:
    username: str
    name: str
    age: int
    interests: tuple[str, ...]
    bio: str
    avatar: str
    photo: str | None = None
    city: str = "Петрозаводск"
    goal: str = "COMMUNICATION"


PEOPLE = (
    Person("artem", "Артём", 24, ("Кино", "Кофе", "Фотография", "Настолки"),
           "Ищу компанию для фотопрогулок, настолок и разговоров о кино.", "mint"),
    Person("anya", "Аня", 22, ("Фотография", "Кино", "Кофе", "Концерты"),
           "Снимаю на плёнку и собираю список уютных кофеен в городе.", "peach", "anya.jpg"),
    Person("denis", "Денис", 25, ("Настолки", "Походы", "Книги"),
           "Хожу в походы по Карелии и устраиваю вечера настольных игр.", "mint", "misha.jpg"),
    Person("lera", "Лера", 23, ("Кино", "Кофе", "Дизайн"),
           "Делаю афиши для концертов и люблю обсуждать кино после сеанса.", "iris", "lera.jpg"),
    Person("sasha", "Саша", 24, ("Кино", "Музыка", "Готовка"),
           "Собираю пластинки и пробую новые рецепты пасты по выходным.", "night", "sasha.jpg"),
    Person("ira", "Ира", 24, ("Кофе", "Настолки", "Рисование"),
           "Рисую городские зарисовки и ищу компанию на вечер настолок.", "iris"),
    Person("oleg", "Олег", 26, ("Фотография", "Книги", "Походы"),
           "Фотографирую окрестности Ладоги и люблю читать в дороге.", "night", city="Сортавала"),
    Person("vika", "Вика", 23, ("Кино", "Кофе", "Театр"),
           "Хожу на спектакли и ищу компанию для совместного досуга.", "peach", goal="JOINT_LEISURE"),
)
EMAIL_SUFFIX = ".greet-demo@example.org"


def seed_chat(db, viewer, partner, mode, greeting, reply, *, timestamp):
    d.apply_reaction(db, viewer, partner, mode, "LIKE", timestamp, source="FEED")
    chat_id = d.apply_reaction(db, partner, viewer, mode, "LIKE", timestamp, source="FEED")
    messages = ((viewer, partner, greeting), (partner, viewer, reply))
    for offset, (sender, recipient, message) in enumerate(messages):
        message_id = db.execute(
            """INSERT INTO messages(chat_id, sender_id, client_message_id, text, sent_at)
               VALUES (%s, %s, %s, %s, %s) RETURNING id""",
            (chat_id, sender, str(uuid4()), message, timestamp + offset),
        ).fetchone()["id"]
        d.notify(db, recipient, chat_id, "MESSAGE", message_id)
    return chat_id


def seed_demo(database):
    database.migrate()
    emails = [person.username + EMAIL_SUFFIX for person in PEOPLE]
    with database.transaction(write=True) as db:
        # Serialize first runs and prevent a registration between the check and inserts.
        db.execute("LOCK TABLE accounts IN SHARE ROW EXCLUSIVE MODE")
        existing = db.execute(
            "SELECT count(*) AS total FROM accounts WHERE email = ANY(%s) AND NOT is_demo",
            (emails,),
        ).fetchone()["total"]
        if existing == len(emails):
            return None
        if db.execute("SELECT 1 FROM accounts WHERE NOT is_demo LIMIT 1").fetchone():
            raise ValueError("Для первого запуска нужна отдельная база без обычных аккаунтов.")

        password = token_urlsafe(18)
        hasher = PasswordHasher()
        year = d.today().year
        timestamp = d.now()
        ids = {}
        for person, email in zip(PEOPLE, emails, strict=True):
            user_id = d.create_account(db, date(year - person.age, 1, 1), email, hasher.hash(password))
            ids[person.username] = user_id
            db.execute("UPDATE accounts SET email_verified_at=%s WHERE id=%s", (timestamp, user_id))
            db.execute(
                """UPDATE profiles SET name=%s, city=%s, goal=%s, bio=%s, interests=%s, avatar=%s
                   WHERE user_id=%s""",
                (person.name, person.city, person.goal, person.bio, list(person.interests), person.avatar, user_id),
            )
            if person.photo:
                db.execute(
                    "INSERT INTO photos(owner_id, image) VALUES (%s, %s)",
                    (user_id, (d.DEMO_PHOTOS / person.photo).read_bytes()),
                )

        artem = ids["artem"]
        d.apply_reaction(db, ids["anya"], artem, "NORMAL", "LIKE", timestamp, source="FEED")
        seed_chat(
            db, artem, ids["denis"], "NORMAL",
            "Привет! Собираешь компанию на настолки в выходные?",
            "Привет! Да, в субботу встречаемся в кофейне в центре.",
            timestamp=timestamp - 3600,
        )
        seed_chat(
            db, artem, ids["lera"], "BLIND",
            "Привет! Какой фильм ты бы посоветовала на вечер?",
            "Привет! Давай сначала угадаем любимые жанры друг друга.",
            timestamp=timestamp - 1800,
        )
        sasha = ids["sasha"]
        approved_chat = seed_chat(
            db, artem, sasha, "BLIND",
            "Привет! Что ты слушаешь в последнее время?",
            "Привет! Много джаза. Кстати, я уже разрешил посмотреть моё фото.",
            timestamp=timestamp - 900,
        )
        db.execute(
            """INSERT INTO photo_requests(chat_id, requester, owner, photo_id, status, created_at, resolved_at)
               VALUES (%s, %s, %s, %s, 'APPROVED', %s, %s)""",
            (approved_chat, artem, sasha, d.profile(db, sasha)["photo_id"], timestamp - 960, timestamp - 900),
        )
    return password


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.parse_args()
    database = Database()
    try:
        database.open()
        password = seed_demo(database)
    except ValueError as error:
        parser.exit(1, f"{error}\n")
    finally:
        database.close()

    if password is None:
        print("Демоаккаунты уже существуют. Используйте пароль, выданный при первом запуске.")
        return
    print(f"Создано аккаунтов — {len(PEOPLE)}. Общий пароль — {password}")
    print(f"Вход для показа — artem{EMAIL_SUFFIX}")
    for person in PEOPLE[1:]:
        print(f"{person.name} — {person.username}{EMAIL_SUFFIX}")


if __name__ == "__main__":
    main()
