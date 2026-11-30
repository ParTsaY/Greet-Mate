import io
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from uuid import uuid4

from fastapi.testclient import TestClient
from PIL import Image

from . import domain
from .main import create_app


class FlowTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.path = Path(directory.name) / "test.sqlite3"
        self.client = self.enterContext(TestClient(create_app(self.path)))

    def api(self, method, path, **kwargs):
        return self.client.request(method, f"/api/v1{path}", **kwargs)

    def account(self, name, city="Петрозаводск", goal="COMMUNICATION"):
        registered = self.api("POST", "/auth/register", json={
            "email": f"{name}@example.org", "password": "testing 12345",
            "birth_date": "2002-12-10", "consent": True, "rules_accepted": True,
        })
        self.assertEqual(registered.status_code, 201, registered.text)
        auth = {"Authorization": "Bearer " + registered.json()["access_token"]}
        draft = self.api("GET", "/users/me", headers=auth)
        profile = {
            "name": name, "city": city, "goal": goal, "bio": "Очень люблю пить кофе и читать книги.",
            "interests": ["Кино", "Книги", "Кофе"], "avatar": "mint",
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


if __name__ == "__main__":
    unittest.main()
