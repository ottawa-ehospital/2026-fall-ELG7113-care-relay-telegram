"""The Telegram layer: contact sync and name matching, sending, the privacy filter on incoming messages, voice.

Telegram itself is replaced by small fakes: the Telethon calls are thin, the rules around them are what we test.
The database tests use the separate test database (conftest) and are skipped without PostgreSQL."""
import asyncio
from types import SimpleNamespace

import pytest
from conftest import U, U2

from app.services.messaging.telegram_account import IncomingMessage, TelegramAccount, TelegramUser

USERS = [TelegramUser("111", "Dr. Lee", "drlee"), TelegramUser("222", "Anna Berg", None), TelegramUser("333", "Mum", None),
         TelegramUser("444", "Anna Karlsson", None)]


def test_contacts_sync_and_name_matching(db):
    from app.agent import conversation as cv
    from app.db.models import Contact

    assert db.query(Contact).count() == 0  # nobody is seeded: the surgeon's own contacts only
    assert cv.sync_telegram_contacts(db, U, USERS) == 4
    assert cv.sync_telegram_contacts(db, U, USERS) == 0  # idempotent
    assert cv.find_contact(db, U, "dr lee").platform_id == "111"
    assert cv.find_contact(db, U, "Lee").platform_id == "111"
    assert [c.name for c in cv.find_contacts(db, U, "Anna")] == ["Anna Berg", "Anna Karlsson"]
    assert [c.name for c in cv.find_contacts(db, U, "Anna Berg")] == ["Anna Berg"]
    assert cv.find_contacts(db, U, "Zed") == []
    cv.sync_telegram_contacts(db, U, [TelegramUser("111", "Dr. Lee (cardio)", "drlee")])
    assert db.query(Contact).filter(Contact.platform_id == "111").one().name == "Dr. Lee (cardio)"  # renamed in Telegram


def test_send_goes_out_at_once_with_the_surgeons_name(db, monkeypatch):
    from app.agent import conversation as cv
    from app.db.models import Message
    from app.services.messaging import base

    cv.sync_telegram_contacts(db, U, USERS)
    sent = []
    monkeypatch.setattr(base.Messenger, "send", lambda self, pid, text, voice=None, text_too=True: sent.append((pid, text, voice)) or base.SendOutcome(True, False, "Delivered"))
    assert cv.send_to(db, U, "Lee", "Should we convert?") == "Sent to Dr. Lee on Telegram."
    pid, text, voice = sent[0]
    assert pid == "111" and text == "Should we convert?" and voice is None  # exactly the user's words
    stored = db.query(Message).filter(Message.role == "sent").one()
    assert stored.contact.name == "Dr. Lee" and stored.content == text


def test_send_refuses_unclear_names_and_sends_nothing(db, monkeypatch):
    from app.agent import conversation as cv
    from app.db.models import Message
    from app.services.messaging import base

    cv.sync_telegram_contacts(db, U, USERS)
    monkeypatch.setattr(base.Messenger, "send", lambda *a, **k: pytest.fail("must not send"))
    several = cv.send_to(db, U, "Anna", "Hello")
    assert "Several" in several and "Anna Berg" in several and "Anna Karlsson" in several and "Nothing was sent" in several
    assert "No contact" in cv.send_to(db, U, "Zed", "Hello")
    assert db.query(Message).count() == 0


def test_voice_note_needs_the_key(db, monkeypatch):
    from app.agent import conversation as cv
    from app.services.messaging import base

    cv.sync_telegram_contacts(db, U, USERS)
    assert "need the ChatGPT key" in cv.send_to(db, U, "Lee", "Hello", voice=True)
    sent = []
    monkeypatch.setattr(cv.voice_service, "available", lambda: True)
    monkeypatch.setattr(cv.voice_service, "synthesize", lambda text, sender=None, language=None: [b"OggS-1"])
    monkeypatch.setattr(base.Messenger, "send", lambda self, pid, text, voice=None, text_too=True: sent.append(voice) or base.SendOutcome(True, False, "Delivered"))
    assert "voice note" in cv.send_to(db, U, "Lee", "Hello", voice=True)
    assert sent == [[b"OggS-1"]]


def test_two_way_every_private_message_comes_in(db):
    """RELAY_INCOMING=private (the default): whoever writes privately is brought into the conversation."""
    from app.agent import conversation as cv
    from app.db.models import Contact, Message

    cv.sync_telegram_contacts(db, U, USERS)
    got = cv.route_incoming(db, U, "111", "Hello", telegram_msg_id=5)  # a contact, never messaged from the app
    assert got.role == "received" and got.contact.name == "Dr. Lee" and got.meta["chat_id"] == "111"
    stranger = cv.route_incoming(db, U, "999", "Hi, it's Reza", sender_name="Reza K", telegram_msg_id=6)
    assert stranger.contact is None and stranger.meta["chat"] == "Reza K"
    assert db.query(Contact).filter(Contact.platform_id == "999").count() == 0  # strangers are not added as contacts
    assert cv.route_incoming(db, U, "111", "Hello", telegram_msg_id=5) is None  # the same update twice: stored once
    assert cv.route_incoming(db, U, "777000", "Login code 12345", telegram_msg_id=7) is None  # never login codes
    assert cv.route_incoming(db, U, "-100900", "news", kind="channel") is None  # never channels
    assert cv.route_incoming(db, U, "-100500", "group chat", kind="group") is None  # groups: only after writing there
    assert db.query(Message).filter(Message.role == "received").count() == 2


def test_relay_messaged_mode_keeps_the_old_rule(db, monkeypatch):
    from app.agent import conversation as cv
    from app.config import get_settings

    monkeypatch.setattr(get_settings(), "relay_incoming", "messaged")
    cv.sync_telegram_contacts(db, U, USERS)
    assert cv.route_incoming(db, U, "111", "Hello") is None  # not messaged yet: ignored
    assert cv.route_incoming(db, U, "999", "Spam") is None
    cv.send_to(db, U, "Lee", "Should we convert?")  # Telegram not set up in tests: logged, still recorded
    assert cv.route_incoming(db, U, "333", "Dinner at 7?") is None
    got = cv.route_incoming(db, U, "111", "What is the latest hemoglobin?")
    assert got.role == "received" and got.contact.name == "Dr. Lee" and got.meta["voice"] is False


def test_incoming_voice_is_transcribed_or_marked(db, monkeypatch):
    from app.agent import conversation as cv

    cv.sync_telegram_contacts(db, U, USERS)
    cv.send_to(db, U, "Lee", "Should we convert?")
    assert "needs the ChatGPT key" in cv.route_incoming(db, U, "111", "", voice_audio=b"OggS...").content
    monkeypatch.setattr(cv.voice_service, "available", lambda: True)
    monkeypatch.setattr(cv.voice_service, "transcribe", lambda audio: "I recommend lowering the pressure to 12 mmHg.")
    m = cv.route_incoming(db, U, "111", "", voice_audio=b"OggS...")
    assert m.meta["voice"] is True and "12 mmHg" in m.content


def test_voice_spoken_text_and_chunks():
    from app.services import voice

    assert voice.spoken_text("Hello.").startswith("Message from Dr. Sara Lind, read by an AI assistant.")
    parts = voice._chunks("Sentence one. " * 800, limit=4000)
    assert len(parts) == 3 and all(len(p) <= 4000 for p in parts)


# ------------------------------------------------------------------ the Telethon event handler, with fake events

class FakeMsg:
    def __init__(self, voice=False, photo=False, mid=1):
        self.voice = object() if voice else None
        self.photo = object() if photo else None
        self.file = SimpleNamespace(duration=4)
        self.out = False
        self.id = mid
        self.downloads = 0

    async def download_media(self, file=None):
        self.downloads += 1
        return b"OggS-voice"


class FakeEvent:
    def __init__(self, uid=111, text="", private=True, group=False, bot=False, voice=False, photo=False, chat_id=None):
        self.is_private, self.is_group, self.sender_id, self.raw_text = private, group, uid, text
        self.chat_id = chat_id if chat_id is not None else uid
        self._sender = SimpleNamespace(id=uid, first_name="Dr.", last_name="Lee", username=None, bot=bot, is_self=False)
        self.message = FakeMsg(voice, photo)

    async def get_sender(self):
        return self._sender

    async def get_chat(self):
        return SimpleNamespace(id=self.chat_id, title="Surgery team")


def _account(relevant: set[str]):
    """relevant: the chat ids conversation.should_relay would allow (it decides people vs groups in the database)."""
    got: list[IncomingMessage] = []
    asked: list[tuple[str, str]] = []
    acc = TelegramAccount()
    acc._is_relevant = lambda chat_id, kind: asked.append((chat_id, kind)) or chat_id in relevant
    acc._on_message = got.append
    acc.asked = asked
    return acc, got


def test_handler_ignores_service_account_bots_channels_and_unrelayed_chats():
    acc, got = _account({"111", "333", "777000", "-100500"})
    events = (FakeEvent(uid=777000, text="Login code 12345"),  # Telegram's service account: never, whatever is_relevant says
              FakeEvent(bot=True, text="bot"),
              FakeEvent(private=False, group=False, text="channel post", chat_id=-100900),  # channels are never read
              FakeEvent(uid=444, private=False, group=True, text="group", voice=True, chat_id=-100999))  # group not relayed
    for ev in events:
        asyncio.run(acc._handle_event(ev))
        assert ev.message.downloads == 0  # nothing downloaded from chats that are not relayed
    assert got == []
    assert acc.asked == [("-100999", "group")]  # the service account, bots and channels are dropped before asking


def test_handler_passes_text_voice_and_media_from_people_and_relayed_groups():
    acc, got = _account({"111", "-100500"})
    asyncio.run(acc._handle_event(FakeEvent(text="Latest hemoglobin?")))
    ev = FakeEvent(voice=True)
    asyncio.run(acc._handle_event(ev))
    asyncio.run(acc._handle_event(FakeEvent(text="the scan", photo=True)))
    asyncio.run(acc._handle_event(FakeEvent(uid=444, private=False, group=True, text="All set", chat_id=-100500)))
    assert got[0].text == "Latest hemoglobin?" and got[0].voice is None and got[0].sender_name == "Dr. Lee"
    assert got[0].chat_id == "111" and got[0].kind == "person" and got[0].telegram_msg_id == 1
    assert got[1].voice == b"OggS-voice" and got[1].voice_seconds == 4 and ev.message.downloads == 1
    assert got[2].text == "[photo] the scan" and got[2].voice is None  # other media is described, never downloaded
    assert got[3].kind == "group" and got[3].chat_id == "-100500" and got[3].chat_name == "Surgery team"


def test_users_never_see_each_others_contacts_or_messages(db):
    """Two people with their own Telegram accounts on the same backend."""
    from app.agent import conversation as cv

    cv.sync_telegram_contacts(db, U, USERS)
    cv.sync_telegram_contacts(db, U2, [TelegramUser("111", "Dr. Lee", None), TelegramUser("555", "Sam", None)])
    assert [c.name for c in cv.contacts_of(db, U2)] == ["Dr. Lee", "Sam"]  # only their own contacts
    assert cv.find_contacts(db, U2, "Anna") == [] and cv.find_contacts(db, U, "Sam") == []
    cv.send_to(db, U, "Lee", "Should we convert?")
    assert [m.role for m in cv.history(db, U)] == ["sent"] and cv.history(db, U2) == []
    # Dr. Lee writes to each account: each message lands only in the conversation of the account that received it
    assert cv.route_incoming(db, U, "111", "Yes, convert.").role == "received"
    assert [m.role for m in cv.history(db, U2)] == []
    assert cv.route_incoming(db, U2, "111", "Hi").role == "received"
    assert [m.content for m in cv.history(db, U2)] == ["Hi"]
    assert [m.content for m in cv.history(db, U)] == ["Should we convert?", "Yes, convert."]
    cv.clear(db, U2)  # a new conversation for one user leaves the other's alone
    assert len(cv.history(db, U)) == 2
    cv.forget_user_data(db, U)  # logged out: their conversation and contacts are gone
    assert cv.history(db, U) == [] and cv.contacts_of(db, U) == [] and len(cv.contacts_of(db, U2)) == 2


# ------------------------------------------------------------------ timeouts, flood waits, looking up a chat

def test_a_call_that_times_out_is_cancelled_and_raises_timeout():
    import threading
    import time

    acc = TelegramAccount("u")
    loop = asyncio.new_event_loop()
    thread = threading.Thread(target=loop.run_forever, daemon=True)
    thread.start()
    acc._loop = loop
    acc._ready.set()
    state = {}

    async def slow():
        try:
            await asyncio.sleep(5)
        except asyncio.CancelledError:
            state["cancelled"] = True
            raise

    try:
        with pytest.raises(TimeoutError, match="did not answer within 0.1 seconds"):
            acc._call(slow, timeout=0.1)
        deadline = time.time() + 2
        while "cancelled" not in state and time.time() < deadline:
            time.sleep(0.01)
        assert state.get("cancelled") is True  # it cannot finish later, alongside a retry
    finally:
        loop.call_soon_threadsafe(loop.stop)
        thread.join(2)
        acc._ready.clear()


def test_the_account_client_leaves_flood_waits_over_ten_seconds_to_the_tools(monkeypatch):
    import telethon

    from app.services.messaging import credentials

    got = {}

    class FakeClient:
        def __init__(self, session, api_id, api_hash, **kw):
            got.update(kw)

        async def connect(self):
            pass

        async def is_user_authorized(self):
            return False

        async def disconnect(self):
            pass

    monkeypatch.setattr(telethon, "TelegramClient", FakeClient)
    monkeypatch.setattr(credentials, "load", lambda user_id: credentials.TelegramCredentials(1, "h", ""))
    asyncio.run(TelegramAccount("u")._main())
    assert got["flood_sleep_threshold"] == 10 and got["device_model"] == credentials.CLIENT_PARAMS["device_model"]


def test_get_chat_looks_up_people_and_channels_by_id(monkeypatch):
    acc = TelegramAccount("u")
    entities = {111: SimpleNamespace(id=111, first_name="Nadia", last_name="Noor", username="nadia", bot=False, contact=True),
                -100900: SimpleNamespace(id=900, title="News", broadcast=True, username=None)}

    class Client:
        async def get_input_entity(self, peer):
            if peer not in entities:
                raise ValueError("Could not find the input entity")
            return peer

        async def get_entity(self, peer):
            return entities[peer]

    acc._client = Client()
    monkeypatch.setattr(acc, "_call", lambda factory, timeout=60: asyncio.run(factory()))
    nadia = acc.get_chat("111")
    assert (nadia.chat_id, nadia.name, nadia.kind, nadia.username, nadia.contact) == ("111", "Nadia Noor", "person", "nadia", True)
    news = acc.get_chat("-100900")
    assert (news.chat_id, news.name, news.kind) == ("-100900", "News", "channel")


def test_messenger_reports_exactly_which_parts_went_out(monkeypatch):
    from app.services.messaging.telegram import TelegramMessenger
    from app.services.messaging.telegram_account import accounts

    done = []

    class Acc:
        connected, error = True, None

        def send_text(self, chat_id, text):
            done.append(("text", text))
            return "1"

        def send_voice(self, chat_id, clip):
            if clip == b"two":
                raise ConnectionError("reset")
            done.append(("voice", clip))
            return "2"

    from app.services.messaging import credentials

    monkeypatch.setattr(accounts, "get", lambda user_id: Acc())
    monkeypatch.setattr(credentials, "load", lambda user_id: credentials.TelegramCredentials(1, "h", "SESSION"))
    out = TelegramMessenger("u").send("5", "Hi", [b"one", b"two", b"three"], text_too=True)
    assert out.sent and out.partial
    assert out.detail == ("the text, voice note 1 of 3 delivered; voice note 2 of 3 failed (ConnectionError: reset); "
                          "voice note 3 of 3 not sent.")
    assert done == [("text", "Hi"), ("voice", b"one")]
    full = TelegramMessenger("u").send("5", "Hi", [b"one"], text_too=False)
    assert full.sent and not full.partial and full.detail == "Delivered on Telegram (voice note only)"
