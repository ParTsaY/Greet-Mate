import os
from contextlib import contextmanager
from hashlib import sha256
from pathlib import Path

from psycopg.rows import dict_row
from psycopg_pool import ConnectionPool

MIGRATIONS = Path(__file__).parent / "migrations" / "postgresql"


class Database:
    def __init__(self, dsn=None):
        self.dsn = dsn
        self.pool = None

    def open(self):
        dsn = self.dsn or os.getenv("DATABASE_URL")
        if not dsn:
            raise RuntimeError("Укажите строку подключения PostgreSQL в DATABASE_URL.")
        self.pool = ConnectionPool(
            dsn, min_size=1, max_size=10, open=False, timeout=10,
            kwargs={"row_factory": dict_row, "connect_timeout": 5},
            check=ConnectionPool.check_connection,
        )
        self.pool.open(wait=True)

    def close(self):
        if self.pool is not None:
            self.pool.close()

    def migrate(self):
        with self.transaction(write=True) as db:
            # One migration runner per database, including on simultaneous worker startup.
            db.execute("SELECT pg_advisory_xact_lock(174732153, 1)")
            db.execute("""
                CREATE TABLE IF NOT EXISTS schema_migrations (
                    version INTEGER PRIMARY KEY,
                    filename TEXT NOT NULL,
                    checksum TEXT NOT NULL,
                    applied_at TIMESTAMPTZ NOT NULL DEFAULT now()
                )
            """)
            applied = db.execute("SELECT * FROM schema_migrations ORDER BY version").fetchall()
            scripts = sorted(MIGRATIONS.glob("*.sql"))
            if not scripts or len(applied) > len(scripts):
                raise RuntimeError("Версия схемы PostgreSQL несовместима с приложением.")
            for version, path in enumerate(scripts, start=1):
                if int(path.stem.split("_")[0]) != version:
                    raise RuntimeError(f"Неверный порядок миграций: {path.name}")
                sql = path.read_text(encoding="utf-8")
                checksum = sha256(sql.encode()).hexdigest()
                if version <= len(applied):
                    row = applied[version - 1]
                    if (row["version"], row["filename"], row["checksum"]) != (version, path.name, checksum):
                        raise RuntimeError(f"Миграция уже применена в другой редакции: {path.name}")
                    continue
                db.execute(sql)
                db.execute(
                    "INSERT INTO schema_migrations(version, filename, checksum) VALUES (%s, %s, %s)",
                    (version, path.name, checksum),
                )

    @contextmanager
    def transaction(self, write=False):
        with self.pool.connection() as connection, connection.cursor() as db:
            if not write:
                db.execute("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ, READ ONLY")
            yield db
