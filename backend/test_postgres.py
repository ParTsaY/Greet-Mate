import sqlite3
import tempfile
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
from datetime import date
from pathlib import Path
from unittest.mock import patch

from fastapi.testclient import TestClient

from . import db, domain
from .import_sqlite import import_sqlite
from .main import PASSWORDS, create_app
from .test_flow import PostgresTest


class MigrationTest(PostgresTest):
    def setUp(self):
        super().setUp()
        self.database = db.Database(self.dsn)
        self.database.open()
        self.addCleanup(self.database.close)
        self.directory = Path(self.enterContext(tempfile.TemporaryDirectory()))

    def legacy_database(self, version):
        path = self.directory / "legacy.sqlite3"
        with closing(sqlite3.connect(path)) as source, source:
            for migration in sorted(db.MIGRATIONS.parent.glob("*.sql"))[:version]:
                source.executescript(migration.read_text(encoding="utf-8"))
            source.execute(f"PRAGMA user_version={version}")
            source.executescript("""
                INSERT INTO accounts(id,email,birth_date,consent_version,consent_at) VALUES
                    (5,'one@example.org','2000-01-01','prototype-1',101),
                    (9,'two@example.org','2001-01-01','prototype-1',102);
                INSERT INTO profiles(user_id, interests) VALUES (5,'["Кино","Кофе"]'), (9,'[]');
                INSERT INTO reactions(actor,target,mode,action,updated_at) VALUES (5,9,'NORMAL','LIKE',103);
                INSERT INTO chats(id,low_user,high_user,mode) VALUES (8,5,9,'NORMAL');
                INSERT INTO messages VALUES (15,8,5,'previous','Привет 👋',105);
                INSERT INTO photos VALUES (7,5,x'00ffab');
                INSERT INTO photos VALUES (22,9,x'01');
                DELETE FROM photos WHERE id=22;
            """)
            if version >= 2:
                source.execute("""
                    INSERT INTO daily_recommendations(viewer_id,target_id,mode,filter_snapshot,issued_at,expires_at)
                    VALUES (5,9,'NORMAL','{"city":"Кондопога"}',100,86500)
                """)
            if version >= 3:
                source.executescript("""
                    UPDATE accounts SET email_verified_at=105 WHERE id=5;
                    UPDATE profiles SET visible=0 WHERE user_id=9;
                    INSERT INTO search_preferences VALUES (5,'NORMAL',NULL,20,35,'["Кино"]');
                    INSERT INTO notifications VALUES (17,9,8,'MESSAGE',15,105,NULL);
                    INSERT INTO message_reports(reporter_id,message_id,reason,created_at)
                        VALUES (9,15,'SPAM',106);
                """)
        return path

    def test_daily_migration_preserves_existing_reactions(self):
        path = self.legacy_database(1)
        import_sqlite(path, self.database)
        self.database.migrate()
        with self.database.transaction() as cursor:
            row = cursor.execute("SELECT actor,target,action,source FROM reactions").fetchone()
            self.assertEqual(tuple(row.values()), (5, 9, "LIKE", "FEED"))
            reads = cursor.execute("SELECT last_message_id FROM chat_reads").fetchall()
            self.assertEqual([r["last_message_id"] for r in reads], [15, 15])

    def test_import_daily_snapshot_and_legacy_history(self):
        import_sqlite(self.legacy_database(2), self.database)
        with self.database.transaction() as cursor:
            snapshot = cursor.execute("SELECT filter_snapshot FROM daily_recommendations").fetchone()
            self.assertEqual(snapshot["filter_snapshot"], {"city": "Кондопога"})
            self.assertEqual(cursor.execute("SELECT count(*) AS n FROM chat_reads").fetchone()["n"], 2)

    def test_import_foundations_and_continue_identities(self):
        path = self.legacy_database(3)
        before = path.read_bytes()
        counts = import_sqlite(path, self.database)
        self.assertEqual(path.read_bytes(), before)
        self.assertEqual(counts["message_reports"], 1)
        with self.assertRaisesRegex(ValueError, "пустая база"):
            import_sqlite(path, self.database)
        with self.database.transaction(write=True) as cursor:
            self.assertFalse(domain.profile(cursor, 9)["visible"])
            profile = domain.profile(cursor, 5)
            self.assertTrue(domain.verified(profile))
            self.assertEqual(profile["interests"], ["Кино", "Кофе"])
            self.assertEqual(domain.search_preferences(cursor, 5, "NORMAL")["tags"], ["Кино"])
            self.assertEqual(cursor.execute("SELECT image FROM photos").fetchone()["image"], bytes.fromhex("00ffab"))
            self.assertEqual(cursor.execute("SELECT text FROM messages").fetchone()["text"], "Привет 👋")
            self.assertIsNone(cursor.execute("SELECT 1 FROM chat_reads").fetchone())
            account = domain.create_account(cursor, date(2000, 1, 1), "new@example.org", None)
            self.assertEqual(account, 10)
            photo = cursor.execute("INSERT INTO photos(owner_id,image) VALUES (%s,%s) RETURNING id", (account, b"abc"))
            self.assertEqual(photo.fetchone()["id"], 23)

    def test_import_preserves_login_and_session(self):
        path = self.legacy_database(3)
        password = "legacy test password"
        token = "legacy-test-token"
        with closing(sqlite3.connect(path)) as source, source:
            source.execute("UPDATE accounts SET password_hash=? WHERE id=5", (PASSWORDS.hash(password),))
            source.execute("INSERT INTO sessions VALUES (?,5,?)", (domain.digest(token), domain.now() + 3600))
        import_sqlite(path, self.database)
        with TestClient(create_app(self.dsn)) as client:
            response = client.get("/api/v1/users/me", headers={"Authorization": f"Bearer {token}"})
            self.assertEqual(response.status_code, 200)
            self.assertEqual(response.json()["id"], "5")
            self.assertEqual(response.json()["birth_date"], "2000-01-01")
            login = client.post("/api/v1/auth/login", json={"email": "one@example.org", "password": password})
            self.assertEqual(login.status_code, 200)
            auth = {"Authorization": "Bearer " + login.json()["access_token"]}
            history = client.get("/api/v1/chats/8/messages", headers=auth)
            self.assertEqual(history.json()["items"][0]["text"], "Привет 👋")

    def test_failed_import_rolls_back_and_can_be_retried(self):
        path = self.legacy_database(3)
        with closing(sqlite3.connect(path)) as source, source:
            source.execute("UPDATE search_preferences SET tags='{}'")
        with self.assertRaisesRegex(ValueError, "список"):
            import_sqlite(path, self.database)
        with self.database.transaction() as cursor:
            self.assertIsNone(cursor.execute("SELECT 1 FROM accounts").fetchone())
        with closing(sqlite3.connect(path)) as source, source:
            source.execute("UPDATE search_preferences SET tags='[]'")
        self.assertEqual(import_sqlite(path, self.database)["accounts"], 2)

    def test_concurrent_migration_and_checksum(self):
        with ThreadPoolExecutor(max_workers=4) as workers:
            futures = [workers.submit(self.database.migrate) for _ in range(4)]
            for future in futures:
                future.result()
        with self.database.transaction() as cursor:
            versions = cursor.execute("SELECT version FROM schema_migrations ORDER BY version").fetchall()
            self.assertEqual([row["version"] for row in versions], [1, 2, 3, 4])
        for path in db.MIGRATIONS.glob("*.sql"):
            (self.directory / path.name).write_text(path.read_text(encoding="utf-8") + "\n", encoding="utf-8")
        with patch.object(db, "MIGRATIONS", self.directory), self.assertRaisesRegex(RuntimeError, "редакции"):
            self.database.migrate()
