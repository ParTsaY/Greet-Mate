import os
import sqlite3
from contextlib import closing, contextmanager
from pathlib import Path

MIGRATIONS = Path(__file__).parent / "migrations"


class Database:
    def __init__(self, path=None):
        self.path = Path(path or os.getenv("GREET_DB", "data/greet.sqlite3")).resolve()

    def connect(self):
        connection = sqlite3.connect(self.path, timeout=10)
        connection.row_factory = sqlite3.Row
        connection.execute("PRAGMA foreign_keys = ON")
        return connection

    def migrate(self):
        self.path.parent.mkdir(parents=True, exist_ok=True)
        with closing(self.connect()) as connection:
            connection.execute("PRAGMA journal_mode = WAL")
        with self.transaction(write=True) as connection:
            version = connection.execute("PRAGMA user_version").fetchone()[0]
            for migration in sorted(MIGRATIONS.glob("*.sql")):
                next_version = int(migration.stem.split("_")[0])
                if next_version > version:
                    # executescript would commit before running the migration.
                    statement = ""
                    for line in migration.read_text(encoding="utf-8").splitlines(keepends=True):
                        statement += line
                        if sqlite3.complete_statement(statement):
                            connection.execute(statement)
                            statement = ""
                    if statement.strip():
                        raise ValueError(f"Incomplete SQL statement in {migration.name}")
                    connection.execute(f"PRAGMA user_version = {next_version}")

    @contextmanager
    def transaction(self, write=False):
        connection = self.connect()
        try:
            connection.execute("BEGIN IMMEDIATE" if write else "BEGIN")
            try:
                yield connection
            except BaseException:
                connection.rollback()
                raise
            else:
                connection.commit()
        finally:
            connection.close()
