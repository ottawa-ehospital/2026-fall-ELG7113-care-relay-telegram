"""The conversation through the HTTP API, on the separate test database (skipped without PostgreSQL).
ChatGPT is a scripted fake; Telegram is not configured, so sends are logged."""
import pytest
from conftest import DEVICE, OTHER_DEVICE, U, FakeLLM, call, say
from fastapi.testclient import TestClient


@pytest.fixture()
def client(db, monkeypatch):
    from app.agent import assistant, conversation
    from app.config import get_settings
    from app.main import app
    from app.services.messaging.telegram_account import TelegramUser

    conversation.sync_telegram_contacts(db, U, [TelegramUser("999", "Dr. Lee", None)])
    monkeypatch.setattr(get_settings(), "openai_api_key", "test-key")
    llm = FakeLLM()
    monkeypatch.setattr(assistant, "_client", lambda: llm)
    with TestClient(app, headers={"X-User-Id": DEVICE}) as c:
        c.llm = llm
        yield c


def test_conversation_through_the_api(client, db):
    from app.agent import conversation

    st = client.get("/api/status").json()
    assert st["llm_ready"] is True and st["telegram_configured"] is False and "patient_id" not in st
    assert client.get("/api/conversation").json() == []
    assert [c["name"] for c in client.get("/api/contacts").json()] == ["Dr. Lee"]

    # something worth keeping is saved, and can be fetched later
    client.llm.replies = [call("save_memory", about="dinner", text="Dinner with Lee on Friday at 19:00."), say("Saved.")]
    msgs = client.post("/api/conversation", json={"text": "Remember dinner with Lee on Friday at 7pm", "via_voice": True}).json()
    assert [m["role"] for m in msgs] == ["surgeon", "assistant"]
    assert msgs[0]["meta"]["via_voice"] is True and msgs[1]["meta"]["used"] == ["memory"]
    saved = client.get("/api/memory").json()
    assert [m["text"] for m in saved] == ["Dinner with Lee on Friday at 19:00."]
    assert client.get("/api/memory", headers={"X-User-Id": OTHER_DEVICE}).json() == []  # not for anyone else
    assert client.delete(f"/api/memory/{saved[0]['id']}", headers={"X-User-Id": OTHER_DEVICE}).status_code == 404
    assert client.get("/api/memory?q=friday").json()[0]["about"] == "dinner"

    # a contact request: sent at once
    client.llm.replies = [call("send_telegram_message", recipient="Lee", text="Should we convert?", format="text", language="English"), say("Sent to Dr. Lee.")]
    msgs = client.post("/api/conversation", json={"text": "Ask Lee whether we should convert"}).json()
    assert [m["role"] for m in msgs][-3:] == ["surgeon", "sent", "assistant"]
    sent = msgs[-2]
    assert sent["contact_name"] == "Dr. Lee" and sent["content"] == "Should we convert?" and sent["meta"]["simulated"] is True

    # his reply shows up in the conversation (as the Telegram thread would deliver it)
    conversation.route_incoming(db, U, "999", "Lower the pressure to 12 mmHg.")
    msgs = client.get("/api/conversation").json()
    assert msgs[-1]["role"] == "received" and msgs[-1]["contact_name"] == "Dr. Lee"

    # someone else using the app sees none of it
    other = {"X-User-Id": OTHER_DEVICE}
    assert client.get("/api/conversation", headers=other).json() == [] and client.get("/api/contacts", headers=other).json() == []

    assert client.post("/api/conversation", json={"text": "  "}).status_code == 400
    assert client.delete("/api/conversation").json() == [] and client.get("/api/conversation").json() == []


def test_access_code_is_required_on_the_api_when_set(client, monkeypatch):
    from app.config import get_settings

    monkeypatch.setattr(get_settings(), "access_code", "s3cret-code")
    assert client.get("/health").json() == {"status": "ok", "access_code_required": True}  # open, reveals nothing private
    assert client.get("/api/status").status_code == 401
    assert client.get("/api/status", headers={"X-Access-Code": "wrong"}).status_code == 401
    assert client.post("/api/telegram/logout").status_code == 401
    assert client.get("/api/status", headers={"X-Access-Code": "s3cret-code"}).status_code == 200
    pre = client.options("/api/status", headers={"Origin": "http://x", "Access-Control-Request-Method": "GET",
                                                 "Access-Control-Request-Headers": "x-access-code"})
    assert pre.status_code == 200  # browsers (the web build) can still ask before sending the header


def test_hosting_database_addresses_use_the_psycopg_driver():
    from app.config import Settings

    assert Settings(database_url="postgresql://u:p@h:5432/d").database_url == "postgresql+psycopg://u:p@h:5432/d"
    assert Settings(database_url="postgres://u:p@h/d").database_url == "postgresql+psycopg://u:p@h/d"
    assert Settings(database_url="postgresql+psycopg://u:p@h/d").database_url == "postgresql+psycopg://u:p@h/d"


def test_logging_out_deletes_the_users_conversation_and_contacts(client, db):
    from app.agent import conversation

    from app.agent import memory

    conversation.add(db, U, "surgeon", "Hello")
    db.commit()
    memory.save(db, U, "x", "a secret")
    assert len(client.get("/api/conversation").json()) == 1
    assert client.post("/api/telegram/logout").json()["logged_in"] is False
    assert client.get("/api/conversation").json() == [] and client.get("/api/contacts").json() == []
    assert client.get("/api/memory").json() == []


def _b64(data: bytes) -> str:
    import base64

    return base64.b64encode(data).decode()


def test_voice_request_is_transcribed_on_the_backend_and_answered(client, monkeypatch):
    from app.services import voice

    heard = []
    monkeypatch.setattr(voice, "transcribe_request", lambda audio, filename="voice.wav": heard.append((audio, filename)) or voice.Heard("قل للي إني سأتأخر", "ar"))
    client.llm.replies = [call("send_telegram_message", recipient="Lee", text="I'll be late.", format="voice", language="English"),
                          say("أرسلت إلى الدكتور لي رسالة صوتية بالإنجليزية.")]
    monkeypatch.setattr(voice, "synthesize", lambda text, sender=None, language=None: [b"OggS"])
    assert client.get("/api/status").json()["voice_input"] is True
    msgs = client.post("/api/conversation/voice", json={"audio_base64": _b64(b"RIFF-audio"), "mime": "audio/m4a", "seconds": 7.2}).json()
    assert heard == [(b"RIFF-audio", "voice.m4a")]
    assert [m["role"] for m in msgs] == ["surgeon", "sent", "assistant"]
    me = msgs[0]
    assert me["content"] == "قل للي إني سأتأخر" and me["meta"] == {"via_voice": True, "voice_input": True, "seconds": 7.2, "language": "ar"}
    assert msgs[1]["content"] == "I'll be late." and msgs[1]["meta"]["format"] == "voice" and msgs[1]["meta"]["language"] == "English"
    assert any(m["role"] == "user" and m["content"] == "قل للي إني سأتأخر" for m in client.llm.requests[0]["messages"])


def test_voice_request_that_cannot_be_heard_or_is_invalid(client, monkeypatch):
    from app.api import routes
    from app.services import voice

    monkeypatch.setattr(voice, "transcribe_request", lambda audio, filename="voice.wav": voice.Heard("  ", None))
    msgs = client.post("/api/conversation/voice", json={"audio_base64": _b64(b"OggS"), "mime": "audio/ogg", "seconds": None}).json()
    assert [m["content"] for m in msgs][0] == "(inaudible voice message)" and msgs[0]["meta"]["voice_input"] is True
    assert msgs[1]["role"] == "assistant" and "could not hear anything" in msgs[1]["content"]
    assert client.llm.requests == []  # no ChatGPT call
    post = lambda body: client.post("/api/conversation/voice", json=body).status_code
    assert post({"audio_base64": "", "mime": "audio/wav"}) == 400
    assert post({"audio_base64": "not base64!!", "mime": "audio/wav"}) == 400
    assert post({"audio_base64": _b64(b"x"), "mime": "video/avi"}) == 400
    monkeypatch.setattr(routes, "MAX_VOICE_BYTES", 10)
    assert post({"audio_base64": _b64(b"x" * 30), "mime": "audio/wav"}) == 413


def test_answers_can_be_heard_but_only_by_their_user(client, db, monkeypatch):
    from app.agent import conversation
    from app.config import get_settings
    from app.services import voice

    spoken = []
    monkeypatch.setattr(voice, "speak", lambda text: spoken.append(text) or b"ID3-mp3")
    mine = conversation.add(db, U, "assistant", "**Sent** to Dr. Lee.")
    question = conversation.add(db, U, "surgeon", "Tell Lee hi")
    db.commit()
    r = client.get(f"/api/conversation/{mine.id}/speech")
    assert r.status_code == 200 and r.content == b"ID3-mp3" and r.headers["content-type"] == "audio/mpeg"
    assert client.get(f"/api/conversation/{mine.id}/speech").status_code == 200 and spoken == ["**Sent** to Dr. Lee."]  # cached
    assert client.get(f"/api/conversation/{mine.id}/speech", headers={"X-User-Id": OTHER_DEVICE}).status_code == 404
    assert client.get(f"/api/conversation/{question.id}/speech").status_code == 404  # not an answer
    assert client.get("/api/conversation/nope/speech").status_code == 404
    other = conversation.add(db, U, "assistant", "Another answer.")
    db.commit()
    monkeypatch.setattr(get_settings(), "openai_api_key", "")
    assert client.get(f"/api/conversation/{other.id}/speech").status_code == 503


def test_the_api_never_returns_the_tool_trace(client, db):
    client.llm.replies = [call("search_memory", query="Lee"), say("Nothing saved about Lee yet.")]
    msgs = client.post("/api/conversation", json={"text": "What do you know about Lee?"}).json()
    assert msgs[-1]["meta"]["used"] == ["memory"] and "trace" not in msgs[-1]["meta"]
    assert all("trace" not in m["meta"] for m in client.get("/api/conversation").json())
    from app.agent import conversation

    assert conversation.history(db, U)[-1].meta["trace"]  # still there for the model


def test_a_retried_turn_with_the_same_client_id_is_not_run_again(client, db, monkeypatch):
    from app.db.models import Message
    from app.services import voice

    client.llm.replies = [call("send_telegram_message", recipient="Lee", text="Running late", format="text", language="English"),
                          say("Sent to Dr. Lee.")]
    body = {"text": "Tell Lee I'm running late", "client_id": "turn-0001"}
    first = client.post("/api/conversation", json=body).json()
    assert [m["role"] for m in first] == ["surgeon", "sent", "assistant"] and first[0]["meta"]["client_id"] == "turn-0001"
    asked = len(client.llm.requests)
    again = client.post("/api/conversation", json=body).json()  # the app retries: same id
    assert again == first and len(client.llm.requests) == asked  # no second ChatGPT call, nothing sent twice
    assert db.query(Message).filter(Message.role == "sent").count() == 1

    heard = []
    monkeypatch.setattr(voice, "transcribe_request", lambda audio, filename="voice.wav": heard.append(audio) or voice.Heard("Hello", None))
    client.llm.replies = [say("Hi!")]
    vbody = {"audio_base64": _b64(b"RIFF-audio"), "mime": "audio/wav", "seconds": 1.0, "client_id": "turn-0002"}
    v1 = client.post("/api/conversation/voice", json=vbody).json()
    assert v1[-2]["meta"] == {"via_voice": True, "voice_input": True, "seconds": 1.0, "client_id": "turn-0002"}
    v2 = client.post("/api/conversation/voice", json=vbody).json()
    assert v2 == v1 and heard == [b"RIFF-audio"]  # not transcribed again
    # another turn (new id) runs; no id at all runs every time (older app versions)
    client.llm.replies = [say("Hi again!"), say("And again!")]
    assert client.post("/api/conversation", json={"text": "Hello", "client_id": "turn-0003"}).json()[-1]["content"] == "Hi again!"
    assert client.post("/api/conversation", json={"text": "Hello"}).json()[-1]["content"] == "And again!"
    assert client.post("/api/conversation", json={"text": "x", "client_id": "a" * 65}).status_code == 422
    # someone else's id never counts for this user
    other = {"X-User-Id": OTHER_DEVICE}
    client.llm.replies = [say("Hello, other user.")]
    assert client.post("/api/conversation", json=body, headers=other).json()[-1]["content"] == "Hello, other user."


def test_a_voice_turn_that_failed_to_transcribe_can_be_retried_with_its_id(client, monkeypatch):
    from app.services import voice

    attempts = []

    def flaky(audio, filename="voice.wav"):
        attempts.append(audio)
        if len(attempts) == 1:
            raise RuntimeError("Whisper is down")
        return voice.Heard("Hello", "en")

    monkeypatch.setattr(voice, "transcribe_request", flaky)
    client.llm.replies = [say("Hi!")]
    body = {"audio_base64": _b64(b"OggS"), "mime": "audio/ogg", "client_id": "turn-0009"}
    assert "could not process" in client.post("/api/conversation/voice", json=body).json()[-1]["content"]
    assert client.post("/api/conversation/voice", json=body).json()[-1]["content"] == "Hi!"
    assert len(attempts) == 2


def test_speech_is_cached_per_user_and_by_size(client, db, monkeypatch):
    from app.agent import conversation
    from app.services import voice

    voice.speech_cache.clear()
    spoken = []
    monkeypatch.setattr(voice, "speak", lambda text: spoken.append(text) or b"ID3-mp3")
    m = conversation.add(db, U, "assistant", "Hello.")
    db.commit()
    assert client.get(f"/api/conversation/{m.id}/speech").status_code == 200
    assert voice.speech_cache.get(U, m.id) == b"ID3-mp3" and voice.speech_cache.get("other", m.id) is None
    cache = voice.SpeechCache(max_entries=64, max_bytes=100)
    cache.put("u", "a", b"x" * 60)
    cache.put("u", "b", b"x" * 30)
    cache.put("u", "c", b"x" * 30)  # over 100 bytes: the oldest goes
    assert cache.get("u", "a") is None and cache.get("u", "b") and cache.size == 60
    cache.put("u", "huge", b"x" * 200)  # bigger than the whole budget: served, never kept
    assert cache.get("u", "huge") is None and cache.size == 60
    small = voice.SpeechCache(max_entries=2, max_bytes=1000)
    for k in "abc":
        small.put("u", k, b"x")
    assert len(small) == 2 and small.get("u", "a") is None
    voice.speech_cache.clear()


def test_a_new_login_never_sees_the_previous_chat_list(monkeypatch):
    from app.agent import people
    from app.api import routes

    restarted = []
    monkeypatch.setattr(routes.accounts, "restart", lambda user_id: restarted.append(user_id))
    people._cache[U] = (0.0, ["old chats"])
    routes._connect_new_login(U)
    assert U not in people._cache and restarted == [U]
