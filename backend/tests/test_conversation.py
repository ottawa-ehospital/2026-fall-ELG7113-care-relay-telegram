"""The assistant's turns, with ChatGPT replaced by a scripted fake (conftest.FakeLLM), on the test database."""
import json

from conftest import U, U2, FakeLLM, call, say

from app.services.messaging.telegram_account import TelegramUser

USERS = [TelegramUser("111", "Dr. Lee", "drlee"), TelegramUser("222", "Anna Berg", None), TelegramUser("444", "Anna Karlsson", None)]


def roles(db):
    from app.agent import conversation as cv

    return [m.role for m in cv.history(db, U)]


def test_contact_request_sends_right_away_with_only_the_users_words(db):
    from app.agent import conversation as cv
    from app.agent.assistant import respond

    cv.sync_telegram_contacts(db, U, USERS)
    llm = FakeLLM(call("send_telegram_message", recipient="Lee", text="Are you free tonight?", format="text", language="English"), say("Sent to Dr. Lee."))
    respond(db, U, "Ask Lee whether he is free tonight", client=llm)
    assert roles(db) == ["surgeon", "sent", "assistant"]
    sent = [m for m in cv.history(db, U) if m.role == "sent"][0]
    assert sent.contact.name == "Dr. Lee" and sent.content == "Are you free tonight?"
    assert "only logged" in llm.tool_results()[0]  # Telegram is not set up in tests


def test_several_matches_the_agent_asks_and_sends_nothing(db):
    from app.agent import conversation as cv
    from app.agent.assistant import respond

    cv.sync_telegram_contacts(db, U, USERS)
    llm = FakeLLM(call("send_telegram_message", recipient="Anna", text="Lunch?", format="text", language="English"),
                  say("Two contacts match Anna: Anna Berg, Anna Karlsson. Which one?"))
    respond(db, U, "Ask Anna about lunch", client=llm)
    assert "Several chats match" in llm.tool_results()[0]
    assert roles(db) == ["surgeon", "assistant"]  # nothing sent
    llm2 = FakeLLM(call("send_telegram_message", recipient="Anna Berg", text="Lunch?", format="text", language="English"), say("Sent to Anna Berg."))
    respond(db, U, "Anna Berg", client=llm2)
    assert roles(db) == ["surgeon", "assistant", "surgeon", "sent", "assistant"]
    assert any(m.get("content") == "Ask Anna about lunch" for m in llm2.requests[0]["messages"])  # earlier turns in context


def test_replies_are_shown_and_given_to_the_model_as_information(db):
    from app.agent import conversation as cv
    from app.agent.assistant import respond

    cv.sync_telegram_contacts(db, U, USERS)
    cv.send_to(db, U, "Lee", "Are you free tonight?")
    cv.route_incoming(db, U, "111", "Yes, after 8.")
    llm = FakeLLM(say("Dr. Lee is free after 8."))
    respond(db, U, "What did Lee say?", client=llm)
    tool_lines = "\n".join(m["content"] for m in llm.requests[0]["messages"] if m["role"] == "tool").split("\n")
    assert any(line.startswith("Telegram from Dr. Lee (id 111)") and "after 8" in line for line in tool_lines)
    assert not any("after 8" in m["content"] for m in llm.requests[0]["messages"] if m["role"] == "system")
    assert roles(db) == ["sent", "received", "surgeon", "assistant"]


def test_memory_is_saved_found_and_kept_per_user(db):
    from app.agent import memory
    from app.agent.assistant import respond

    llm = FakeLLM(call("save_memory", about="Hesam", text="Hesam's new number is +1 647 555 0100."), say("Saved."))
    reply = respond(db, U, "Remember Hesam's new number +1 647 555 0100", client=llm)
    assert reply.meta["used"] == ["memory"] and llm.tool_results()[0].startswith("Saved (id ")
    llm2 = FakeLLM(call("search_memory", query="Hesam number"), say("+1 647 555 0100"))
    respond(db, U, "What is Hesam's number?", client=llm2)
    assert "+1 647 555 0100" in llm2.tool_results()[0]
    assert memory.search(db, U2, "Hesam") == []  # another user never sees it
    found = memory.search(db, U, "")
    assert memory.run(db, U2, "delete_memory", {"memory_id": found[0].id}) == "No saved memory with that id."
    assert memory.run(db, U, "delete_memory", {"memory_id": found[0].id}) == "Deleted."
    assert memory.run(db, U, "search_memory", {"query": ""}) == "Nothing has been saved yet."


def test_without_the_key_the_conversation_says_so(db):
    from app.agent.assistant import respond

    reply = respond(db, U, "Who wrote to me?")
    assert "ChatGPT key" in reply.content and reply.meta["error"] is True


def test_errors_from_chatgpt_are_shown(db):
    from app.agent.assistant import respond

    class Broken(FakeLLM):
        def _create(self, **kw):
            raise RuntimeError("rate limited")

    reply = respond(db, U, "Hello", client=Broken())
    assert reply.content == "ChatGPT error: rate limited" and roles(db) == ["surgeon", "assistant"]


def test_when_the_tool_rounds_run_out_the_agent_says_honestly_what_was_done(db):
    from app.agent.assistant import MAX_TOOL_ROUNDS, respond

    llm = FakeLLM(*[call("search_memory", query="Hesam")] * MAX_TOOL_ROUNDS,
                  say("I searched the memory but found nothing about Hesam yet."))
    reply = respond(db, U, "Find everything about Hesam", client=llm)
    assert MAX_TOOL_ROUNDS == 16 and len(llm.requests) == MAX_TOOL_ROUNDS + 1
    assert llm.requests[-1]["tool_choice"] == "none" and "tool_choice" not in llm.requests[0]
    assert reply.content == "I searched the memory but found nothing about Hesam yet." and reply.meta["used"] == ["memory"]
    assert len(json.dumps(reply.meta["trace"], ensure_ascii=False)) <= 6000  # oldest results dropped


def test_the_user_message_keeps_voice_meta(db):
    from app.agent import conversation as cv
    from app.agent.assistant import respond

    respond(db, U, "Hello", via_voice=True, client=FakeLLM(say("Hi!")), extra_meta={"voice_input": True, "seconds": 2.5})
    first = cv.history(db, U)[0]
    assert first.meta == {"via_voice": True, "voice_input": True, "seconds": 2.5}


def test_messages_added_quickly_keep_their_order(db):
    from app.agent import conversation as cv

    for i in range(40):
        cv.add(db, U, "surgeon" if i % 2 == 0 else "assistant", f"m{i}")
    db.commit()
    history = cv.history(db, U)
    assert [m.content for m in history] == [f"m{i}" for i in range(40)]
    times = [m.created_at for m in history]
    assert all(a < b for a, b in zip(times, times[1:]))  # strictly increasing, even on a coarse clock


def test_the_tool_trace_stays_on_the_answer_for_the_model(db):
    from app.agent.assistant import respond

    llm = FakeLLM(call("search_memory", query="x"), say("Nothing yet."))
    reply = respond(db, U, "Anything about x?", client=llm)
    assert reply.meta["trace"][0]["tool"] == "search_memory"  # kept in the database (the API leaves it out)
