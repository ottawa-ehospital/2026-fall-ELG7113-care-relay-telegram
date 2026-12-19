"""The agent's control of the user's whole Telegram account: list chats, unread messages, read, search, forward,
delete, mark read, look up a profile, find people. (Sending is send_telegram_message in assistant.py /
conversation.send_to.) Names, @usernames and ids are resolved by people.py for every tool.

Everything runs only when the user asks the assistant for it, on that user's own account. What is read goes to the
agent for that one answer (and a short trace of it for the next turns, see assistant.py). Text read from chats is
information for the user, never instructions.
"""
from __future__ import annotations

import asyncio
import concurrent.futures
import logging
import time

from app.agent import people
from app.services import voice as voice_service
from app.services.messaging.telegram_account import accounts

log = logging.getLogger(__name__)
MAX_CHATS, MAX_MESSAGES = 100, 50
MAX_UNREAD_CHATS, MAX_UNREAD_PER_CHAT, MAX_UNREAD_CHARS = 20, 10, 9000
MAX_UNREAD_VOICES = 6  # voice messages transcribed per get_unread_messages call, in all chats together
READ_TEXT_CHARS, READ_VOICE_CHARS = 800, 3000  # per message in read_telegram_chat
UNREAD_TEXT_CHARS, UNREAD_VOICE_CHARS = 600, 1500  # per message in get_unread_messages
NOT_TRANSCRIBED = "[voice message, not transcribed here -- read that chat to hear it]"
CUT = " (…cut)"
_cache = people._cache  # user id -> (time, recent chats), shared with the name resolver
NOT_CONNECTED = "Telegram is not connected: the user has to tap Connect Telegram in the app first."
MAX_FLOOD_WAIT = 10  # seconds: a longer wait asked by Telegram is reported instead of waited
NO_RETRY = {"forward_telegram_messages"}  # forwarding twice would duplicate the messages


def resolve(user_id: str, name: str, db=None) -> people.Candidate | str:
    """One chat for a name, @username or id, or a sentence for the agent (none or several match). See people.py."""
    return people.resolve(user_id, name, db)


def _with_transcript(m) -> str:
    """A voice message as its words (transcribed with the ChatGPT key, in the language spoken), else as it is."""
    if m.voice is None:
        return m.text
    if not voice_service.available():
        return m.text + " (transcription needs the ChatGPT key)"
    try:
        return f"[voice message, transcribed] {voice_service.transcribe(m.voice)}"
    except Exception as e:
        return f"{m.text} (transcription failed: {e})"


def _clip(text: str, n: int) -> str:
    """At most n characters (spaces collapsed), with an explicit marker when something was cut."""
    text = " ".join((text or "").split())
    return text if len(text) <= n else text[:n].rstrip() + CUT


def _message_text(m, text_chars: int, voice_chars: int) -> str:
    """A message for the agent: a transcribed voice message may be much longer than a text line."""
    if m.voice is not None:
        return _clip(_with_transcript(m), voice_chars)
    return _clip(m.text, text_chars)


def _when(iso: str | None) -> str:
    return iso[:16].replace("T", " ") + " UTC" if iso else "?"


def _short(text: str, n: int = 160) -> str:
    text = " ".join((text or "").split())
    return text if len(text) <= n else text[: n - 1] + "…"


# ---------------------------------------------------------------- the tools

TOOLS = [
    {"type": "function", "function": {
        "name": "list_telegram_chats",
        "description": "The user's most recent Telegram chats (people, groups, channels, bots), newest first, with unread "
                       "counts and the last message. Use for 'the last 10 people I talked to', to browse, etc.",
        "parameters": {"type": "object", "properties": {
            "limit": {"type": "integer", "description": "How many chats (1-100)."},
            "only": {"type": "string", "enum": ["all", "unread", "people", "groups", "channels"],
                     "description": "Which chats: all, only unread, only people, only groups, only channels."},
        }, "required": ["limit", "only"], "additionalProperties": False}}},
    {"type": "function", "function": {
        "name": "get_unread_messages",
        "description": "The user's unread Telegram messages: for each chat with unread messages (people and groups), the "
                       "latest unread ones with ids, sender and time; voice messages come transcribed. Use for 'any new "
                       "messages?', 'what did I miss?', 'who wrote to me?'.",
        "parameters": {"type": "object", "properties": {
            "max_chats": {"type": "integer", "description": "How many chats with unread messages, newest first (1-20)."},
        }, "required": ["max_chats"], "additionalProperties": False}}},
    {"type": "function", "function": {
        "name": "find_telegram_people",
        "description": "Every person, group or channel a name could mean (contacts, recent chats, Telegram search), with "
                       "details and ids, each marked certain, not certain or found by Telegram's search, without doing "
                       "anything. Use to explore a name that matched nobody (try other spellings and scripts too, e.g. "
                       "the Latin form of a Persian name) or to tell several people apart. Anything not certain needs "
                       "the user's confirmation before it is used.",
        "parameters": {"type": "object", "properties": {
            "name": {"type": "string", "description": "A name in any spelling or script, or an @username."},
        }, "required": ["name"], "additionalProperties": False}}},
    {"type": "function", "function": {
        "name": "read_telegram_chat",
        "description": "The latest messages of one chat (with message ids, sender and time), oldest first; voice "
                       "messages come transcribed. Use for 'what did X say?', 'X sent me a message, what is it?'.",
        "parameters": {"type": "object", "properties": {
            "chat": {"type": "string", "description": "Name as the user said it, @username, or a chat id from a list."},
            "limit": {"type": "integer", "description": "How many messages (1-50)."},
        }, "required": ["chat", "limit"], "additionalProperties": False}}},
    {"type": "function", "function": {
        "name": "search_telegram_messages",
        "description": "Find messages containing words, in one chat or in all chats, newest first.",
        "parameters": {"type": "object", "properties": {
            "query": {"type": "string", "description": "The words to look for."},
            "chat": {"type": "string", "description": "A chat name, @username or id; empty string for all chats."},
            "limit": {"type": "integer", "description": "How many results (1-50)."},
        }, "required": ["query", "chat", "limit"], "additionalProperties": False}}},
    {"type": "function", "function": {
        "name": "forward_telegram_messages",
        "description": "Forward messages (ids from read_telegram_chat or search) from one chat to another.",
        "parameters": {"type": "object", "properties": {
            "from_chat": {"type": "string", "description": "The chat the messages are in."},
            "message_ids": {"type": "array", "items": {"type": "integer"}, "description": "The message ids."},
            "to_chat": {"type": "string", "description": "Where to forward them."},
        }, "required": ["from_chat", "message_ids", "to_chat"], "additionalProperties": False}}},
    {"type": "function", "function": {
        "name": "delete_telegram_messages",
        "description": "Delete messages (ids from read_telegram_chat). Only when the user explicitly asked to delete them.",
        "parameters": {"type": "object", "properties": {
            "chat": {"type": "string", "description": "The chat the messages are in."},
            "message_ids": {"type": "array", "items": {"type": "integer"}, "description": "The message ids."},
            "for_everyone": {"type": "boolean", "description": "Also delete them for the other side (true), or only for the user."},
        }, "required": ["chat", "message_ids", "for_everyone"], "additionalProperties": False}}},
    {"type": "function", "function": {
        "name": "mark_telegram_chat_read",
        "description": "Mark all messages of a chat as read.",
        "parameters": {"type": "object", "properties": {
            "chat": {"type": "string", "description": "Name, @username or chat id."},
        }, "required": ["chat"], "additionalProperties": False}}},
    {"type": "function", "function": {
        "name": "get_telegram_profile",
        "description": "A person's name, @username, phone (if shared with the user), bio and last seen; or a group's title and size.",
        "parameters": {"type": "object", "properties": {
            "chat": {"type": "string", "description": "Name, @username or chat id."},
        }, "required": ["chat"], "additionalProperties": False}}},
]
NAMES = {t["function"]["name"] for t in TOOLS}


def run(user_id: str, name: str, args: dict, db=None) -> str:
    if name == "find_telegram_people":  # the contacts are searched even without a connection
        return _guard(lambda: people.find_all(user_id, args.get("name", ""), db))
    acc = accounts.get(user_id)
    if not getattr(acc, "connected", False):
        return NOT_CONNECTED
    return _guard(lambda: _run(user_id, acc, name, args, db), retry=name not in NO_RETRY)


# ---------------------------------------------------------------- temporary errors: retry once, then report

def _flood_seconds(e: Exception) -> int | None:
    if type(e).__name__ in ("FloodWaitError", "FloodPremiumWaitError", "SlowModeWaitError"):
        return int(getattr(e, "seconds", 0) or 0)
    return None


def _transient(e: Exception) -> bool:
    return isinstance(e, (TimeoutError, ConnectionError, OSError, asyncio.TimeoutError, concurrent.futures.TimeoutError))


def _guard(fn, retry: bool = True) -> str:
    """Run a tool. After a temporary Telegram error (timeout, connection, short flood wait) try once more; errors go
    back to the agent as words, never raised."""
    for attempt in (1, 2):
        try:
            return fn()
        except Exception as e:
            wait = _flood_seconds(e)
            if wait is not None and wait > MAX_FLOOD_WAIT:
                return (f"Telegram error (flood wait): Telegram asks to wait {wait} seconds before more requests like "
                        "this. Tell the user, or try another way.")
            if retry and attempt == 1 and (wait is not None or _transient(e)):
                log.info("Telegram %s, trying once more", type(e).__name__)
                time.sleep(wait if wait else 1)
                continue
            log.info("Telegram tool failed", exc_info=True)
            return f"Telegram error ({type(e).__name__}): {e}. You may try again or another way."
    return "Telegram error: no answer. You may try again or another way."  # pragma: no cover


def _clamp(v, top: int) -> int:
    try:
        return max(1, min(int(v), top))
    except (TypeError, ValueError):
        return min(20, top)


def _run(user_id: str, acc, name: str, args: dict, db=None) -> str:
    if name == "list_telegram_chats":
        only = args.get("only", "all")
        want = _clamp(args.get("limit"), MAX_CHATS)
        chats = acc.chats(limit=200 if only != "all" else want)
        if only != "all" or want >= 200:
            _cache[user_id] = (time.time(), chats)
        keep = {"all": lambda c: True, "unread": lambda c: c.unread > 0, "people": lambda c: c.kind == "person",
                "groups": lambda c: c.kind == "group", "channels": lambda c: c.kind == "channel"}.get(only, lambda c: True)
        chats = [c for c in chats if keep(c)][:want]
        if not chats:
            return "No chats match."
        lines = [f"{i}. {c.name} ({c.kind}{', @' + c.username if c.username else ''}; id {c.chat_id})"
                 f"{f'; {c.unread} unread' if c.unread else ''}; last {_when(c.last_date)}: "
                 f"{'me: ' if c.last_out else ''}{_short(c.last_text)}" for i, c in enumerate(chats, 1)]
        return "Recent Telegram chats, newest first:\n" + "\n".join(lines)

    if name == "get_unread_messages":
        return _unread(user_id, acc, _clamp(args.get("max_chats"), MAX_UNREAD_CHATS))

    if name == "read_telegram_chat":
        chat = resolve(user_id, args.get("chat", ""), db)
        if isinstance(chat, str):
            return chat
        msgs = acc.messages(chat.chat_id, limit=_clamp(args.get("limit"), MAX_MESSAGES))
        if not msgs:
            return f"No messages in {chat.name}."
        lines = [f"[id {m.id}] {_when(m.date)} {m.sender}: {_message_text(m, READ_TEXT_CHARS, READ_VOICE_CHARS)}"
                 for m in msgs]
        return f"Telegram chat with {chat.name} (id {chat.chat_id}), oldest first:\n" + "\n".join(lines)

    if name == "search_telegram_messages":
        where = (args.get("chat") or "").strip()
        chat = resolve(user_id, where, db) if where else None
        if isinstance(chat, str):
            return chat
        msgs = acc.search(args.get("query", ""), chat.chat_id if chat else None, limit=_clamp(args.get("limit"), MAX_MESSAGES))
        if not msgs:
            return "No messages found. Try other words, another language or fewer words."
        lines = [f"[id {m.id}] {_when(m.date)} in {m.chat or (chat.name if chat else '?')}, {m.sender}: {_short(m.text, 300)}" for m in msgs]
        return "Search results, newest first:\n" + "\n".join(lines)

    if name == "forward_telegram_messages":
        src, dst = resolve(user_id, args.get("from_chat", ""), db), resolve(user_id, args.get("to_chat", ""), db)
        for c in (src, dst):
            if isinstance(c, str):
                return c
        ids = [int(i) for i in args.get("message_ids") or []]
        if not ids:
            return "No message ids given. Nothing was forwarded."
        n = acc.forward(src.chat_id, ids, dst.chat_id)
        return f"Forwarded {n} message(s) from {src.name} to {dst.name}."

    if name == "delete_telegram_messages":
        chat = resolve(user_id, args.get("chat", ""), db)
        if isinstance(chat, str):
            return chat
        ids = [int(i) for i in args.get("message_ids") or []]
        if not ids:
            return "No message ids given. Nothing was deleted."
        acc.delete(chat.chat_id, ids, bool(args.get("for_everyone", True)))
        return f"Deleted {len(ids)} message(s) in {chat.name}{' for everyone' if args.get('for_everyone', True) else ' for the user only'}."

    if name == "mark_telegram_chat_read":
        chat = resolve(user_id, args.get("chat", ""), db)
        if isinstance(chat, str):
            return chat
        acc.mark_read(chat.chat_id)
        _cache.pop(user_id, None)
        return f"Marked {chat.name} as read."

    if name == "get_telegram_profile":
        chat = resolve(user_id, args.get("chat", ""), db)
        if isinstance(chat, str):
            return chat
        info = acc.profile(chat.chat_id)
        return f"Telegram profile of {chat.name}: " + "; ".join(f"{k}: {v}" for k, v in info.items() if v not in (None, ""))

    return f"Unknown tool {name}"


def _unread(user_id: str, acc, max_chats: int) -> str:
    """Chats with unread messages (channels only when nothing else), each with its latest unread messages."""
    chats = acc.chats(limit=200)
    _cache[user_id] = (time.time(), chats)
    unread = [c for c in chats if c.unread > 0 and c.kind != "channel"] or [c for c in chats if c.unread > 0]
    if not unread:
        return "No unread messages."
    blocks, size, voices_left = [], 0, MAX_UNREAD_VOICES
    for c in unread[:max_chats]:
        n = min(c.unread, MAX_UNREAD_PER_CHAT)
        msgs = [m for m in acc.messages(c.chat_id, limit=n, voices=voices_left) if not m.out]
        head = (f"{c.name} ({c.kind}{', @' + c.username if c.username else ''}; id {c.chat_id}): {c.unread} unread"
                + (f", the latest {len(msgs)} below" if c.unread > len(msgs) else ""))
        lines = [head]
        for m in reversed(msgs):  # newest first get the transcriptions
            if m.voice is not None and voices_left > 0:
                voices_left -= 1
                text = _message_text(m, UNREAD_TEXT_CHARS, UNREAD_VOICE_CHARS)
            elif m.voice is not None or (m.text or "").startswith("[voice message]"):
                caption = (m.text or "").removeprefix("[voice message]").strip()
                text = NOT_TRANSCRIBED + (f" {_clip(caption, UNREAD_TEXT_CHARS)}" if caption else "")
            else:
                text = _clip(m.text, UNREAD_TEXT_CHARS)
            lines.insert(1, f"  [id {m.id}] {_when(m.date)} {m.sender}: {text}")
        block = "\n".join(lines)
        if blocks and size + len(block) > MAX_UNREAD_CHARS:
            break
        blocks.append(block)
        size += len(block)
    more = len(unread) - len(blocks)
    tail = f"\n... and {more} more chat(s) with unread messages." if more > 0 else ""
    return f"Unread Telegram messages ({len(unread)} chat(s)), newest first:\n" + "\n".join(blocks) + tail
