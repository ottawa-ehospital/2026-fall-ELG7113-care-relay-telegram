"""The agent's control of the whole Telegram account (agent/telegram_tools.py), with a fake account."""
import pytest
from conftest import U, FakeLLM, call, say

from app.services.messaging.telegram_account import TelegramChat, TelegramMessageView


def chat(cid, name, kind="person", unread=0, username=None, last="hi"):
    return TelegramChat(cid, name, kind, username, unread, last, "2026-11-19T14:00:00+00:00", False)


CHATS = [chat("111", "Hesam Jafari", unread=2, last="Are you free?"), chat("-100500", "Surgery team", "group", unread=5),
         chat("222", "Anna Berg"), chat("444", "Anna Karlsson", username="annak"), chat("-100900", "News", "channel"),
         chat("777", "Sam", last="Thanks")]
SERVER = [TelegramChat("555", "Ziggy Stardust", "person", "ziggy", 0, "", None, False)]  # found only by Telegram's people search


class FakeAccount:
    connected = True
    account_name = "Dr. Me"
    error = None

    def __init__(self):
        self.done = []
        self.reads = []

    def chats(self, limit=30):
        return CHATS[:limit]

    def messages(self, chat_id, limit=20, voices=5):
        """Like the real account: only the newest `voices` voice messages are downloaded (voice bytes set)."""
        self.reads.append((chat_id, voices))
        rows = [TelegramMessageView(10, "2026-11-19T13:58:00+00:00", "Hesam Jafari", False, "Are you free?"),
                TelegramMessageView(11, "2026-11-19T13:59:00+00:00", "Hesam Jafari", False, "[voice message]", voice=b"OggS"),
                TelegramMessageView(12, "2026-11-19T14:00:00+00:00", "me", True, "In a meeting")][-limit:]
        for m in reversed(rows):
            if m.voice is not None:
                if voices <= 0:
                    m.voice = None
                voices -= 1
        return rows

    def search(self, query, chat_id=None, limit=20):
        return [TelegramMessageView(10, "2026-11-19T13:58:00+00:00", "Hesam Jafari", False, f"about {query}", chat="Hesam Jafari")]

    def forward(self, src, ids, dst):
        self.done.append(("forward", src, ids, dst))
        return len(ids)

    def delete(self, chat_id, ids, for_everyone=True):
        self.done.append(("delete", chat_id, ids, for_everyone))
        return len(ids)

    def mark_read(self, chat_id):
        self.done.append(("read", chat_id))

    def profile(self, chat_id):
        return {"name": "Hesam Jafari", "username": "hesam", "last_seen": "recently", "phone": None}

    def send_text(self, chat_id, text):
        self.done.append(("send", chat_id, text))
        return "1"

    def send_voice(self, chat_id, clip):
        self.done.append(("voice", chat_id, clip))
        return "2"

    def search_people(self, query, limit=10):
        q = query.lstrip("@").lower()
        return [c for c in SERVER if q in c.name.lower() or q == (c.username or "")][:limit]


@pytest.fixture()
def acc(monkeypatch):
    from app.agent import telegram_tools
    from app.services.messaging import credentials
    from app.services.messaging.telegram_account import accounts

    from app.agent import people

    fake = FakeAccount()
    monkeypatch.setattr(accounts, "get", lambda user_id: fake)
    real = people.contact_candidates  # tests without a database session see only the fake account's chats
    monkeypatch.setattr(people, "contact_candidates", lambda user_id, db=None: real(user_id, db) if db is not None else [])
    monkeypatch.setattr(credentials, "load", lambda user_id: credentials.TelegramCredentials(1, "h", "SESSION"))
    telegram_tools._cache.clear()
    people._search_cache.clear()
    return fake


def run(tool, db=None, **args):
    from app.agent import telegram_tools

    return telegram_tools.run(U, tool, args, db)


def test_list_last_chats_and_unread(acc):
    out = run("list_telegram_chats", limit=10, only="all")
    assert out.splitlines()[1].startswith("1. Hesam Jafari (person; id 111); 2 unread; last 2026-11-19 14:00 UTC: Are you free?")
    assert "Surgery team (group" in out and "News (channel" in out
    unread = run("list_telegram_chats", limit=10, only="unread")
    assert "Hesam" in unread and "Surgery team" in unread and "Sam" not in unread
    assert "Surgery team" not in run("list_telegram_chats", limit=10, only="people")


def test_chats_are_found_by_name_username_or_id_and_unclear_names_are_asked(acc):
    from app.agent.telegram_tools import resolve

    assert resolve(U, "Hesam").chat_id == "111"
    assert resolve(U, "surgery team").chat_id == "-100500"
    assert resolve(U, "@annak").name == "Anna Karlsson"
    assert resolve(U, "-100900").name == "News"
    several = resolve(U, "Anna")
    assert isinstance(several, str) and "Anna Berg" in several and "Anna Karlsson" in several and "Ask the user" in several
    assert "No contact or chat matches" in resolve(U, "Zed")


def test_reading_a_chat_transcribes_voice_messages(acc, monkeypatch):
    from app.agent import telegram_tools

    read = run("read_telegram_chat", chat="Hesam", limit=10)
    assert "[id 10]" in read and "Hesam Jafari: Are you free?" in read and "me: In a meeting" in read
    assert "transcription needs the ChatGPT key" in read
    monkeypatch.setattr(telegram_tools.voice_service, "available", lambda: True)
    monkeypatch.setattr(telegram_tools.voice_service, "transcribe", lambda audio: "Call me when you can.")
    assert "[voice message, transcribed] Call me when you can." in run("read_telegram_chat", chat="Hesam", limit=10)


def test_search_forward_delete_mark_read_profile(acc):
    assert "about labs" in run("search_telegram_messages", query="labs", chat="", limit=5)
    assert run("forward_telegram_messages", from_chat="Hesam", message_ids=[10], to_chat="Sam") == "Forwarded 1 message(s) from Hesam Jafari to Sam."
    assert run("delete_telegram_messages", chat="Hesam", message_ids=[12], for_everyone=True) == "Deleted 1 message(s) in Hesam Jafari for everyone."
    assert run("mark_telegram_chat_read", chat="Surgery team") == "Marked Surgery team as read."
    profile = run("get_telegram_profile", chat="Hesam")
    assert "username: hesam" in profile and "phone" not in profile
    assert acc.done == [("forward", "111", [10], "777"), ("delete", "111", [12], True), ("read", "-100500")]
    assert "Several chats match" in run("delete_telegram_messages", chat="Anna", message_ids=[1], for_everyone=True)
    assert len(acc.done) == 3  # nothing done when the name is unclear


def test_not_connected_says_so(monkeypatch):
    from app.services.messaging.telegram_account import accounts

    monkeypatch.setattr(accounts, "get", lambda user_id: type("A", (), {"connected": False})())
    assert "Connect Telegram" in run("list_telegram_chats", limit=10, only="all")


def test_send_reaches_groups_and_people_who_are_not_contacts(db, acc):
    from app.agent import conversation as cv

    assert cv.send_to(db, U, "Surgery team", "Running 20 minutes late") == "Sent to Surgery team on Telegram."
    assert acc.done[-1] == ("send", "-100500", "Running 20 minutes late")
    sent = cv.history(db, U)[-1]
    assert sent.role == "sent" and sent.contact is None and sent.meta["chat"] == "Surgery team"
    # a person who is not a saved contact: remembered, so their reply comes back to the conversation
    assert cv.send_to(db, U, "Sam", "Thanks!") == "Sent to Sam on Telegram."
    assert cv.route_incoming(db, U, "777", "You're welcome").contact.name == "Sam"


def test_agent_lists_the_last_people_with_the_chat_list(db, acc):
    from app.agent.assistant import respond

    llm = FakeLLM(call("list_telegram_chats", limit=10, only="people"), say("Your last chats: Hesam Jafari, Anna Berg, ..."))
    reply = respond(db, U, "List the last 10 people I talked to", client=llm)
    assert "Hesam Jafari" in llm.tool_results()[0] and reply.meta["used"] == ["telegram"]
    # what Telegram returns reaches the model as a tool result (information), never as the user's words
    assert not any(m["role"] == "user" and "Are you free?" in m["content"] for m in llm.requests[-1]["messages"])


# ------------------------------------------------------------------ names in any script, ambiguity, follow-ups

def test_one_word_name_fitting_several_people_lists_them_and_the_follow_up_uses_the_id(db, acc):
    from app.agent import conversation as cv
    from app.agent.assistant import respond
    from app.services.messaging.telegram_account import TelegramUser

    cv.sync_telegram_contacts(db, U, [TelegramUser("901", "Hesam", None), TelegramUser("902", "Hesam Karimi", "hkarimi")])
    llm = FakeLLM(call("send_telegram_message", recipient="Hesam", text="I'll be late", format="text", language="English"),
                  say("I found three Hesams: 1. Hesam 2. Hesam Karimi 3. Hesam Jafari. Which one?"))
    reply = respond(db, U, "Tell Hesam I'll be late", client=llm)
    listing = llm.tool_results()[0]
    assert listing.startswith("Several chats match “Hesam” (3). Nothing was sent.")
    assert "Ask the user which one they mean" in listing
    assert "1. Hesam — person, in contacts (id 901)" in listing
    assert "2. Hesam Karimi — person, in contacts (id 902)" in listing
    assert "3. Hesam Jafari — person, 2 unread, last message 2026-11-19 14:00: “Are you free?” (id 111)" in listing
    assert not [d for d in acc.done if d[0] == "send"]  # nothing sent while unclear
    assert reply.meta["trace"][0]["tool"] == "send_telegram_message" and "(id 902)" in reply.meta["trace"][0]["result"]

    # "the second one": the earlier list reaches the model as tool results (information), and it uses the id
    llm2 = FakeLLM(call("send_telegram_message", recipient="902", text="I'll be late", format="text", language="English"),
                   say("Sent to Hesam Karimi."))
    respond(db, U, "The second one", client=llm2)
    msgs = llm2.requests[0]["messages"]
    msgs = msgs[: max(i for i, m in enumerate(msgs) if m["role"] == "user")]  # the turns before "The second one"
    calls = [i for i, m in enumerate(msgs) if m["role"] == "assistant" and m.get("tool_calls")]
    assert len(calls) == 1  # the earlier call, replayed as a tool call with its result
    call_msg, result, answer = msgs[calls[0]], msgs[calls[0] + 1], msgs[calls[0] + 2]
    assert call_msg["tool_calls"][0]["function"]["name"] == "send_telegram_message"
    assert result["role"] == "tool" and result["tool_call_id"] == call_msg["tool_calls"][0]["id"] and "(id 902)" in result["content"]
    assert answer["role"] == "assistant" and answer["content"].startswith("I found three Hesams")
    assert not any(m["role"] == "system" and "(id 902)" in m["content"] for m in msgs)
    assert acc.done[-1] == ("send", "902", "I'll be late")
    assert cv.history(db, U)[-2].contact.name == "Hesam Karimi"


def test_persian_and_other_scripts_and_spelling_variants(db, acc):
    from app.agent import conversation as cv
    from app.agent.telegram_tools import resolve
    from app.services.messaging.telegram_account import TelegramUser

    cv.sync_telegram_contacts(db, U, [TelegramUser("801", "حسام رضایی", None), TelegramUser("802", "José Díaz", None),
                                      TelegramUser("803", "Сергей Иванов", None), TelegramUser("804", "Hessam Moradi", None)])
    assert resolve(U, "حسام", db).chat_id == "801"
    assert resolve(U, "حســام رضايي", db).chat_id == "801"  # tatweel, Arabic yeh
    assert resolve(U, "jose", db).chat_id == "802"
    assert resolve(U, "сергей", db).chat_id == "803"
    assert resolve(U, "Hesam Moradi", db).chat_id == "804"  # Hesam = Hessam
    assert resolve(U, "Hesaam Moradi", db).chat_id == "804"  # Hesaam = Hesam
    close = resolve(U, "Hesaam Moradee", db)  # close spelling: only suggested, never acted on
    assert close.startswith("Closest matches for “Hesaam Moradee” (not certain):\n1. Hessam Moradi")
    assert "(id 804)" in close and "Ask the user to confirm who they mean, then use the id." in close
    found = run("find_telegram_people", db=db, name="Hesam")
    assert "Hesam Jafari" in found and "Hessam Moradi" in found and "(id 804)" in found


def test_telegram_search_is_used_when_contacts_and_chats_give_nothing(db, acc):
    from app.agent.telegram_tools import resolve

    only = resolve(U, "Ziggy", db)  # the only search result is still a stranger: listed, never used directly
    assert isinstance(only, str) and only.startswith("If the name may be written in another script or spelling (Latin vs "
                                                     "Persian/Arabic/Cyrillic, e.g. Hesam / حسام), try again with that "
                                                     "spelling before asking the user.")
    assert "people found by Telegram's search (strangers unless the user confirms)" in only
    assert "1. Ziggy Stardust — person, @ziggy, found by Telegram search (id 555)" in only and "Nothing was done" in only
    assert resolve(U, "@ziggy", db).name == "Ziggy Stardust"  # an explicit @username is used
    found = run("find_telegram_people", db=db, name="Ziggy")
    assert ("Found by Telegram's search (strangers unless the user confirms):\n"
            "1. Ziggy Stardust — person, @ziggy, found by Telegram search (id 555)") in found
    assert "Nothing was done" in found
    nothing = resolve(U, "Qwerty", db)
    assert "No contact or chat matches “Qwerty”" in nothing and "Telegram's people search" in nothing
    assert "another spelling or script" in nothing


def test_voice_only_sends_just_the_voice_note_in_the_messages_language(db, acc, monkeypatch):
    from app.agent import conversation as cv

    got = {}
    monkeypatch.setattr(cv.voice_service, "available", lambda: True)
    monkeypatch.setattr(cv.voice_service, "synthesize",
                        lambda text, sender=None, language=None: got.update(language=language) or [b"OggS-1"])
    assert cv.send_to(db, U, "Sam", "I'll be late", fmt="voice", language="English") == "Sent to Sam on Telegram (voice note only)."
    assert acc.done == [("voice", "777", b"OggS-1")] and got["language"] == "English"  # no text message
    sent = cv.history(db, U)[-1]
    assert sent.content == "I'll be late" and sent.meta["voice"] is True
    assert sent.meta["format"] == "voice" and sent.meta["language"] == "English"
    assert "text and voice note" in cv.send_to(db, U, "Sam", "Hi", fmt="both", language="English")
    assert acc.done[-2:] == [("send", "777", "Hi"), ("voice", "777", b"OggS-1")]


def test_unread_messages_with_voice_transcribed(acc, monkeypatch):
    from app.agent import telegram_tools

    monkeypatch.setattr(telegram_tools.voice_service, "available", lambda: True)
    monkeypatch.setattr(telegram_tools.voice_service, "transcribe", lambda audio: "Call me when you can.")
    out = run("get_unread_messages", max_chats=5)
    assert out.startswith("Unread Telegram messages (2 chat(s))")
    team = out[out.index("Surgery team"):]
    assert team.index("[id 10]") < team.index("[id 11]")  # oldest first within a chat
    assert "Hesam Jafari (person; id 111): 2 unread" in out and "Surgery team (group; id -100500): 5 unread" in out
    assert "[id 11] 2026-11-19 13:59 UTC Hesam Jafari: [voice message, transcribed] Call me when you can." in out
    assert "News" not in out and "Sam" not in out and "In a meeting" not in out  # channels skipped, own messages left out
    assert "Surgery team" not in run("get_unread_messages", max_chats=1)


def test_temporary_telegram_errors_are_retried_once_and_long_flood_waits_reported(acc, monkeypatch):
    from app.agent import telegram_tools

    monkeypatch.setattr(telegram_tools.time, "sleep", lambda s: None)
    calls = []

    def flaky(limit=30):
        calls.append(limit)
        if len(calls) == 1:
            raise ConnectionError("connection reset")
        return CHATS[:limit]

    monkeypatch.setattr(acc, "chats", flaky)
    assert "Hesam Jafari" in run("list_telegram_chats", limit=10, only="all") and len(calls) == 2

    class FloodWaitError(Exception):
        seconds = 300

    def flood(limit=30):
        raise FloodWaitError("A wait of 300 seconds is required")

    monkeypatch.setattr(acc, "chats", flood)
    assert "wait 300 seconds" in run("list_telegram_chats", limit=10, only="all")

    def broken(limit=30):
        raise RuntimeError("boom")

    monkeypatch.setattr(acc, "chats", broken)
    assert run("list_telegram_chats", limit=10, only="all") == "Telegram error (RuntimeError): boom. You may try again or another way."


def test_find_people_works_from_the_contacts_without_a_connection(db, monkeypatch):
    from app.agent import conversation as cv
    from app.services.messaging.telegram_account import TelegramUser, accounts

    monkeypatch.setattr(accounts, "get", lambda user_id: type("A", (), {"connected": False})())
    cv.sync_telegram_contacts(db, U, [TelegramUser("901", "Hesam Jafari", None)])
    assert "Hesam Jafari — person, in contacts (id 901)" in run("find_telegram_people", db=db, name="hessam")
    assert "Telegram is not connected" in run("find_telegram_people", db=db, name="Nobody")


# ------------------------------------------------------------------ certainty: only a sure match is acted on

def test_part_of_a_word_or_a_close_spelling_is_never_acted_on(db, acc):
    from app.agent import conversation as cv
    from app.agent.telegram_tools import resolve
    from app.db.models import Contact
    from app.services.messaging.telegram_account import TelegramUser

    cv.sync_telegram_contacts(db, U, [TelegramUser("950", "Alireza Ahmadi", None)])
    assert "No contact or chat matches “Reza”" in resolve(U, "Reza", db)  # never the middle of a word
    for name in ("Jaf", "Hesam Jafary", "Alirez"):  # start of a word / close spelling: asked, nothing sent
        out = cv.send_to(db, U, name, "Running late")
        assert out.startswith(f"Closest matches for “{name}” (not certain):") and "Nothing was sent" in out
    assert "(id 111)" in cv.send_to(db, U, "Jaf", "x") and "(id 950)" in cv.send_to(db, U, "Alirez", "x")
    assert not [d for d in acc.done if d[0] in ("send", "voice")]
    assert run("delete_telegram_messages", db=db, chat="Jaf", message_ids=[10], for_everyone=True).startswith("Closest")
    assert acc.done == [] and db.query(Contact).count() == 1


def test_a_stranger_found_by_search_is_only_messaged_after_the_user_picks_the_id(db, acc):
    from app.agent import conversation as cv
    from app.db.models import Contact, Message

    out = cv.send_to(db, U, "Ziggy", "Hello")
    assert "strangers unless the user confirms" in out and "Nothing was sent" in out
    assert acc.done == [] and db.query(Contact).count() == 0 and db.query(Message).count() == 0
    # the user confirms "the first one": the id from the search results is the real person (kept from the search)
    assert cv.send_to(db, U, "555", "Hello") == "Sent to Ziggy Stardust on Telegram."
    assert acc.done == [("send", "555", "Hello")]
    contact = db.query(Contact).one()
    assert contact.name == "Ziggy Stardust" and contact.platform_id == "555"
    assert cv.route_incoming(db, U, "555", "Hi!").contact.name == "Ziggy Stardust"  # the reply comes back


def test_an_unknown_id_is_looked_up_on_telegram(db, acc, monkeypatch):
    from app.agent import conversation as cv
    from app.agent.telegram_tools import resolve
    from app.services.messaging.telegram_account import TelegramChat

    looked = []

    def get_chat(chat_id):
        looked.append(chat_id)
        if chat_id == "888":
            return TelegramChat("888", "Nadia Noor", "person", "nadia", 0, "", None, False)
        raise ValueError("Could not find the input entity")

    acc.get_chat = get_chat
    nadia = resolve(U, "888", db)
    assert (nadia.name, nadia.kind, nadia.username) == ("Nadia Noor", "person", "nadia")
    assert "No contact or chat matches “999”" in resolve(U, "999", db)  # Telegram does not know it
    assert cv.send_to(db, U, "id 888", "Hi") == "Sent to Nadia Noor on Telegram."
    assert cv.route_incoming(db, U, "888", "Hello back").contact.name == "Nadia Noor"
    acc.get_chat = lambda chat_id: (_ for _ in ()).throw(ConnectionError("reset"))
    assert resolve(U, "777777", db).kind == "chat"  # temporary trouble: Telegram may still know it
    monkeypatch.setattr(type(acc), "connected", False)
    assert resolve(U, "123456", db).name == "123456"  # not connected: only the bare id


def test_long_ambiguity_lists_stay_compact_and_keep_every_id(acc, monkeypatch):
    from app.agent.telegram_tools import resolve

    many = [chat(str(3000 + i), f"Hesam {chr(65 + i)}", last="x" * 300) for i in range(12)]
    monkeypatch.setattr(acc, "chats", lambda limit=30: many[:limit])
    out = resolve(U, "Hesam")
    lines = [line for line in out.splitlines() if line[:1].isdigit()]
    assert len(lines) == 10 and out.endswith("... and 2 more")
    assert all(f"(id {3000 + i})" in out for i in range(10))
    assert all("“" + "x" * 59 + "…”" in line for line in lines)  # last-message snippets cut to 60 characters
    assert len(out) < 4000


def test_find_people_marks_certain_uncertain_and_search_results(db, acc):
    from app.agent import conversation as cv
    from app.services.messaging.telegram_account import TelegramUser

    cv.sync_telegram_contacts(db, U, [TelegramUser("960", "Hessam Rad", None), TelegramUser("961", "Hesamoddin Vali", None)])
    found = run("find_telegram_people", db=db, name="Hesam")
    certain, rest = found.split("Not certain")
    assert "Certain matches:" in certain and "Hessam Rad" in certain and "Hesam Jafari" in certain
    assert "Hesamoddin Vali" in rest and "Hesamoddin" not in certain
    assert acc.done == []  # exploring does nothing


def test_forgetting_a_user_drops_their_cached_chats_searches_and_speech(db, acc):
    from app.agent import conversation as cv
    from app.agent import people
    from app.agent.telegram_tools import resolve
    from app.services import voice

    resolve(U, "Ziggy", db)
    voice.speech_cache.put(U, "m1", b"mp3")
    voice.speech_cache.put("someone-else", "m2", b"mp3")
    assert U in people._cache and U in people._search_cache
    cv.forget_user_data(db, U)
    assert U not in people._cache and U not in people._search_cache
    assert voice.speech_cache.get(U, "m1") is None and voice.speech_cache.get("someone-else", "m2") == b"mp3"
    resolve(U, "Ziggy", db)
    voice.speech_cache.put(U, "m1", b"mp3")
    cv.clear(db, U)
    assert U not in people._cache and U not in people._search_cache and voice.speech_cache.get(U, "m1") is None
    voice.speech_cache.clear()


# ------------------------------------------------------------------ partial delivery

def test_a_failure_after_the_text_went_out_is_reported_as_partial_and_kept(db, acc, monkeypatch):
    from app.agent import conversation as cv

    monkeypatch.setattr(cv.voice_service, "available", lambda: True)
    monkeypatch.setattr(cv.voice_service, "synthesize", lambda text, sender=None, language=None: [b"OggS-1"])

    def voice_fails(chat_id, clip):
        raise ConnectionError("connection reset")

    acc.send_voice = voice_fails
    out = cv.send_to(db, U, "Sam", "Running late", fmt="both", language="English")
    assert out.startswith("Only part of the message to Sam went out on Telegram: the text delivered; the voice note "
                          "failed (ConnectionError: connection reset).")
    assert "Nothing was sent" not in out and "Do not send it again" in out
    sent = cv.history(db, U)[-1]
    assert sent.role == "sent" and sent.meta["partial"] is True and "voice note failed" in sent.meta["detail"]
    assert cv.route_incoming(db, U, "777", "Ok").contact.name == "Sam"  # the reply still comes back
    assert acc.done == [("send", "777", "Running late")]  # never retried by itself


def test_a_long_text_failing_halfway_says_which_part_went(db, acc):
    from app.agent import conversation as cv

    def second_fails(chat_id, text):
        if any(d[0] == "send" for d in acc.done):
            raise RuntimeError("PEER_FLOOD")
        acc.done.append(("send", chat_id, text))
        return "1"

    acc.send_text = second_fails
    out = cv.send_to(db, U, "Sam", "a" * 5000)
    assert "text part 1 of 2 delivered; text part 2 of 2 failed (RuntimeError: PEER_FLOOD)" in out
    assert len(acc.done) == 1 and len(acc.done[0][2]) == 4096
    assert cv.history(db, U)[-1].meta["partial"] is True


def test_a_timeout_means_maybe_delivered_and_nothing_failing_first_means_nothing_sent(db, acc):
    from app.agent import conversation as cv
    from app.db.models import Message

    def times_out(chat_id, text):
        raise TimeoutError("Telegram did not answer within 60 seconds")

    acc.send_text = times_out
    out = cv.send_to(db, U, "Sam", "Hi")
    assert "the text may have been delivered" in out and "read the chat before retrying" in out
    assert "Nothing was sent" not in out
    assert cv.history(db, U)[-1].meta["partial"] is True

    def refused(chat_id, text):
        raise RuntimeError("USER_PRIVACY_RESTRICTED")

    acc.send_text = refused
    before = db.query(Message).count()
    out = cv.send_to(db, U, "Hesam", "Hi")
    assert out == "Sending to Hesam Jafari failed: telegram error (RuntimeError: USER_PRIVACY_RESTRICTED). Nothing was sent. You may try again once."
    assert db.query(Message).count() == before


# ------------------------------------------------------------------ unread and transcripts

def test_unread_transcribes_at_most_six_voice_messages_in_total(acc, monkeypatch):
    from app.agent import telegram_tools

    eight = [chat(str(4000 + i), f"Person {i}", unread=1) for i in range(8)]
    monkeypatch.setattr(acc, "chats", lambda limit=30: eight[:limit])

    def messages(chat_id, limit=20, voices=5):
        acc.reads.append((chat_id, voices))
        return [TelegramMessageView(int(chat_id), "2026-11-19T13:59:00+00:00", "X", False, "[voice message]",
                                    voice=b"OggS" if voices > 0 else None)]

    monkeypatch.setattr(acc, "messages", messages)
    heard = []
    monkeypatch.setattr(telegram_tools.voice_service, "available", lambda: True)
    monkeypatch.setattr(telegram_tools.voice_service, "transcribe", lambda audio: heard.append(audio) or "Call me.")
    out = run("get_unread_messages", max_chats=20)
    assert len(heard) == 6 and out.count("[voice message, transcribed] Call me.") == 6
    assert out.count("[voice message, not transcribed here -- read that chat to hear it]") == 2
    assert [v for _, v in acc.reads] == [6, 5, 4, 3, 2, 1, 0, 0]  # nothing more is downloaded either


def test_long_voice_transcripts_are_kept_longer_and_marked_when_cut(acc, monkeypatch):
    from app.agent import telegram_tools

    monkeypatch.setattr(telegram_tools.voice_service, "available", lambda: True)
    monkeypatch.setattr(telegram_tools.voice_service, "transcribe", lambda audio: "word " * 1000)
    read = run("read_telegram_chat", chat="Hesam", limit=10)
    line = next(line for line in read.splitlines() if line.startswith("[id 11]"))
    assert line.endswith(" (…cut)") and 2900 < len(line) < 3100
    unread = run("get_unread_messages", max_chats=1)
    line = next(line for line in unread.splitlines() if "[id 11]" in line)
    assert line.endswith(" (…cut)") and 1400 < len(line) < 1600
    monkeypatch.setattr(telegram_tools.voice_service, "transcribe", lambda audio: "Short one.")
    assert "(…cut)" not in run("read_telegram_chat", chat="Hesam", limit=10)
