import io
import sqlite3
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from datetime import date
from pathlib import Path
from unittest.mock import patch
from uuid import uuid4

from fastapi.testclient import TestClient
from PIL import Image

from . import domain
from .db import MIGRATIONS, Database
from .main import create_app


class FlowTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.path = Path(directory.name) / "test.sqlite3"
        self.client = self.enterContext(TestClient(create_app(self.path)))

    def api(self, method, path, **kwargs):
        return self.client.request(method, f"/api/v1{path}", **kwargs)

    def account(self, name, city="Петрозаводск", goal="COMMUNICATION", *, interests=None):
        registered = self.api("POST", "/auth/register", json={
            "email": f"{name}@example.org", "password": "testing 12345",
            "birth_date": "2002-12-10", "consent": True, "rules_accepted": True,
        })
        self.assertEqual(registered.status_code, 201, registered.text)
        auth = {"Authorization": "Bearer " + registered.json()["access_token"]}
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
        with TestClient(create_app(self.path)) as reopened:
            response = reopened.get("/api/v1/daily-recommendation", headers=viewer)
        self.assertEqual(response.json()["recommendation"], offer)

    def test_empty_daily_does_not_consume_window(self):
        _, viewer = self.account("Daria")
        self.assertIsNone(self.daily_offer(viewer))
        target, _ = self.account("Boris")
        self.assertIsNone(self.daily_offer(viewer, min_age=98))
        self.assertIsNone(self.daily_offer(viewer, tag="Спорт"))
        with Database(self.path).transaction() as db:
            self.assertEqual(db.execute("SELECT COUNT(*) FROM daily_recommendations").fetchone()[0], 0)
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
        with Database(self.path).transaction() as db:
            self.assertEqual(db.execute("SELECT COUNT(*) FROM daily_recommendations").fetchone()[0], 1)
            reaction = db.execute("SELECT actor,target,action,source FROM reactions").fetchone()
            self.assertEqual(tuple(reaction), (int(viewer_id), int(target_id), winner, "DAILY"))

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
                    with Database(self.path).transaction(write=True) as db:
                        db.execute("DELETE FROM accounts WHERE id=?", (target_id,))
                unavailable = self.daily_reply(viewer, offer)
                self.assertEqual(unavailable.status_code, 409)
                self.assertEqual(unavailable.json()["detail"]["code"], "DAILY_UNAVAILABLE")
                current = self.daily_offer(viewer, mode="BLIND")
                self.assertEqual(current["id"], offer["id"])
                self.assertEqual(current["status"], "UNAVAILABLE")
                self.assertIsNone(current["profile"])

    def test_daily_migration_preserves_existing_reactions(self):
        old_path = self.path.with_name("old.sqlite3")
        database = Database(old_path)
        connection = sqlite3.connect(old_path)
        try:
            connection.executescript((MIGRATIONS / "001_initial.sql").read_text(encoding="utf-8"))
            connection.execute("PRAGMA user_version=1")
            a = domain.create_account(connection, date(2000, 1, 1), "one@example.org", None)
            b = domain.create_account(connection, date(2000, 1, 1), "two@example.org", None)
            connection.execute("INSERT INTO reactions VALUES (?,?, 'NORMAL','LIKE',?)", (a, b, domain.now()))
            connection.commit()
        finally:
            connection.close()
        database.migrate()
        database.migrate()
        with database.transaction() as migrated:
            self.assertEqual(migrated.execute("PRAGMA user_version").fetchone()[0], 2)
            row = migrated.execute("SELECT actor,target,action,source FROM reactions").fetchone()
            self.assertEqual(tuple(row), (a, b, "LIKE", "FEED"))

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
        with TestClient(create_app(self.path)) as reopened:
            history = reopened.get(f"/api/v1{path}", headers=b).json()["items"]
        self.assertEqual([message["text"] for message in history], [payload["text"]])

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
