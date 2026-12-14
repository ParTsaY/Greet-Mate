"""One-time, all-or-nothing import of a Greet & Mate SQLite database."""

import argparse
import json
import sqlite3
from contextlib import closing
from datetime import date
from pathlib import Path

from psycopg import sql
from psycopg.types.json import Jsonb

from .db import Database

# Dependency order for COPY with foreign keys enabled.
TABLES = {
    1: ("accounts", "profiles", "sessions", "photos", "reactions", "chats",
        "blind_pair_guards", "messages", "blocks", "photo_requests"),
    2: ("daily_recommendations",),
    3: ("account_codes", "search_preferences", "chat_reads", "notifications", "message_reports"),
}


def convert(column, value):
    if value is None:
        return None
    if column in {"is_demo", "visible", "unavailable"}:
        if value not in (0, 1):
            raise ValueError(f"Недопустимый флаг {column}")
        return bool(value)
    if column == "birth_date":
        return date.fromisoformat(value)
    if column in {"interests", "tags"}:
        tags = json.loads(value)
        if not isinstance(tags, list) or not all(isinstance(t, str) for t in tags):
            raise ValueError(f"Некорректный список {column}")
        return tags
    if column == "filter_snapshot":
        return Jsonb(json.loads(value))
    return value


def copy_table(source, db, table):
    # Table names come only from TABLES. SQLite column names are quoted for PostgreSQL.
    rows = source.execute(f'SELECT * FROM "{table}"')
    columns = [field[0] for field in rows.description]
    target = sql.Identifier(table)
    statement = sql.SQL("COPY {} ({}) FROM STDIN").format(
        target, sql.SQL(", ").join(map(sql.Identifier, columns)),
    )
    count = 0
    with db.copy(statement) as stream:
        for row in rows:
            stream.write_row([convert(key, value) for key, value in zip(columns, row)])
            count += 1
    actual = db.execute(sql.SQL("SELECT count(*) AS n FROM {}").format(target)).fetchone()["n"]
    if count != actual:
        raise RuntimeError(f"Расхождение количества записей в {table}")
    if "id" in columns:
        # Keep SQLite AUTOINCREMENT watermarks even when the last photo was deleted.
        previous = source.execute("SELECT seq FROM sqlite_sequence WHERE name=?", (table,)).fetchone()
        maximum = db.execute(sql.SQL("SELECT max(id) AS n FROM {}").format(target)).fetchone()["n"]
        next_id = max(maximum or 0, previous[0] if previous else 0) + 1
        db.execute(sql.SQL("ALTER TABLE {} ALTER COLUMN id RESTART WITH {}").format(
            target, sql.Literal(next_id),
        ))
    return count


def import_sqlite(path, database):
    uri = Path(path).resolve(strict=True).as_uri() + "?mode=ro"
    with closing(sqlite3.connect(uri, uri=True)) as source:
        source.execute("BEGIN")
        version = source.execute("PRAGMA user_version").fetchone()[0]
        if version not in TABLES:
            raise ValueError(f"Неподдерживаемая версия SQLite: {version}")
        if source.execute("PRAGMA foreign_key_check").fetchone():
            raise ValueError("Нарушена ссылочная целостность SQLite")
        database.migrate()
        with database.transaction(write=True) as db:
            tables = [table for group in TABLES.values() for table in group]
            identifiers = sql.SQL(", ").join(map(sql.Identifier, tables))
            db.execute(sql.SQL("LOCK TABLE {} IN ACCESS EXCLUSIVE MODE").format(identifiers))
            for table in tables:
                if db.execute(sql.SQL("SELECT 1 FROM {} LIMIT 1").format(sql.Identifier(table))).fetchone():
                    raise ValueError(f"Требуется пустая база PostgreSQL. В {table} уже есть данные.")
            counts = {}
            for introduced, group in TABLES.items():
                if introduced <= version:
                    for table in group:
                        counts[table] = copy_table(source, db, table)
            if version < 3:
                # Match migration 003: old history was already seen by both participants.
                db.execute("""
                    INSERT INTO chat_reads(user_id, chat_id, last_message_id)
                    SELECT participant, c.id, max(m.id)
                    FROM chats c JOIN messages m ON m.chat_id=c.id
                    CROSS JOIN LATERAL unnest(ARRAY[c.low_user, c.high_user]) AS participant
                    GROUP BY participant, c.id
                """)
            return counts


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path, help="Путь к исходной SQLite-базе")
    args = parser.parse_args()
    database = Database()
    try:
        database.open()
        counts = import_sqlite(args.source, database)
    finally:
        database.close()
    for table, count in counts.items():
        print(f"{table}: {count}")


if __name__ == "__main__":
    main()
