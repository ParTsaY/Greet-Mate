import io
import os
import unittest
from concurrent.futures import ThreadPoolExecutor
from datetime import date
from unittest.mock import patch
from uuid import uuid4

import psycopg
from psycopg import sql
from psycopg.conninfo import make_conninfo
from fastapi.testclient import TestClient
from PIL import Image

from . import accounts, domain
from .main import create_app


class PostgresTest(unittest.TestCase):
    def setUp(self):
        dsn = os.environ.get("GREET_TEST_DATABASE_URL")
        if not dsn:
            self.fail("Задайте GREET_TEST_DATABASE_URL для интеграционных тестов PostgreSQL.")
        schema = "greet_test_" + uuid4().hex
        admin = self.enterContext(psycopg.connect(dsn, autocommit=True))
        admin.execute(sql.SQL("CREATE SCHEMA {}").format(sql.Identifier(schema)))
        self.addCleanup(admin.execute, sql.SQL("DROP SCHEMA {} CASCADE").format(sql.Identifier(schema)))
        self.dsn = make_conninfo(dsn, options=f"-c search_path={schema}")


class FlowTest(PostgresTest):
    def setUp(self):
        super().setUp()
        app = create_app(self.dsn)
        self.client = self.enterContext(TestClient(app))
        self.db = app.state.db
        self.mail = {}
        self.enterContext(patch.object(accounts, "send_code", side_effect=self.deliver_test_code))

    def deliver_test_code(self, email, purpose, code):
        self.mail[email, purpose] = code
        return True

    def verify(self, email, auth):
        code = self.mail[email.casefold(), "VERIFY_EMAIL"]
        response = self.api("POST", "/auth/email/verify", headers=auth, json={"code": code})
        self.assertEqual(response.status_code, 204, response.text)

    def api(self, method, path, **kwargs):
        return self.client.request(method, f"/api/v1{path}", **kwargs)

    def account(self, name, city="Петрозаводск", goal="COMMUNICATION", *, interests=None):
        registered = self.api("POST", "/auth/register", json={
            "email": f"{name}@example.org", "password": "testing 12345",
            "birth_date": "2002-12-10", "consent": True, "rules_accepted": True,
        })
        self.assertEqual(registered.status_code, 201, registered.text)
        auth = {"Authorization": "Bearer " + registered.json()["access_token"]}
        self.verify(f"{name}@example.org", auth)
        draft = self.api("GET", "/users/me", headers=auth)
        profile = {
            "name": name, "city": city, "goal": goal, "bio": "Очень люблю пить кофе и читать книги.",
            "interests": interests if interests is not None else ["Кино", "Книги", "Кофе"], "avatar": "mint",
        }
        self.assertEqual(self.api("PATCH", "/users/me", headers=auth, json=profile).status_code, 428)
        saved = self.api("PATCH", "/users/me", headers={**auth, "If-Match": draft.headers["ETag"]}, json=profile)
        self.assertEqual(saved.status_code, 200, saved.text)
        self.assertEqual(saved.json()["status"], "ACTIVE")
        self.assertEqual(self.api("PATCH", "/users/me", headers={**auth, "If-Match": draft.headers["ETag"]},
                                  json=profile).status_code, 412)
        return (saved.json()["id"], auth)

    def photo(self, auth):
        photo = io.BytesIO()
        Image.new("RGB", (50, 60), "#6632ce").save(photo, "PNG")
        result = self.api("POST", "/users/me/photos", headers=auth,
                          files={"file": ("test.png", photo.getvalue(), "image/png")})
        self.assertEqual(result.status_code, 201, result.text)
        return result.json()["id"]

    def reaction(self, auth, target, mode="BLIND", action="LIKE"):
        return self.api("PUT", f"/users/{target}/reaction", headers=auth,
                        json={"mode": mode, "action_type": action})

    def daily_offer(self, auth, **filters):
        response = self.api("GET", "/daily-recommendation", headers=auth, params=filters)
        self.assertEqual(response.status_code, 200, response.text)
        self.assertEqual(response.headers["Cache-Control"], "no-store")
        return response.json()["recommendation"]

    def daily_reply(self, auth, offer, action="LIKE", **extra):
        return self.api("POST", f"/daily-recommendation/{offer['id']}/response", headers=auth,
                        json={"action_type": action, **extra})

    def change_goal(self, auth, goal):
        current = self.api("GET", "/users/me", headers=auth)
        fields = ("name", "city", "goal", "bio", "interests", "avatar")
        body = {key: current.json()[key] for key in fields}
        body["goal"] = goal
        edited = self.api("PATCH", "/users/me", headers={**auth, "If-Match": current.headers["ETag"]},
                          json=body)
        self.assertEqual(edited.status_code, 200, edited.text)

    def test_cookie_session_restores_and_logout_revokes_it(self):
        response = self.api("POST", "/auth/demo", headers={"X-Greet-Session": "cookie"})
        self.assertEqual(response.status_code, 201)
        cookie = response.headers["set-cookie"]
        self.assertIn("HttpOnly", cookie)
        self.assertIn("SameSite=strict", cookie)
        self.assertIn(f"Max-Age={domain.SESSION_LIFETIME}", cookie)
        token = response.json()["access_token"]
        self.assertEqual(self.api("GET", "/users/me").status_code, 200)
        switched = self.api("GET", "/users/me", headers={"X-Greet-Account": "999"})
        self.assertEqual(switched.json()["detail"]["code"], "SESSION_CHANGED")
        denied = self.api("PUT", "/users/me/visibility", json={"visible": False},
                          headers={"Origin": "https://another.example"})
        self.assertEqual(denied.status_code, 403)
        self.assertEqual(self.api("POST", "/auth/logout").status_code, 204)
        self.assertEqual(self.api("GET", "/users/me").status_code, 401)
        self.assertEqual(self.api("GET", "/users/me", headers={"Authorization": f"Bearer {token}"}).status_code, 401)

    def test_verification_code_expires_and_is_single_use(self):
        email = "verify@example.org"
        with patch.object(domain, "now", return_value=2_000_000_000) as clock:
            response = self.api("POST", "/auth/register", json={
                "email": email, "password": "testing 12345", "birth_date": "2002-12-10",
                "consent": True, "rules_accepted": True,
            })
            self.assertEqual(response.status_code, 201)
            auth = {"Authorization": "Bearer " + response.json()["access_token"]}
            self.assertEqual(self.api("GET", "/users/me", headers=auth).json()["status"], "EMAIL_UNVERIFIED")
            self.assertEqual(self.api("GET", "/recommendations", headers=auth).status_code, 403)
            self.assertEqual(self.api("POST", "/auth/email/resend", headers=auth).status_code, 429)
            old_code = self.mail[email, "VERIFY_EMAIL"]
            clock.return_value += accounts.CODE_LIFETIME
            self.assertEqual(self.api("POST", "/auth/email/verify", headers=auth,
                                      json={"code": old_code}).status_code, 422)
            self.assertEqual(self.api("POST", "/auth/email/resend", headers=auth).status_code, 200)
            self.verify(email, auth)
            self.assertEqual(self.api("GET", "/users/me", headers=auth).json()["status"], "ONBOARDING")
            self.assertEqual(self.api("POST", "/auth/email/verify", headers=auth,
                                      json={"code": self.mail[email, "VERIFY_EMAIL"]}).status_code, 422)

    def test_password_reset_revokes_existing_sessions(self):
        _, owner = self.account("Daria")
        known = {"email": "daria@example.org"}
        first = self.api("POST", "/auth/password-reset/request", json=known)
        absent = self.api("POST", "/auth/password-reset/request", json={"email": "absent@example.org"})
        self.assertEqual(first.status_code, 202)
        self.assertEqual(first.json(), absent.json())
        payload = {**known, "code": self.mail["daria@example.org", "RESET_PASSWORD"], "password": "new password 222"}
        self.assertEqual(self.api("POST", "/auth/password-reset/confirm", json=payload).status_code, 204)
        self.assertEqual(self.api("POST", "/auth/password-reset/confirm", json=payload).status_code, 422)
        self.assertEqual(self.api("GET", "/users/me", headers=owner).status_code, 401)
        self.assertEqual(self.api("POST", "/auth/login", json={**known, "password": "testing 12345"}).status_code, 401)
        self.assertEqual(self.api("POST", "/auth/login", json={**known, "password": payload["password"]}).status_code, 200)

    def test_profile_pause_and_account_deletion(self):
        owner_id, owner = self.account("Daria")
        partner_id, partner = self.account("Boris")
        _, searcher = self.account("Mila")
        photo_id = self.photo(owner)
        self.reaction(owner, partner_id, "NORMAL")
        chat_id = self.reaction(partner, owner_id, "NORMAL").json()["chat_id"]
        paused = self.api("PUT", "/users/me/visibility", headers=owner, json={"visible": False})
        self.assertEqual(paused.json()["status"], "PAUSED")
        self.assertEqual(self.api("GET", f"/users/{owner_id}/profile", headers=searcher).status_code, 404)
        self.assertEqual(self.api("GET", f"/chats/{chat_id}", headers=partner).status_code, 200)
        visible = self.api("PUT", "/users/me/visibility", headers=owner, json={"visible": True})
        self.assertEqual(visible.json()["status"], "ACTIVE")
        self.assertEqual(self.api("GET", f"/users/{owner_id}/profile", headers=searcher).status_code, 200)
        deleted = self.api("DELETE", "/users/me", headers=owner, json={"confirm": True, "password": "testing 12345"})
        self.assertEqual(deleted.status_code, 204, deleted.text)
        self.assertEqual(self.api("GET", "/users/me", headers=owner).status_code, 401)
        self.assertEqual(self.api("GET", f"/chats/{chat_id}", headers=partner).status_code, 404)
        self.assertEqual(self.api("GET", f"/media/photos/{photo_id}", headers=partner).status_code, 404)

    def test_search_preferences_persist_in_each_mode_and_apply_to_daily(self):
        _, viewer = self.account("Daria")
        distant, _ = self.account("Boris", city="Сортавала", interests=["Кино", "Кофе", "Музыка"])
        self.account("Mila", city="Сортавала", interests=["Готовка", "Походы", "Спорт"])
        local, _ = self.account("Anna")
        payload = {"city": "Сортавала", "min_age": 18, "max_age": 99, "tags": ["Кофе", "Дизайн"]}
        self.assertEqual(self.api("PUT", "/users/me/search-preferences/NORMAL", headers=viewer, json=payload).json(), payload)
        self.assertEqual(self.api("GET", "/users/me/search-preferences/NORMAL", headers=viewer).json(), payload)
        normal = self.api("GET", "/recommendations", headers=viewer).json()["items"]
        blind = self.api("GET", "/recommendations?mode=BLIND", headers=viewer).json()["items"]
        self.assertEqual([card["id"] for card in normal], [distant])
        self.assertEqual([card["id"] for card in blind], [local])
        self.assertEqual(self.daily_offer(viewer)["profile"]["id"], distant)
        self.assertEqual(self.reaction(viewer, distant, "NORMAL").status_code, 200)

    def test_inbox_and_chat_read_cursor_use_distinct_message_ids(self):
        actor_id, actor = self.account("Daria")
        other_id, other = self.account("Boris")
        _, stranger = self.account("Mila")
        self.reaction(actor, other_id, "NORMAL")
        chat_id = self.reaction(other, actor_id, "NORMAL").json()["chat_id"]
        first_inbox = self.api("GET", "/notifications", headers=other).json()
        self.assertEqual([event["kind"] for event in first_inbox["items"]], ["MATCH"])
        message = {"client_message_id": str(uuid4()), "text": "Привет!"}
        message_url = f"/chats/{chat_id}/messages"
        created = self.api("POST", message_url, headers=actor, json=message).json()
        self.assertEqual(self.api("POST", message_url, headers=actor, json=message).status_code, 200)
        latest = self.api("GET", f"/notifications?since={first_inbox['cursor']}", headers=other).json()
        self.assertEqual([event["kind"] for event in latest["items"]], ["MESSAGE"])
        self.assertEqual(self.api("GET", "/chats", headers=other).json()["items"][0]["unread_count"], 1)
        read_url = f"/chats/{chat_id}/read"
        self.assertEqual(self.api("PUT", read_url, headers=stranger, json={"message_id": created["id"]}).status_code, 404)
        self.assertEqual(self.api("PUT", read_url, headers=other, json={"message_id": created["id"]}).status_code, 204)
        self.assertEqual(self.api("GET", "/chats", headers=other).json()["unread_count"], 0)
        self.assertEqual(self.api("GET", "/notifications", headers=other).json()["unread_count"], 0)

    def test_report_queue_checks_membership_and_moderator_role(self):
        actor_id, actor = self.account("Daria")
        other_id, other = self.account("Boris")
        _, outsider = self.account("Mila")
        _, moderator = self.account("Mod")
        self.reaction(actor, other_id)
        chat_id = self.reaction(other, actor_id).json()["chat_id"]
        message = self.api("POST", f"/chats/{chat_id}/messages", headers=other, json={
            "text": "Пример сообщения для жалобы", "client_message_id": str(uuid4()),
        }).json()
        report_url = f"/messages/{message['id']}/report"
        details = {"reason": "SPAM", "comment": "Тест жалобы"}
        self.assertEqual(self.api("POST", report_url, headers=other, json=details).status_code, 404)
        self.assertEqual(self.api("POST", report_url, headers=outsider, json=details).status_code, 404)
        report = self.api("POST", report_url, headers=actor, json=details).json()
        self.assertEqual(self.api("POST", report_url, headers=actor, json=details).json(), report)
        with patch.dict("os.environ", {"GREET_MODERATOR_EMAILS": "mod@example.org"}):
            self.assertEqual(self.api("GET", "/moderation/reports", headers=actor).status_code, 403)
            queue = self.api("GET", "/moderation/reports", headers=moderator).json()["items"]
            self.assertEqual([item["id"] for item in queue], [report["id"]])
            self.assertEqual(queue[0]["text"], message["text"])
            reviewed = self.api("PATCH", f"/moderation/reports/{report['id']}", headers=moderator,
                                json={"status": "RESOLVED"})
            self.assertEqual(reviewed.json()["status"], "RESOLVED")
            self.assertEqual(self.api("GET", "/moderation/reports", headers=moderator).json()["items"], [])

    def test_daily_uses_feed_filters_and_keeps_original_offer(self):
        _, viewer = self.account("Daria")
        matching, _ = self.account("Boris")
        self.account("Igor", interests=["Книги", "Спорт", "Кино"])
        self.account("Nina", city="Сортавала")
        self.account("Mila", goal="ROMANTIC")
        offer = self.daily_offer(viewer, mode="BLIND", min_age=20, max_age=40, tag="Кофе")
        self.assertEqual(offer["profile"]["id"], matching)
        self.assertEqual(offer["mode"], "BLIND")
        self.assertEqual(offer["status"], "ACTIVE")
        self.assertNotIn("photo_id", offer["profile"])
        self.assertNotIn("avatar", offer["profile"])
        self.assertEqual(self.daily_offer(viewer, mode="NORMAL", tag="Спорт"), offer)
        with TestClient(create_app(self.dsn)) as reopened:
            response = reopened.get("/api/v1/daily-recommendation", headers=viewer)
        self.assertEqual(response.json()["recommendation"], offer)

    def test_empty_daily_does_not_consume_window(self):
        _, viewer = self.account("Daria")
        self.assertIsNone(self.daily_offer(viewer))
        target, _ = self.account("Boris")
        self.assertIsNone(self.daily_offer(viewer, min_age=98))
        self.assertIsNone(self.daily_offer(viewer, tag="Спорт"))
        with self.db.transaction() as db:
            self.assertEqual(db.execute("SELECT COUNT(*) AS n FROM daily_recommendations").fetchone()["n"], 0)
        self.assertEqual(self.daily_offer(viewer)["profile"]["id"], target)

    def test_daily_expires_at_exact_server_boundary(self):
        with patch.object(domain, "now", return_value=2_000_000_000) as clock:
            _, viewer = self.account("Daria")
            self.account("Boris")
            offer = self.daily_offer(viewer)
            self.assertEqual(offer["expires_at"], domain.iso(clock.return_value + domain.DAY))
            clock.return_value += domain.DAY - 1
            self.assertEqual(self.daily_offer(viewer)["id"], offer["id"])
            self.assertEqual(self.daily_reply(viewer, offer, "PASS").status_code, 200)
            clock.return_value += 1
            session = self.api("POST", "/auth/login", json={
                "email": "daria@example.org", "password": "testing 12345",
            })
            self.assertEqual(session.status_code, 200, session.text)
            viewer = {"Authorization": "Bearer " + session.json()["access_token"]}
            expired = self.daily_reply(viewer, offer, "PASS")
            self.assertEqual(expired.status_code, 409)
            self.assertEqual(expired.json()["detail"]["code"], "DAILY_EXPIRED")
            replacement = self.daily_offer(viewer, mode="BLIND")
            self.assertNotEqual(replacement["id"], offer["id"])
            self.assertEqual(replacement["issued_at"], offer["expires_at"])

    def test_daily_is_atomic_on_concurrent_issuance_and_response(self):
        viewer_id, viewer = self.account("Daria")
        target_id, _ = self.account("Boris")
        with ThreadPoolExecutor(max_workers=6) as workers:
            offers = list(workers.map(lambda _: self.daily_offer(viewer), range(8)))
            self.assertTrue(all(offer == offers[0] for offer in offers))
            actions = ["LIKE", "PASS"] * 4
            replies = list(workers.map(lambda action: self.daily_reply(viewer, offers[0], action), actions))
        winners = {action for action, reply in zip(actions, replies) if reply.status_code == 200}
        self.assertEqual(len(winners), 1)
        winner = winners.pop()
        successful = replies[actions.index(winner)].json()
        for action, reply in zip(actions, replies):
            if action == winner:
                self.assertEqual(reply.json(), successful)
            else:
                self.assertEqual(reply.status_code, 409)
                self.assertEqual(reply.json()["detail"]["code"], "ALREADY_RESPONDED")
        self.assertFalse(successful["is_match"])
        self.assertEqual(successful["source"], "DAILY")
        with self.db.transaction() as db:
            self.assertEqual(db.execute("SELECT COUNT(*) AS n FROM daily_recommendations").fetchone()["n"], 1)
            reaction = db.execute("SELECT actor,target,action,source FROM reactions").fetchone()
            self.assertEqual(tuple(reaction.values()), (int(viewer_id), int(target_id), winner, "DAILY"))

    def test_daily_matches_only_in_same_mode_and_preserves_retry_result(self):
        viewer_id, viewer = self.account("Daria")
        _, partner = self.account("Boris")
        offer = self.daily_offer(viewer, mode="BLIND")
        self.assertFalse(self.reaction(partner, viewer_id, "NORMAL").json()["is_match"])
        first = self.daily_reply(viewer, offer)
        self.assertEqual(first.status_code, 200, first.text)
        self.assertFalse(first.json()["is_match"])
        self.assertEqual(self.daily_offer(viewer)["status"], "RESPONDED")
        mutual = self.reaction(partner, viewer_id, "BLIND")
        self.assertTrue(mutual.json()["is_match"])
        self.assertEqual(self.daily_reply(viewer, offer).json(), first.json())
        chats = self.api("GET", "/chats", headers=viewer).json()["items"]
        self.assertEqual(len(chats), 1)
        self.assertEqual(chats[0]["id"], mutual.json()["chat_id"])

    def test_daily_like_reuses_mutual_match_and_checks_owner(self):
        viewer_id, viewer = self.account("Daria")
        _, partner = self.account("Boris")
        offer = self.daily_offer(viewer)
        self.assertEqual(self.daily_reply(partner, offer).status_code, 404)
        self.assertEqual(self.daily_reply(viewer, offer, source="FEED").status_code, 422)
        self.assertFalse(self.reaction(partner, viewer_id, "NORMAL").json()["is_match"])
        matched = self.daily_reply(viewer, offer)
        self.assertEqual(matched.status_code, 200, matched.text)
        self.assertTrue(matched.json()["is_match"])
        self.assertEqual(self.daily_reply(viewer, offer).json(), matched.json())
        chats = self.api("GET", "/chats", headers=viewer).json()["items"]
        self.assertEqual([chat["id"] for chat in chats], [matched.json()["chat_id"]])

    def test_daily_unavailable_after_goal_change_block_or_deletion(self):
        viewers = [self.account(name, city=city) for name, city in
                   zip(("Daria", "Mila", "Anya"), domain.CITIES)]
        targets = [self.account(name, city=city) for name, city in
                   zip(("Boris", "Igor", "Taras"), domain.CITIES)]
        for index, ((viewer_id, viewer), (target_id, target)) in enumerate(zip(viewers, targets)):
            with self.subTest(index=index):
                offer = self.daily_offer(viewer)
                self.assertEqual(offer["profile"]["id"], target_id)
                if index == 0:
                    self.change_goal(target, "ROMANTIC")
                    self.change_goal(target, "COMMUNICATION")
                elif index == 1:
                    self.assertEqual(self.api("PUT", f"/users/{viewer_id}/block", headers=target).status_code, 204)
                else:
                    with self.db.transaction(write=True) as db:
                        db.execute("DELETE FROM accounts WHERE id=%s", (target_id,))
                unavailable = self.daily_reply(viewer, offer)
                self.assertEqual(unavailable.status_code, 409)
                self.assertEqual(unavailable.json()["detail"]["code"], "DAILY_UNAVAILABLE")
                current = self.daily_offer(viewer, mode="BLIND")
                self.assertEqual(current["id"], offer["id"])
                self.assertEqual(current["status"], "UNAVAILABLE")
                self.assertIsNone(current["profile"])

    def test_mutual_match_message_and_persistence(self):
        first, a = self.account("Anna")
        second, b = self.account("Boris")
        _, stranger = self.account("Cara", city="Сортавала")
        feed = self.api("GET", "/recommendations?mode=NORMAL", headers=a).json()
        self.assertEqual([item["id"] for item in feed["items"]], [second])
        self.assertFalse(self.api("GET", "/recommendations?tag=Спорт", headers=a).json()["items"])
        with ThreadPoolExecutor(max_workers=4) as workers:
            results = list(workers.map(
                lambda pair: self.reaction(pair[0], pair[1], "NORMAL"), [(a, second), (b, first)] * 4,
            ))
        self.assertTrue(all(result.status_code == 200 for result in results))
        ids = {result.json()["chat_id"] for result in results} - {None}
        self.assertEqual(len(ids), 1)
        chat = ids.pop()
        self.assertEqual(len(self.api("GET", "/chats", headers=a).json()["items"]), 1)
        path = f"/chats/{chat}/messages"
        self.assertEqual(self.api("GET", path, headers=stranger).status_code, 404)
        suggestions = self.api("GET", f"/chats/{chat}/suggestions", headers=a)
        self.assertEqual(suggestions.status_code, 200, suggestions.text)
        self.assertEqual(len(suggestions.json()["items"]), 3)
        self.assertEqual(self.api("GET", path, headers=a).json()["items"], [])
        payload = {"text": "Привет!\nКак дела?", "client_message_id": str(uuid4())}
        self.assertEqual(self.api("POST", path, headers=a, json=payload).status_code, 201)
        self.assertEqual(self.api("POST", path, headers=a, json=payload).status_code, 200)
        conflicting = {**payload, "text": "Новый текст"}
        self.assertEqual(self.api("POST", path, headers=a, json=conflicting).status_code, 409)
        with TestClient(create_app(self.dsn)) as reopened:
            history = reopened.get(f"/api/v1{path}", headers=b).json()["items"]
        self.assertEqual([message["text"] for message in history], [payload["text"]])

    def test_concurrent_messages_and_profile_edits(self):
        first, a = self.account("Anna")
        second, b = self.account("Boris")
        self.reaction(a, second, "NORMAL")
        chat = self.reaction(b, first, "NORMAL").json()["chat_id"]
        path = f"/chats/{chat}/messages"
        payload = {"text": "Один ответ", "client_message_id": str(uuid4())}
        with ThreadPoolExecutor(max_workers=4) as workers:
            responses = list(workers.map(lambda _: self.api("POST", path, headers=a, json=payload), range(6)))
        self.assertEqual(sorted(r.status_code for r in responses), [200] * 5 + [201])
        self.assertEqual(len({r.json()["id"] for r in responses}), 1)
        self.assertEqual(self.api("GET", "/chats", headers=b).json()["unread_count"], 1)
        notices = self.api("GET", "/notifications", headers=b).json()["items"]
        self.assertEqual([item["kind"] for item in notices], ["MESSAGE", "MATCH"])

        current = self.api("GET", "/users/me", headers=a)
        fields = ("name", "city", "goal", "bio", "interests", "avatar")
        profile = {field: current.json()[field] for field in fields}
        headers = {**a, "If-Match": current.headers["ETag"]}

        def rename(name):
            return self.api("PATCH", "/users/me", headers=headers, json={**profile, "name": name})

        with ThreadPoolExecutor(max_workers=2) as workers:
            edits = list(workers.map(rename, ["Аня", "Анна"]))
        self.assertEqual(sorted(r.status_code for r in edits), [200, 412])
        saved = next(r.json()["name"] for r in edits if r.status_code == 200)
        self.assertEqual(self.api("GET", "/users/me", headers=a).json()["name"], saved)

    def test_chat_order_and_history_cursor(self):
        first, a = self.account("Anna")
        second, b = self.account("Boris")
        for mode in ("NORMAL", "BLIND"):
            self.reaction(a, second, mode)
            match = self.reaction(b, first, mode).json()
            if mode == "NORMAL":
                chat = match["chat_id"]
        path = f"/chats/{chat}/messages"
        with self.db.transaction(write=True) as db:
            db.executemany(
                "INSERT INTO messages(chat_id, sender_id, client_message_id, text, sent_at) VALUES (%s,%s,%s,%s,%s)",
                [(int(chat), int(first), str(uuid4()), str(index), domain.now()) for index in range(32)],
            )
        items = self.api("GET", "/chats", headers=b).json()["items"]
        self.assertEqual([item["mode"] for item in items], ["NORMAL", "BLIND"])
        self.assertEqual(items[0]["last_message"], "31")
        self.assertIsNone(items[1]["last_message"])
        page = self.api("GET", path, headers=b).json()
        self.assertTrue(page["has_more"])
        before = page["items"][0]["id"]
        previous = self.api("GET", path, headers=b, params={"before_message_id": before}).json()
        self.assertFalse(previous["has_more"])
        self.assertEqual([item["text"] for item in previous["items"]], ["0", "1"])

    def test_blind_photo_grant_revoke_replace_block(self):
        first, a = self.account("Anna")
        second, b = self.account("Boris")
        third, stranger = self.account("Cara")
        photo = self.photo(b)
        invalid = self.api("POST", "/users/me/photos", headers=b,
                           files={"file": ("fake.png", b"not-an-image", "image/png")})
        self.assertEqual(invalid.status_code, 422)
        normal = f"/media/photos/{photo}"
        self.assertEqual(self.api("GET", normal, headers=a).status_code, 200)
        self.assertEqual(self.api("GET", normal, headers=a).headers["Cache-Control"], "private, no-store")
        self.assertEqual(self.api("GET", normal).status_code, 401)
        self.assertEqual(self.reaction(a, second).status_code, 200)
        self.assertEqual(self.api("GET", normal, headers=a).status_code, 404)
        self.assertEqual(self.api("GET", f"/users/{second}/profile", headers=a).status_code, 404)
        hidden = self.api("GET", f"/users/{second}/profile?mode=BLIND", headers=a).json()
        self.assertNotIn("avatar", hidden)
        self.assertNotIn("photo_id", hidden)
        chat = self.reaction(b, first).json()["chat_id"]
        path = f"/chats/{chat}/photo-requests"
        request = self.api("POST", path, headers=a, json={"owner_user_id": second})
        request_id = request.json()["id"]
        self.assertEqual(request.status_code, 201, request.text)
        self.assertEqual(self.api("POST", path, headers=a, json={"owner_user_id": second}).status_code, 200)
        decision = f"/photo-requests/{request_id}"
        blind = f"{normal}?mode=BLIND&chat_id={chat}"
        self.assertEqual(self.api("GET", blind, headers=a).status_code, 404)
        self.assertEqual(self.api("PATCH", decision, headers=a, json={"status": "APPROVED"}).status_code, 404)
        self.assertEqual(self.api("PATCH", decision, headers=b, json={"status": "APPROVED"}).status_code, 200)
        self.assertEqual(self.api("GET", blind, headers=a).status_code, 200)
        self.assertEqual(self.api("GET", blind, headers=stranger).status_code, 404, third)
        self.assertEqual(self.api("PATCH", decision, headers=b, json={"status": "REVOKED"}).status_code, 200)
        self.assertEqual(self.api("GET", blind, headers=a).status_code, 404)
        repeat = self.api("POST", path, headers=a, json={"owner_user_id": second}).json()["id"]
        self.api("PATCH", f"/photo-requests/{repeat}", headers=b, json={"status": "APPROVED"})
        replacement = self.photo(b)
        self.assertNotEqual(photo, replacement)
        self.assertEqual(self.api("GET", blind, headers=a).status_code, 404)
        self.assertEqual(self.api("GET", f"/media/photos/{replacement}?mode=BLIND&chat_id={chat}",
                                  headers=a).status_code, 404)
        self.assertEqual(self.api("PUT", f"/users/{second}/block", headers=a).status_code, 204)
        self.assertTrue(self.api("GET", f"/chats/{chat}", headers=b).json()["closed"])
        self.assertEqual(self.api("POST", f"/chats/{chat}/messages", headers=b, json={
            "text": "привет", "client_message_id": str(uuid4()),
        }).status_code, 409)


    def test_recommendations_rank_by_overlap_and_filter_by_city_and_goal(self):
        _, auth = self.account("Артём", interests=["Кино", "Настолки", "Походы"])
        one, _ = self.account("Миша", interests=["Кино", "Дизайн", "Музыка"])
        two, _ = self.account("Лера", interests=["Кино", "Походы", "Музыка"])
        first, _ = self.account("Аня", interests=["Кино", "Настолки", "Походы", "Кофе"])
        self.account("Борис", city="Сортавала", interests=["Кино", "Настолки", "Походы"])
        self.account("Денис", goal="ROMANTIC", interests=["Кино", "Настолки", "Походы"])

        for mode in ("NORMAL", "BLIND"):
            with self.subTest(mode=mode):
                result = self.api("GET", f"/recommendations?mode={mode}", headers=auth)
                self.assertEqual(result.status_code, 200, result.text)
                self.assertEqual([item["id"] for item in result.json()["items"]], [first, two, one])

    def test_match_requires_mutual_likes_in_same_mode(self):
        first, a = self.account("Artem")
        second, b = self.account("Anna")

        for auth, target, mode in ((a, second, "NORMAL"), (b, first, "BLIND")):
            result = self.reaction(auth, target, mode)
            self.assertEqual(result.status_code, 200, result.text)
            self.assertFalse(result.json()["is_match"])
            self.assertIsNone(result.json()["chat_id"])
            self.assertEqual(self.api("GET", "/chats", headers=auth).json()["items"], [])

        result = self.reaction(a, second, "BLIND")
        self.assertEqual(result.status_code, 200, result.text)
        self.assertTrue(result.json()["is_match"])
        chat = result.json()["chat_id"]
        for auth in (a, b):
            self.assertEqual([item["id"] for item in self.api("GET", "/chats", headers=auth).json()["items"]],
                             [chat])

        path = f"/chats/{chat}/messages"
        for auth, message in ((a, "Привет! Тоже любишь настолки?"), (b, "Да, играю на выходных.")):
            result = self.api("POST", path, headers=auth, json={
                "text": message, "client_message_id": str(uuid4()),
            })
            self.assertEqual(result.status_code, 201, result.text)
        history = self.api("GET", path, headers=a).json()["items"]
        self.assertEqual([item["text"] for item in history],
                         ["Привет! Тоже любишь настолки?", "Да, играю на выходных."])

    def test_registration_age_boundaries(self):
        with patch.object(domain, "today", return_value=date(2026, 12, 11)):
            cases = (
                ("2008-12-12", 422),
                ("2008-12-11", 201),
                ("1927-12-11", 201),
                ("1926-12-11", 422),
            )
            for birth_date, expected in cases:
                with self.subTest(birth_date=birth_date):
                    result = self.api("POST", "/auth/register", json={
                        "email": f"birthday-{birth_date}@example.org", "password": "testing 12345",
                        "birth_date": birth_date, "consent": True, "rules_accepted": True,
                    })
                    self.assertEqual(result.status_code, expected, result.text)

    def test_blind_photo_stays_private_after_rejection_and_chat_closure(self):
        first, a = self.account("Artem")
        second, b = self.account("Anna")
        photo = self.photo(b)
        self.assertEqual(self.reaction(a, second).status_code, 200)
        result = self.reaction(b, first)
        self.assertEqual(result.status_code, 200, result.text)
        chat = result.json()["chat_id"]
        url = f"/media/photos/{photo}?mode=BLIND&chat_id={chat}"
        path = f"/chats/{chat}/photo-requests"
        payload = {"owner_user_id": second}

        self.assertEqual(self.api("GET", url, headers=a).status_code, 404)
        request = self.api("POST", path, headers=a, json=payload)
        self.assertEqual(request.status_code, 201, request.text)
        decision = f"/photo-requests/{request.json()['id']}"
        self.assertEqual(self.api("PATCH", decision, headers=b, json={"status": "REJECTED"}).status_code, 200)
        self.assertEqual(self.api("GET", url, headers=a).status_code, 404)
        retry = self.api("POST", path, headers=a, json=payload)
        self.assertEqual(retry.status_code, 409)
        self.assertEqual(retry.json()["detail"]["code"], "PHOTO_COOLDOWN")

        after_cooldown = domain.now() + domain.DAY
        with patch.object(domain, "now", return_value=after_cooldown):
            refreshed = []
            for name in ("Artem", "Anna"):
                login = self.api("POST", "/auth/login", json={
                    "email": f"{name}@example.org", "password": "testing 12345",
                })
                self.assertEqual(login.status_code, 200, login.text)
                refreshed.append({"Authorization": "Bearer " + login.json()["access_token"]})
            a, b = refreshed
            request = self.api("POST", path, headers=a, json=payload)
            self.assertEqual(request.status_code, 201, request.text)
            decision = f"/photo-requests/{request.json()['id']}"
            self.assertEqual(self.api("PATCH", decision, headers=b, json={"status": "APPROVED"}).status_code, 200)
            self.assertEqual(self.api("GET", url, headers=a).status_code, 200)
            self.assertEqual(self.api("DELETE", f"/matches/{chat}", headers=a).status_code, 204)
            self.assertEqual(self.api("GET", url, headers=a).status_code, 404)



    def test_account_login_logout_and_duplicate_email(self):
        account_id, registration_auth = self.account("Artem")
        credentials = {"email": " ARTEM@EXAMPLE.ORG ", "password": "testing 12345"}

        duplicate = self.api("POST", "/auth/register", json={
            **credentials, "birth_date": "2002-12-10", "consent": True, "rules_accepted": True,
        })
        self.assertEqual(duplicate.status_code, 409, duplicate.text)
        wrong_password = self.api("POST", "/auth/login", json={**credentials, "password": "wrong password"})
        self.assertEqual(wrong_password.status_code, 401, wrong_password.text)

        login = self.api("POST", "/auth/login", json=credentials)
        self.assertEqual(login.status_code, 200, login.text)
        auth = {"Authorization": "Bearer " + login.json()["access_token"]}
        self.assertEqual(self.api("GET", "/users/me", headers=auth).json()["id"], account_id)
        self.assertEqual(self.api("POST", "/auth/logout", headers=auth).status_code, 204)
        self.assertEqual(self.api("GET", "/users/me", headers=auth).status_code, 401)
        self.assertEqual(self.api("GET", "/users/me", headers=registration_auth).status_code, 200)

    def test_draft_profile_is_excluded_until_published(self):
        _, auth = self.account("Artem")
        registration = self.api("POST", "/auth/register", json={
            "email": "anna@example.org", "password": "testing 12345",
            "birth_date": "2002-12-10", "consent": True, "rules_accepted": True,
        })
        self.assertEqual(registration.status_code, 201, registration.text)
        anna = {"Authorization": "Bearer " + registration.json()["access_token"]}
        email = self.api("GET", "/users/me", headers=anna).json()["email"]
        self.verify(email, anna)
        draft = self.api("GET", "/users/me", headers=anna)
        self.assertEqual(draft.json()["status"], "ONBOARDING")
        self.assertEqual(draft.json()["completion"], 40)
        self.assertCountEqual(draft.json()["completion_tasks"], ["name", "city", "bio", "interests"])
        self.assertEqual(self.api("GET", "/recommendations", headers=anna).status_code, 403)
        self.assertEqual(self.api("GET", "/recommendations", headers=auth).json()["items"], [])

        profile = self.api("PATCH", "/users/me", headers={**anna, "If-Match": draft.headers["ETag"]}, json={
            "name": "Аня", "city": "Петрозаводск", "goal": "COMMUNICATION",
            "bio": "Люблю кино и долгие прогулки по городу.",
            "interests": ["Кино", "Книги", "Кофе"], "avatar": "peach",
        })
        self.assertEqual(profile.status_code, 200, profile.text)
        self.assertEqual(profile.json()["status"], "ACTIVE")
        self.assertEqual(profile.json()["completion"], 90)
        self.assertEqual(profile.json()["completion_tasks"], [])
        cards = self.api("GET", "/recommendations", headers=auth).json()["items"]
        self.assertEqual([card["id"] for card in cards], [profile.json()["id"]])
        self.assertEqual(cards[0]["avatar"], "peach")
        self.assertIsNone(cards[0]["photo_id"])

    def test_pass_is_mode_specific_and_block_hides_candidate(self):
        _, auth = self.account("Artem")
        candidate, other = self.account("Anna")

        age = self.api("GET", "/users/me", headers=other).json()["age"]
        narrow = self.api("GET", f"/recommendations?min_age={age + 1}", headers=auth)
        self.assertEqual(narrow.status_code, 200, narrow.text)
        self.assertEqual(narrow.json()["items"], [])
        self.assertEqual(self.api("GET", "/recommendations?min_age=30&max_age=20", headers=auth).status_code, 422)
        self.assertEqual(self.reaction(auth, candidate, "NORMAL", "PASS").status_code, 200)
        self.assertEqual(self.api("GET", "/recommendations?mode=NORMAL", headers=auth).json()["items"], [])
        blind = self.api("GET", "/recommendations?mode=BLIND&tag=Кино", headers=auth)
        self.assertEqual(blind.status_code, 200, blind.text)
        self.assertEqual([item["id"] for item in blind.json()["items"]], [candidate])
        self.assertEqual(self.api("PUT", f"/users/{candidate}/block", headers=auth).status_code, 204)
        self.assertEqual(self.api("GET", "/recommendations?mode=BLIND", headers=auth).json()["items"], [])
        self.assertEqual(self.reaction(auth, candidate, "BLIND").status_code, 404)

    def test_delete_photo_restores_avatar_and_revokes_grant(self):
        first, a = self.account("Artem")
        second, b = self.account("Anna")
        photo = self.photo(b)
        self.assertEqual(self.reaction(a, second).status_code, 200)
        matched = self.reaction(b, first)
        self.assertEqual(matched.status_code, 200, matched.text)
        chat = matched.json()["chat_id"]
        request = self.api("POST", f"/chats/{chat}/photo-requests", headers=a, json={"owner_user_id": second})
        self.assertEqual(request.status_code, 201, request.text)
        decision = f"/photo-requests/{request.json()['id']}"
        self.assertEqual(self.api("PATCH", decision, headers=b, json={"status": "APPROVED"}).status_code, 200)
        media = f"/media/photos/{photo}?mode=BLIND&chat_id={chat}"
        self.assertEqual(self.api("GET", media, headers=a).status_code, 200)
        self.assertEqual(self.api("DELETE", "/users/me/photos", headers=b).status_code, 204)
        self.assertEqual(self.api("GET", media, headers=a).status_code, 404)
        profile = self.api("GET", "/users/me", headers=b).json()
        self.assertIsNone(profile["photo_id"])
        self.assertEqual(profile["avatar"], "mint")
        self.assertEqual(profile["status"], "ACTIVE")


    def test_demo_isolated_and_adult_registration(self):
        result = self.api("POST", "/auth/register", json={
            "email": "young@example.org", "password": "testing 12345",
            "birth_date": domain.today().isoformat(), "consent": True, "rules_accepted": True,
        })
        self.assertEqual(result.status_code, 422)
        a = {"Authorization": "Bearer " + self.api("POST", "/auth/demo").json()["access_token"]}
        b = {"Authorization": "Bearer " + self.api("POST", "/auth/demo").json()["access_token"]}
        _, real = self.account("Anna")
        people = self.api("GET", "/recommendations", headers=a).json()["items"]
        self.assertEqual(len(people), 4)
        target = people[0]["id"]
        self.assertEqual(self.api("GET", f"/users/{target}/profile", headers=b).status_code, 404)
        self.assertFalse(self.api("GET", "/recommendations", headers=real).json()["items"])
        matched = self.reaction(a, target, "NORMAL").json()
        self.assertTrue(matched["is_match"])
        path = f"/chats/{matched['chat_id']}/messages"
        self.assertFalse(self.api("GET", path, headers=a).json()["items"])
        self.api("POST", path, headers=a, json={"text": "привет", "client_message_id": str(uuid4())})
        self.assertEqual(len(self.api("GET", path, headers=a).json()["items"]), 2)
        another = self.api("POST", path, headers=a, json={"text": "Расскажи о себе", "client_message_id": str(uuid4())})
        self.assertEqual(another.status_code, 201, another.text)
        self.assertEqual(len(self.api("GET", path, headers=a).json()["items"]), 3)


if __name__ == "__main__":
    unittest.main()
