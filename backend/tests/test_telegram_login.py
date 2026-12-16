"""Connect Telegram from the app: phone -> code -> (two-step password) -> saved and connected.
Telegram is a fake client here; the test database is used for the saved login (skipped without PostgreSQL)."""
from types import SimpleNamespace

import pytest
from conftest import DEVICE, OTHER_DEVICE, U, U2
from telethon.errors import SessionPasswordNeededError

from app.services.messaging import credentials
from app.services.messaging.telegram_login import LoginError, LoginFlow


class PhoneCodeInvalidError(Exception):  # same name as Telethon's, which is how errors are explained
    pass


SentCodeTypeApp = type("SentCodeTypeApp", (), {})
SentCodeTypeSms = type("SentCodeTypeSms", (), {})
CodeTypeSms = type("CodeTypeSms", (), {})
SentCodeTypeSetUpEmailRequired = type("SentCodeTypeSetUpEmailRequired", (), {})


class FakeTelegram:
    """Plays Telegram's side of a login. The code is 12345; the two-step password (if any) is 'secret'."""

    instances: list = []

    def __init__(self, api_id, api_hash, two_step=False, first=SentCodeTypeApp):
        self.api_id, self.api_hash, self.two_step, self.first = api_id, api_hash, two_step, first
        self.resent = 0
        self.signed_in = self.disconnected = False
        self.session = SimpleNamespace(save=lambda: "SESSION-STRING")
        FakeTelegram.instances.append(self)

    async def connect(self):
        pass

    async def send_code_request(self, phone):
        self.phone = phone
        return SimpleNamespace(phone_code_hash="hash-1", type=self.first(), next_type=CodeTypeSms())

    async def __call__(self, request):  # auth.ResendCodeRequest
        assert type(request).__name__ == "ResendCodeRequest" and request.phone_code_hash == "hash-1"
        self.resent += 1
        return SimpleNamespace(phone_code_hash="hash-1", type=SentCodeTypeSms(), next_type=None)

    async def sign_in(self, phone=None, code=None, phone_code_hash=None, password=None):
        if code is not None:
            assert phone == self.phone and phone_code_hash == "hash-1"
            if code != "12345":
                raise PhoneCodeInvalidError()
            if self.two_step:
                raise SessionPasswordNeededError(request=None)
        elif password != "secret":
            raise type("PasswordHashInvalidError", (Exception,), {})()
        self.signed_in = True

    async def disconnect(self):
        self.disconnected = True


def flow(two_step=False, first=SentCodeTypeApp):
    connected = []
    f = LoginFlow(U, client_factory=lambda api_id, api_hash: FakeTelegram(api_id, api_hash, two_step, first), on_success=lambda: connected.append(True))
    return f, connected


def test_each_user_has_their_own_login_and_env_only_gives_a_default_api_id(db, monkeypatch):
    from app.config import get_settings

    monkeypatch.setattr(get_settings(), "telegram_api_id", 111)
    monkeypatch.setattr(get_settings(), "telegram_api_hash", "envhash")
    monkeypatch.setattr(get_settings(), "telegram_session", "ENV-SESSION")
    c = credentials.load(U)
    assert (c.api_id, c.api_hash, c.session) == (111, "envhash", "")  # never someone else's session from .env
    credentials.save(U, telegram_api_id=222, telegram_api_hash="apphash", telegram_session="SESSION-ONE")
    assert (credentials.load(U).api_id, credentials.load(U).session) == (222, "SESSION-ONE")
    assert credentials.load(U2).session == "" and credentials.load(U2).api_id == 111  # the other user is untouched
    assert credentials.users_with_login() == [U]
    credentials.save(U, telegram_session="")
    assert not credentials.load(U).complete


def test_login_with_code(db):
    f, connected = flow()
    with pytest.raises(LoginError, match="API id"):
        f.start("+46701234567")  # api id/hash not known yet
    assert f.start("+46 70 123 45 67", api_id=12345, api_hash="abc") == "code_sent"
    tg = FakeTelegram.instances[-1]
    assert (tg.api_id, tg.api_hash, tg.phone) == (12345, "abc", "+46701234567") and f.phone_hint == "+46 *** 67"
    with pytest.raises(LoginError, match="not right"):
        f.submit_code("00000")
    assert f.step == "code_sent"  # a wrong code can be retried
    assert f.submit_code("12-345") == "idle"
    assert tg.signed_in and tg.disconnected and connected == [True]
    assert credentials.load(U).complete and credentials.load(U).session == "SESSION-STRING"


def test_login_with_two_step_password(db):
    f, connected = flow(two_step=True)
    f.start("+46701234567", api_id=1, api_hash="h")
    assert f.submit_code("12345") == "password_needed" and not credentials.load(U).session
    with pytest.raises(LoginError, match="password is not right"):
        f.submit_password("wrong")
    assert f.submit_password("secret") == "idle" and connected == [True]
    assert credentials.load(U).session == "SESSION-STRING"


def test_bad_phone_and_steps_out_of_order(db):
    f, _ = flow()
    credentials.save(U, telegram_api_id=1, telegram_api_hash="h")
    with pytest.raises(LoginError, match="international format"):
        f.start("0701234567")
    with pytest.raises(LoginError, match="Start again"):
        f.submit_code("12345")
    f.start("+46701234567")
    f.cancel()
    assert f.step == "idle" and FakeTelegram.instances[-1].disconnected


def test_setup_endpoint_never_reveals_secrets(db):
    from fastapi.testclient import TestClient

    from app.main import app

    credentials.save(U, telegram_api_id=777, telegram_api_hash="topsecrethash", telegram_session="TOP-SECRET-SESSION")
    with TestClient(app, headers={"X-User-Id": DEVICE}) as c:
        assert c.get("/api/telegram/setup", headers={"X-User-Id": ""}).status_code == 400  # no user id: refused
        other = c.get("/api/telegram/setup", headers={"X-User-Id": OTHER_DEVICE}).json()
        assert other["logged_in"] is False and other["api_id"] is None  # another user does not get this login
        r = c.get("/api/telegram/setup")
        body = r.text
        assert r.json()["has_api_credentials"] is True and r.json()["api_id"] == 777 and r.json()["logged_in"] is True
        assert "topsecrethash" not in body and "TOP-SECRET-SESSION" not in body
        assert c.post("/api/telegram/login/start", json={"phone": "123"}).status_code == 400


def test_says_how_the_code_was_sent_and_can_send_it_by_sms(db):
    f, _ = flow()
    f.start("+46701234567", api_id=1, api_hash="h")
    assert "inside your Telegram app" in f.code_delivery and "not an SMS" in f.code_delivery
    assert f.resend_label == "Send by SMS instead"
    assert f.resend() == "code_sent"
    assert FakeTelegram.instances[-1].resent == 1 and f.code_delivery == "by SMS to your phone" and f.resend_label is None
    assert f.submit_code("12345") == "idle"  # the code still works after the resend


def test_login_email_required_is_explained(db):
    f, _ = flow(first=SentCodeTypeSetUpEmailRequired)
    with pytest.raises(LoginError, match="login email"):
        f.start("+46701234567", api_id=1, api_hash="h")
    assert f.step == "idle"


class FakeQR:
    """Telegram's side of a QR login: each wait() plays the next outcome: 'expire', 'scan' or 'password'."""

    def __init__(self, outcomes):
        self.outcomes, self.n = list(outcomes), 1
        self.url = "tg://login?token=T1"

    async def wait(self, timeout=None):
        import asyncio

        await asyncio.sleep(0.01)
        o = self.outcomes.pop(0)
        if o == "expire":
            raise asyncio.TimeoutError()
        if o == "password":
            raise SessionPasswordNeededError(request=None)

    async def recreate(self):
        self.n += 1
        self.url = f"tg://login?token=T{self.n}"


def qr_flow(outcomes, two_step=False):
    connected = []

    def factory(api_id, api_hash):
        tg = FakeTelegram(api_id, api_hash, two_step)
        tg.qr = FakeQR(outcomes)

        async def qr_login():
            return tg.qr
        tg.qr_login = qr_login
        return tg

    return LoginFlow(U, client_factory=factory, on_success=lambda: connected.append(True)), connected


def _until(f, step, seconds=3):
    import time

    for _ in range(seconds * 20):
        if f.step == step:
            return
        time.sleep(0.05)
    raise AssertionError(f"step is {f.step}, expected {step}")


def test_qr_login_renews_the_code_and_logs_in_when_scanned(db):
    f, connected = qr_flow(["expire", "scan"])
    assert f.start_qr(api_id=1, api_hash="h") == "qr_waiting" and f.qr_url.startswith("tg://login?token=")
    _until(f, "idle")
    assert connected == [True] and credentials.load(U).session == "SESSION-STRING" and f.qr_url is None
    assert FakeTelegram.instances[-1].qr.n == 2  # the expired QR code was replaced by a new one


def test_qr_login_with_two_step_password(db):
    f, connected = qr_flow(["password"])
    f.start_qr(api_id=1, api_hash="h")
    _until(f, "password_needed")
    assert f.submit_password("secret") == "idle" and connected == [True]


def test_qr_login_can_be_cancelled(db):
    f, connected = qr_flow(["expire"] * 30)
    f.start_qr(api_id=1, api_hash="h")
    f.cancel()
    assert f.step == "idle" and f.qr_url is None and connected == []


def test_qr_code_on_another_screen_through_a_temporary_link(db, monkeypatch):
    """The app is on the same phone as Telegram: it gets a link, any browser shows the QR code, the phone scans it."""
    from fastapi.testclient import TestClient

    from app.api import qr_page, routes
    from app.main import app

    f, connected = qr_flow(["expire"] * 3 + ["scan"])
    monkeypatch.setitem(routes._logins, U, f)
    with TestClient(app, headers={"X-User-Id": DEVICE}) as c:
        assert c.get("/qr/nottoken").status_code == 404  # no link asked for yet
        link = c.post("/api/telegram/login/qr-link", json={"api_id": 1, "api_hash": "h"}).json()["qr_link"]
        token = link.rsplit("/qr/", 1)[1]
        assert link.startswith("http://testserver/qr/") and len(token) == 8
        page = c.get(f"/qr/{token}")  # opened in a browser: no access code needed
        assert page.status_code == 200 and "Link Desktop Device" in page.text and page.headers["cache-control"] == "no-store"
        assert c.get("/qr/wrongtok").status_code == 404
        states = []
        for _ in range(60):
            s = c.get(f"/qr/{token}/state").json()
            states.append(s["state"])
            if s["state"] not in ("waiting", "connecting"):  # connecting: scanned, the login is being saved
                break
            if s["state"] == "waiting":
                assert s["svg"].startswith("<svg")
            import time
            time.sleep(0.05)
        assert states[-1] == "done" and connected == [True]
        assert c.get(f"/qr/{token}").status_code == 404  # used up once connected
        assert qr_page.current_token(U) is None
