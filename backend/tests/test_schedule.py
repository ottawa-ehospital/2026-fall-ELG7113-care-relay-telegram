"""Scheduling (Calendar tab, agent/schedule.py): times on the user's clock, repeats, the background run, retries,
assistant tasks, the agent's tools and the API. Telegram is not set up (sends are logged); ChatGPT is a fake."""
from datetime import datetime, timedelta

import pytest
from conftest import DEVICE, OTHER_DEVICE, U, FakeLLM, call, say
from fastapi.testclient import TestClient

from app.services.messaging.telegram_account import TelegramUser

TEHRAN = 210  # UTC+03:30
PEOPLE = [TelegramUser("111", "Hesam Jafari", None), TelegramUser("222", "Hesam Karimi", None), TelegramUser("333", "Anna Berg", None)]


def test_times_on_the_users_clock_and_repeats():
    from app.agent import schedule as sc

    assert sc.to_utc("2026-12-05T09:00", TEHRAN) == datetime(2026, 12, 5, 5, 30)
    assert sc.to_utc("2026-12-05T09:00Z", TEHRAN) == datetime(2026, 12, 5, 9, 0)  # an explicit zone wins
    assert sc.when_text(datetime(2026, 12, 5, 5, 30), TEHRAN) == "Sat 05 Dec 09:00"
    fri = sc.to_utc("2026-11-27T08:00", TEHRAN)  # a Friday, 08:00 in Tehran
    assert sc.next_run(fri, "daily", TEHRAN) == fri + timedelta(days=1)
    assert sc.next_run(fri, "weekly", TEHRAN) == fri + timedelta(days=7)
    assert sc.local(sc.next_run(fri, "weekdays", TEHRAN), TEHRAN) == datetime(2026, 11, 30, 8, 0)  # Monday
    jan31 = sc.to_utc("2027-01-31T08:00", TEHRAN)
    assert sc.local(sc.next_run(jan31, "monthly", TEHRAN), TEHRAN) == datetime(2027, 2, 28, 8, 0)
    assert sc.next_run(fri, "none", TEHRAN) is None


def _when(minutes_from_now: int, tz: int = 0) -> str:
    from app.agent import schedule as sc

    return (sc.utcnow() + timedelta(minutes=minutes_from_now + tz)).strftime("%Y-%m-%dT%H:%M")


def test_the_agent_schedules_asks_when_unclear_and_refuses_the_past(db):
    from app.agent import conversation as cv, schedule as sc

    cv.sync_telegram_contacts(db, U, PEOPLE)
    out = sc.run(db, U, "schedule_message", {"recipient": "Anna", "text": "Happy birthday!", "format": "voice", "language": "English",
                                             "when": _when(60, TEHRAN), "repeat": "none"}, TEHRAN)
    assert out.startswith("Scheduled: a message to Anna Berg as a voice note on ") and "even if the app is closed" in out
    t = sc.pending(db, U)[0]
    assert (t.chat_id, t.format, t.tz_offset_minutes) == ("333", "voice", TEHRAN)
    assert abs((t.run_at - sc.utcnow()) - timedelta(minutes=60)) < timedelta(minutes=1)  # stored as UTC
    several = sc.run(db, U, "schedule_message", {"recipient": "Hesam", "text": "Hi", "format": "text", "language": "English",
                                                 "when": _when(60), "repeat": "none"})
    assert "Several" in several and "Nothing was scheduled" in several and len(sc.pending(db, U)) == 1
    assert "has passed" in sc.run(db, U, "schedule_reminder", {"text": "x", "when": _when(-120), "repeat": "none"})
    assert "could not be read" in sc.run(db, U, "schedule_reminder", {"text": "x", "when": "tomorrow-ish", "repeat": "none"})
    assert sc.run(db, U, "schedule_assistant_task", {"request": "Tell me what is new", "when": _when(30), "repeat": "daily"}).startswith("I will do that on ")
    listed = sc.run(db, U, "list_scheduled", {"include_finished": False})
    assert "message to Anna Berg (voice note)" in listed and "request to the assistant, repeats daily" in listed
    assert sc.run(db, U, "cancel_scheduled", {"task_id": t.id}).startswith("Cancelled")
    assert "Anna" not in sc.run(db, U, "list_scheduled", {"include_finished": False})


def test_due_messages_reminders_run_and_repeats_move_on(db):
    from app.agent import conversation as cv, schedule as sc
    from app.db.models import Message, ScheduledTask

    cv.sync_telegram_contacts(db, U, PEOPLE)
    soon = sc.utcnow() + timedelta(seconds=30)
    once = sc.create(db, U, kind="message", text="Running late", run_at=soon, chat_id="333", recipient_name="Anna Berg")
    daily = sc.create(db, U, kind="message", text="Morning!", run_at=soon, repeat="daily", chat_id="111", recipient_name="Hesam Jafari")
    remind = sc.create(db, U, kind="reminder", text="Call the lab", run_at=soon)
    assert sc.run_due() == 0  # not yet
    assert sc.run_due(now=sc.utcnow() + timedelta(minutes=1)) == 3
    db.expire_all()
    assert sorted(m.content for m in db.query(Message).filter(Message.role == "sent").all()) == ["Morning!", "Running late"]
    notices = [m.content for m in db.query(Message).filter(Message.role == "assistant").all() if (m.meta or {}).get("notice")]
    assert "⏰ Reminder: Call the lab" in notices and "⏰ Scheduled message sent to Anna Berg: “Running late”" in notices
    assert db.get(ScheduledTask, once.id).status == "done" and db.get(ScheduledTask, remind.id).status == "done"
    d = db.get(ScheduledTask, daily.id)
    assert d.status == "pending" and d.runs == 1 and d.run_at > sc.utcnow() + timedelta(hours=23)  # tomorrow, same time


def test_an_assistant_task_runs_the_request_and_its_answer_is_read_aloud(db, monkeypatch):
    from app.agent import assistant, schedule as sc
    from app.db.models import Message, ScheduledTask

    llm = FakeLLM(say("You have 2 unread chats: Hesam and Anna."))
    monkeypatch.setattr(assistant, "_client", lambda: llm)
    from app.config import get_settings
    monkeypatch.setattr(get_settings(), "openai_api_key", "test-key")
    t = sc.create(db, U, kind="agent", text="Tell me what is new", run_at=sc.utcnow() + timedelta(seconds=5), tz_offset_minutes=TEHRAN)
    sc.run_due(now=sc.utcnow() + timedelta(minutes=1))
    db.expire_all()
    asked = db.query(Message).filter(Message.role == "surgeon").one()
    answer = db.query(Message).filter(Message.role == "assistant").one()
    assert asked.content == "Tell me what is new" and asked.meta["scheduled"] == t.id
    assert answer.content.startswith("You have 2 unread") and answer.meta["notice"] is True  # read aloud by the app
    assert "(UTC+03:30)" in llm.requests[0]["messages"][0]["content"]
    assert db.get(ScheduledTask, t.id).status == "done"


def test_a_failed_send_is_retried_then_reported(db, monkeypatch):
    from app.agent import conversation as cv, schedule as sc
    from app.db.models import Message, ScheduledTask

    monkeypatch.setattr(cv, "send_to", lambda *a, **k: "Sending to Anna Berg failed: network down. Nothing was sent.")
    t = sc.create(db, U, kind="message", text="Hi", run_at=sc.utcnow() + timedelta(seconds=10), chat_id="333", recipient_name="Anna Berg")
    for attempt in range(1, sc.MAX_ATTEMPTS + 1):
        sc.run_due(now=sc.utcnow() + timedelta(minutes=10 * attempt))
        db.expire_all()
        t = db.get(ScheduledTask, t.id)
        if attempt < sc.MAX_ATTEMPTS:
            assert (t.status, t.attempts) == ("pending", attempt) and t.run_at > sc.utcnow()  # tried again later
    assert t.status == "failed" and "network down" in t.last_result
    told = [m for m in db.query(Message).filter(Message.role == "assistant").all() if (m.meta or {}).get("notice")]
    assert len(told) == 1 and "could not be done" in told[0].content and told[0].meta["error"] is True


def test_the_assistant_knows_the_users_local_time(db):
    from app.agent import assistant

    llm = FakeLLM(say("ok"))
    assistant.respond(db, U, "remind me tomorrow at 9", client=llm, tz_offset_minutes=TEHRAN)
    system = llm.requests[0]["messages"][0]["content"]
    assert "the user's local time is" in system and "(UTC+03:30)" in system
    names = {t["function"]["name"] for t in assistant.TOOLS}
    assert {"schedule_message", "schedule_reminder", "schedule_assistant_task", "list_scheduled", "cancel_scheduled"} <= names


def test_logging_out_drops_what_was_scheduled(db):
    from app.agent import conversation as cv, schedule as sc

    sc.create(db, U, kind="reminder", text="x", run_at=sc.utcnow() + timedelta(hours=1))
    cv.forget_user_data(db, U)
    assert sc.pending(db, U) == []


@pytest.fixture()
def client(db):
    from app.agent import conversation
    from app.main import app

    conversation.sync_telegram_contacts(db, U, PEOPLE)
    with TestClient(app, headers={"X-User-Id": DEVICE}) as c:
        yield c


def test_calendar_api(client):
    soon = (datetime.utcnow() + timedelta(hours=2)).isoformat() + "Z"
    r = client.post("/api/schedule", json={"kind": "message", "text": "OR list please", "run_at": soon, "repeat": "weekdays",
                                           "chat_id": "333", "tz_offset_minutes": TEHRAN})
    assert r.status_code == 200, r.text
    task = r.json()
    assert (task["recipient_name"], task["repeat"], task["status"]) == ("Anna Berg", "weekdays", "pending")
    by_name = client.post("/api/schedule", json={"kind": "message", "text": "x", "run_at": soon, "recipient": "Hesam"})
    assert by_name.status_code == 409 and "Several" in by_name.json()["detail"]  # the app asks which Hesam
    assert client.post("/api/schedule", json={"kind": "reminder", "text": "x", "run_at": "2020-01-01T00:00:00Z"}).status_code == 400
    rem = client.post("/api/schedule", json={"kind": "reminder", "text": "Stretch", "run_at": soon}).json()
    ask = client.post("/api/schedule", json={"kind": "agent", "text": "What did I miss?", "run_at": soon}).json()
    assert ask["kind"] == "agent" and ask["chat_id"] is None
    listed = client.get("/api/schedule").json()
    assert [t["text"] for t in listed["upcoming"]] == ["OR list please", "Stretch", "What did I miss?"] and listed["history"] == []
    other = {"X-User-Id": OTHER_DEVICE}
    assert client.get("/api/schedule", headers=other).json()["upcoming"] == []
    assert client.delete(f"/api/schedule/{rem['id']}", headers=other).status_code == 404  # not theirs
    assert client.delete(f"/api/schedule/{rem['id']}").json()["status"] == "cancelled"
    ran = client.post(f"/api/schedule/{task['id']}/run").json()  # send now: a repeating one goes on
    assert ran["status"] == "pending" and ran["runs"] == 1 and ran["last_result"].startswith("Telegram is not set up")
    assert [t["status"] for t in client.get("/api/schedule").json()["history"]] == ["cancelled"]
