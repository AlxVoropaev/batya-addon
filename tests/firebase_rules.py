"""Run with firebase emulators:exec --project demo-batya-rules --only auth,database 'python3 tests/firebase_rules.py'."""

import json
import os
import unittest
from urllib.error import HTTPError
from urllib.parse import urlencode
from urllib.request import Request, urlopen
from uuid import uuid4


def emulator_host(variable):
    host = os.environ[variable]
    if host.split(":")[0] not in {"localhost", "127.0.0.1"}:
        raise ValueError(f"{variable} must point to a loopback emulator")
    return host


def request(method, url, data=None):
    payload = None if method == "GET" else json.dumps(data).encode()
    req = Request(url, data=payload, method=method, headers={"Content-Type": "application/json"})
    try:
        with urlopen(req, timeout=10) as response:
            return response.status, json.load(response)
    except HTTPError as error:
        with error:
            return error.code, json.load(error)


def account():
    host = emulator_host("FIREBASE_AUTH_EMULATOR_HOST")
    status, user = request("POST", f"http://{host}/identitytoolkit.googleapis.com/v1/accounts:signUp?key=demo", {
        "email": f"{uuid4()}@example.test", "password": "testing-only", "returnSecureToken": True,
    })
    assert status == 200, user
    return user["localId"], user["idToken"]


class FamilyRules(unittest.TestCase):
    def setUp(self):
        self.parent, self.owner = account()
        self.child, self.member = account()
        self.other, self.stranger = account()
        self.device = "devices/" + self.child
        self.visit = "visits/" + self.child + "/v1"
        self.event = {"url": "https://example.org/topic", "blocked": False, "timestamp": 1700000000000}
        self.check(self.owner, "PATCH", "", 200, {
            "settings": {"debugEnabled": False, "blockedPatterns": ["example.org"]},
            "members/" + self.child: True, self.device: {"name": "Laptop"},
        })

    def check(self, token, method, path, expected, value=None):
        host = emulator_host("FIREBASE_DATABASE_EMULATOR_HOST")
        query = {"ns": "demo-batya-rules-default-rtdb"}
        if token:
            query["auth"] = token
        path = f"families/{self.parent}/{path}".rstrip("/")
        status, body = request(method, f"http://{host}/{path}.json?{urlencode(query)}", value)
        self.assertEqual(status, expected, (method, path, body))
        return body

    def test_visibility_and_pairing(self):
        self.check(self.owner, "GET", "", 200)
        for token in [self.stranger, None]:
            for path in ["", "settings", self.device, self.visit]:
                self.check(token, "GET", path, 401)
        self.check(self.member, "GET", "settings", 200)
        self.check(self.member, "GET", self.device, 200)
        for path in ["", "members", "devices", "devices/" + self.other, self.visit]:
            self.check(self.member, "GET", path, 401)
        self.check(self.stranger, "PUT", "members/" + self.other, 401, True)
        self.check(self.member, "PUT", "settings/debugEnabled", 401, True)
        self.check(self.owner, "DELETE", "members/" + self.child, 200)
        self.check(self.member, "GET", "settings", 401)
        self.check(self.member, "GET", self.device, 401)
        self.check(self.member, "PUT", self.visit, 401, self.event)

    def test_history(self):
        self.check(self.member, "PUT", self.visit, 200, self.event)
        self.check(self.member, "PUT", self.visit, 200, self.event)
        self.check(self.owner, "GET", self.visit, 200)
        self.check(self.member, "PUT", self.visit, 401, {**self.event, "blocked": True})
        self.check(self.member, "DELETE", self.visit, 401)
        self.check(self.member, "PUT", "visits/" + self.other + "/v1", 401, self.event)
        self.check(self.owner, "PUT", self.visit, 401, {**self.event, "blocked": True})
        for edit in [{"url": "file:///foo"}, {"url": "https://example.org/a\tb"}, {"url": "https://example.org/?q=abc"},
                     {"url": "http://example.org/#a"}, {"url": "https://user:secret@example.org/"},
                     {"url": "https://example.org/" + "a" * 2048}, {"timestamp": "now"},
                     {"blocked": None}, {"extra": 3}]:
            self.check(self.member, "PUT", self.visit + "bad", 401, {**self.event, **edit})
        self.check(self.owner, "DELETE", "visits/" + self.child, 200)

    def test_removal(self):
        self.check(self.member, "PUT", self.device + "/removalRequestedAt", 200, 1700000000000)
        self.check(self.member, "PUT", self.device + "/removalApprovedAt", 401, 1700000000000)
        self.check(self.member, "PUT", self.device + "/name", 401, "New")
        self.check(self.member, "PUT", "devices/" + self.other + "/removalRequestedAt", 401, 1700000000000)
        self.check(self.owner, "PUT", self.device + "/removalApprovedAt", 200, 1700000000001)
        self.assertEqual(self.check(self.member, "GET", self.device, 200)["removalApprovedAt"], 1700000000001)

    def test_settings(self):
        self.check(self.owner, "PUT", "settings", 200, {"debugEnabled": True, "blockedPatterns": []})
        for value in [{"debugEnabled": "false"}, {"blockedPatterns": ["foo"]},
                      {"debugEnabled": True, "blockedPatterns": [False]},
                      {"debugEnabled": True, "blockedPatterns": {"name": "foo"}}]:
            self.check(self.owner, "PUT", "settings", 401, value)


if __name__ == "__main__":
    unittest.main()
