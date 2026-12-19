"""A user's own Telegram account, driven with Telethon (MTProto), the same protocol the Telegram apps use.

Why a user account and not a bot: a bot cannot see the account's contacts and can only answer people
who wrote to it first. Logged in as the surgeon, the assistant can message anyone in her contact list,
send voice notes, and receive their text and voice replies.

Safety rules enforced here and in agent/conversation.py:
- Messages are sent only when the surgeon asks the assistant to send them. Nobody is ever answered automatically.
- Incoming (two-way, RELAY_INCOMING=private, the default): every private message from a real person is brought into
  the surgeon's conversation and reported to her. Never bots, the account itself, deleted accounts or the Telegram
  service account 777000 (login codes never reach the conversation or ChatGPT). Groups only when the surgeon has
  written to that group from the app; channels never. RELAY_INCOMING=messaged: only people the surgeon messaged.
- Only relayed messages are downloaded (voice notes, to transcribe); other media is only described ("[photo]").

Telethon is asyncio-based and FastAPI routes here are synchronous, so each client lives in its own thread
with its own event loop; the rest of the backend calls it through the small synchronous methods below.
Every user of the app has their own account object (`accounts`, at the bottom), connected with their own login.
"""
from __future__ import annotations

import asyncio
import concurrent.futures
import io
import logging
import threading
from dataclasses import dataclass, field
from typing import Callable

from app.services.messaging import credentials

log = logging.getLogger(__name__)
MAX_LEN = 4096  # Telegram limit per text message
MAX_VOICES = 5  # voice messages transcribed per chat read
FLOOD_SLEEP_THRESHOLD = 10  # seconds: Telethon waits out shorter flood waits; longer ones reach the tools as errors


SERVICE_IDS = frozenset({"777000"})  # Telegram's own service account: login codes, security notices. Never relayed.


@dataclass
class IncomingMessage:
    user_id: str  # the sender's Telegram id
    sender_name: str
    text: str  # the text or caption; other media described in brackets ("[photo] caption")
    voice: bytes | None = None  # OGG/Opus voice note, downloaded only for chats that are relayed
    voice_seconds: int | None = None
    chat_id: str = ""  # the chat it arrived in: the sender's id for a private chat, the group's id for a group
    chat_name: str = ""  # the sender's name, or the group's title
    kind: str = "person"  # person | group
    telegram_msg_id: int | None = None


@dataclass
class TelegramUser:
    user_id: str
    name: str
    username: str | None


@dataclass
class TelegramChat:
    chat_id: str  # Telethon's id for the chat (negative for groups and channels)
    name: str
    kind: str  # person | bot | group | channel
    username: str | None
    unread: int
    last_text: str
    last_date: str | None  # ISO time, UTC
    last_out: bool  # the last message was sent by the account itself
    contact: bool = False  # a person in the account's contact list


@dataclass
class TelegramMessageView:
    id: int
    date: str | None
    sender: str
    out: bool  # sent by the account itself
    text: str
    chat: str | None = None  # in search results across chats
    voice: bytes | None = field(default=None, repr=False)  # OGG voice message, downloaded for transcription


_MEDIA = (("voice", "voice message"), ("video_note", "video message"), ("photo", "photo"), ("sticker", "sticker"),
          ("gif", "GIF"), ("video", "video"), ("audio", "audio"), ("document", "file"), ("geo", "location"),
          ("contact", "contact"), ("poll", "poll"))


def _media_kind(m) -> str | None:
    """What kind of media a message carries, in words ("photo", "voice message"), or None for plain text."""
    if getattr(m, "web_preview", None) is not None:
        return None  # a text with a link preview (Telethon also reports the preview's picture as .photo)
    for attr, label in _MEDIA:
        if getattr(m, attr, None) is not None:
            return label
    return None


def _text_of(m) -> str:
    """A message as text; media is described in brackets."""
    text = (getattr(m, "message", None) or "").strip()
    kind = _media_kind(m)
    return f"[{kind}] {text}".strip() if kind else text


async def _view(m, with_chat: bool = False) -> TelegramMessageView:
    sender = "me" if m.out else _full_name(await m.get_sender()) if m.sender_id else "unknown"
    chat = None
    if with_chat:
        c = await m.get_chat()
        chat = getattr(c, "title", None) or _full_name(c)
    return TelegramMessageView(id=m.id, date=m.date.isoformat() if m.date else None, sender=sender, out=bool(m.out),
                               text=_text_of(m), chat=chat)


def _status(s) -> str | None:
    if s is None:
        return None
    name = type(s).__name__
    if name == "UserStatusOnline":
        return "online now"
    if name == "UserStatusOffline":
        return f"last seen {s.was_online.isoformat()}"
    return {"UserStatusRecently": "recently", "UserStatusLastWeek": "within a week", "UserStatusLastMonth": "within a month"}.get(name, "hidden")


def _chat_of(e, chat_id: str) -> TelegramChat:
    """A user, bot, group or channel entity as a chat (no last message)."""
    if getattr(e, "first_name", None) is not None or getattr(e, "bot", None) is not None:
        kind = "bot" if getattr(e, "bot", False) else "person"
    elif getattr(e, "broadcast", False):
        kind = "channel"
    else:
        kind = "group"
    return TelegramChat(chat_id=str(chat_id), name=_full_name(e), kind=kind, username=getattr(e, "username", None),
                        unread=0, last_text="", last_date=None, last_out=False, contact=bool(getattr(e, "contact", False)))


def _full_name(u) -> str:
    if getattr(u, "title", None):  # a group or channel
        return u.title
    name =" ".join(filter(None, [getattr(u, "first_name", None), getattr(u, "last_name", None)])).strip()
    return name or getattr(u, "username", None) or str(getattr(u, "id", "?"))


class TelegramAccount:
    def __init__(self, user_id: str = "") -> None:
        self.user_id = user_id
        self._client = None
        self._loop: asyncio.AbstractEventLoop | None = None
        self._ready = threading.Event()
        self._thread: threading.Thread | None = None
        self.account_name: str | None = None
        self.error: str | None = None
        # set by start(): decide relevance (chat id, kind) and handle a message (both synchronous, run in a worker thread)
        self._is_relevant: Callable[[str, str], bool] = lambda _chat_id, _kind: False
        self._on_message: Callable[[IncomingMessage], None] = lambda _m: None
        self._on_contacts: Callable[[list[TelegramUser]], None] = lambda _u: None

    # ------------------------------------------------------------------ lifecycle

    @property
    def connected(self) -> bool:
        return self._ready.is_set()

    def start(self, is_relevant: Callable[[str, str], bool], on_message: Callable[[IncomingMessage], None],
              on_contacts: Callable[[list[TelegramUser]], None]) -> bool:
        self._is_relevant, self._on_message, self._on_contacts = is_relevant, on_message, on_contacts
        return self.restart()

    def restart(self) -> bool:
        """(Re)connect with the saved login, e.g. right after logging in from the app. No backend restart needed."""
        self.stop()
        self.error, self.account_name = None, None
        if not credentials.load(self.user_id).complete:
            return False
        self._thread = threading.Thread(target=self._run, name=f"telegram-{self.user_id[:8]}", daemon=True)
        self._thread.start()
        return True

    def stop(self) -> None:
        if self._client is not None and self._loop is not None and self._loop.is_running():
            try:
                asyncio.run_coroutine_threadsafe(self._client.disconnect(), self._loop).result(10)
            except Exception:
                pass
        if self._thread is not None and self._thread.is_alive():
            self._thread.join(10)
        self._client, self._thread = None, None
        self._ready.clear()

    def log_out(self) -> None:
        """End this login on Telegram's side (it disappears from Settings > Devices) and forget it here."""
        if self.connected:
            try:
                self._call(lambda: self._client.log_out(), timeout=20)
            except Exception:
                log.exception("Telegram log out failed; forgetting the session anyway")
        self.stop()
        credentials.save(self.user_id, telegram_session="")
        self.error, self.account_name = None, None

    def _run(self) -> None:
        self._loop = asyncio.new_event_loop()
        asyncio.set_event_loop(self._loop)
        try:
            self._loop.run_until_complete(self._main())
        except ValueError as e:
            self.error = f"The saved Telegram login is not valid ({e}). Use Connect Telegram in the app to log in again."
            log.error(self.error)
        except Exception as e:  # shown in the app header and in `cli check`
            self.error = f"Telegram connection failed: {e}"
            log.exception("Telegram account stopped")
        finally:
            self._ready.clear()

    async def _main(self) -> None:
        from telethon import TelegramClient, events
        from telethon.sessions import StringSession

        c = credentials.load(self.user_id)
        self._client = client = TelegramClient(StringSession(c.session), c.api_id, c.api_hash,
                                               flood_sleep_threshold=FLOOD_SLEEP_THRESHOLD, **credentials.CLIENT_PARAMS)
        await client.connect()
        if not await client.is_user_authorized():
            self.error = "The Telegram login has expired or was ended. Use Connect Telegram in the app to log in again."
            log.error(self.error)
            await client.disconnect()
            return
        me = await client.get_me()
        self.account_name = _full_name(me)
        client.add_event_handler(self._on_new_message, events.NewMessage(incoming=True))
        self._ready.set()
        self.error = None
        log.info("Telegram account connected for user %s", self.user_id[:8])  # names stay out of the log
        try:
            users = await self._contacts()
            await asyncio.get_running_loop().run_in_executor(None, self._on_contacts, users)
        except Exception:
            log.exception("Could not read the Telegram contacts")
        await client.run_until_disconnected()

    # ------------------------------------------------------------------ incoming

    async def _on_new_message(self, event) -> None:
        try:
            await self._handle_event(event)
        except Exception:
            log.exception("Error while handling a Telegram message")

    async def _handle_event(self, event) -> None:
        """One incoming message: relayed to the surgeon's conversation when the rules allow it (see the top)."""
        if getattr(event, "is_private", False):
            kind = "person"
        elif getattr(event, "is_group", False):
            kind = "group"
        else:
            return  # channels are never read
        msg = event.message
        if getattr(msg, "out", False):
            return
        sender_id = str(event.sender_id) if getattr(event, "sender_id", None) is not None else ""
        if sender_id in SERVICE_IDS:
            return  # login codes and security notices never enter the conversation
        sender = await event.get_sender()
        if sender is None and kind == "person":
            return
        if sender is not None and (getattr(sender, "bot", False) or getattr(sender, "is_self", False)
                                   or getattr(sender, "deleted", False) or str(getattr(sender, "id", "")) in SERVICE_IDS):
            return
        sender_name = _full_name(sender) if sender is not None else "someone"
        if kind == "person":
            chat_id, chat_name = sender_id, sender_name
        else:
            chat_id = str(event.chat_id)
            chat_name = _full_name(await event.get_chat())
        loop = asyncio.get_running_loop()
        if not await loop.run_in_executor(None, self._is_relevant, chat_id, kind):
            log.debug("Ignored an incoming %s message (not relayed)", kind)
            return  # privacy: not downloaded, stored or answered
        caption = (getattr(event, "raw_text", None) or "").strip()
        voice, seconds = None, None
        media = _media_kind(msg)
        if media == "voice message":
            try:
                voice = await msg.download_media(file=bytes)
            except Exception:
                log.exception("Could not download a voice message")
                caption = f"[voice message, could not be downloaded] {caption}".strip()
            seconds = getattr(getattr(msg, "file", None), "duration", None)
            text = caption
        else:
            text = f"[{media}] {caption}".strip() if media else caption  # other media: described, never downloaded
        if not text and voice is None:
            return
        incoming = IncomingMessage(user_id=sender_id, sender_name=sender_name, text=text, voice=voice, voice_seconds=seconds,
                                   chat_id=chat_id, chat_name=chat_name, kind=kind, telegram_msg_id=getattr(msg, "id", None))
        await loop.run_in_executor(None, self._on_message, incoming)

    # ------------------------------------------------------------------ outgoing (called from worker threads)

    def _call(self, coro_factory, timeout: float = 60):
        """Run a coroutine on the account's loop. On a timeout it is cancelled (so it cannot finish later alongside a
        retry) and TimeoutError is raised: what it was doing may or may not have happened on Telegram's side."""
        if not self.connected or self._loop is None:
            raise RuntimeError(self.error or "The Telegram account is not connected")
        fut = asyncio.run_coroutine_threadsafe(coro_factory(), self._loop)
        try:
            return fut.result(timeout)
        except concurrent.futures.TimeoutError:
            fut.cancel()
            raise TimeoutError(f"Telegram did not answer within {timeout:g} seconds") from None

    async def _entity(self, user_id: str):
        try:
            return await self._client.get_input_entity(int(user_id))
        except ValueError:  # not in the session cache yet: loading the contacts and chats caches them
            await self._contacts()
            try:
                return await self._client.get_input_entity(int(user_id))
            except ValueError:
                await self._client.get_dialogs(limit=None)
                return await self._client.get_input_entity(int(user_id))

    async def _contacts(self) -> list[TelegramUser]:
        from telethon.tl.functions.contacts import GetContactsRequest

        res = await self._client(GetContactsRequest(hash=0))
        return [TelegramUser(str(u.id), _full_name(u), getattr(u, "username", None))
                for u in getattr(res, "users", []) if not getattr(u, "bot", False) and not getattr(u, "deleted", False)]

    def contacts(self) -> list[TelegramUser]:
        return self._call(self._contacts)

    def send_text(self, user_id: str, text: str) -> str:
        async def go():
            entity = await self._entity(user_id)
            last = None
            for i in range(0, len(text), MAX_LEN):
                last = await self._client.send_message(entity, text[i : i + MAX_LEN], link_preview=False)
            return str(last.id) if last is not None else ""
        return self._call(go)

    def send_voice(self, user_id: str, ogg_opus: bytes) -> str:
        async def go():
            entity = await self._entity(user_id)
            f = io.BytesIO(ogg_opus)
            f.name = "voice.ogg"
            m = await self._client.send_file(entity, f, voice_note=True)
            return str(m.id)
        return self._call(go, timeout=120)

    # ------------------------------------------------------------------ the whole account, for the agent's tools
    # Only called when the user asks the assistant for something (agent/telegram_tools.py). What is read is returned
    # to the agent for that answer; a short trace of it is kept on that answer for the next few turns (assistant.py).

    def chats(self, limit: int = 30) -> list[TelegramChat]:
        """The most recent chats (people, groups, channels, bots), newest first."""
        async def go():
            out = []
            async for d in self._client.iter_dialogs(limit=limit):
                e, m = d.entity, d.message
                kind = ("bot" if getattr(e, "bot", False) else "person") if d.is_user else ("group" if d.is_group else "channel")
                out.append(TelegramChat(chat_id=str(d.id), name=d.name or _full_name(e), kind=kind, username=getattr(e, "username", None),
                                        unread=d.unread_count or 0, last_text=_text_of(m) if m else "",
                                        last_date=m.date.isoformat() if m and m.date else None, last_out=bool(m and m.out),
                                        contact=bool(getattr(e, "contact", False))))
            return out
        return self._call(go)

    def search_people(self, query: str, limit: int = 10) -> list[TelegramChat]:
        """People, groups and channels Telegram's own search finds for a name or @username (contacts and global
        results). Used only when the contacts and recent chats give nothing."""
        async def go():
            from telethon import utils
            from telethon.tl.functions.contacts import SearchRequest

            q = (query or "").strip()
            found, seen = [], set()

            def add(e):
                pid = str(utils.get_peer_id(e))
                if pid in seen or getattr(e, "deleted", False):
                    return
                seen.add(pid)
                found.append(_chat_of(e, pid))

            if q.startswith("@") and len(q) > 1:
                try:
                    add(await self._client.get_entity(q))
                except (ValueError, TypeError):
                    pass  # no such username
            text = q.lstrip("@")
            if len(text) >= 2:
                res = await self._client(SearchRequest(q=text, limit=limit))
                for e in list(getattr(res, "users", [])) + list(getattr(res, "chats", [])):
                    add(e)
            return found[:limit]
        return self._call(go)

    def get_chat(self, chat_id: str) -> TelegramChat:
        """One chat by its id (a person, bot, group or channel), looked up on Telegram. ValueError if unknown."""
        async def go():
            entity = await self._client.get_entity(await self._entity(chat_id))
            return _chat_of(entity, str(int(chat_id)))
        return self._call(go)

    def messages(self, chat_id: str, limit: int = 20, voices: int = MAX_VOICES) -> list[TelegramMessageView]:
        """The latest messages of one chat, oldest first. The newest few voice messages are downloaded (to transcribe)."""
        async def go():
            entity = await self._entity(chat_id)
            rows = []
            async for m in self._client.iter_messages(entity, limit=limit):
                view = await _view(m)
                if getattr(m, "voice", None) is not None and voices > sum(1 for r in rows if r.voice is not None):
                    view.voice = await m.download_media(file=bytes)
                rows.append(view)
            return list(reversed(rows))
        return self._call(go, timeout=120)

    def search(self, query: str, chat_id: str | None = None, limit: int = 20) -> list[TelegramMessageView]:
        """Messages containing the words, in one chat or in all chats, newest first."""
        async def go():
            entity = await self._entity(chat_id) if chat_id else None
            return [await _view(m, with_chat=True) async for m in self._client.iter_messages(entity, search=query, limit=limit)]
        return self._call(go)

    def send_to_chat(self, chat_id: str, text: str, reply_to: int | None = None) -> str:
        async def go():
            entity = await self._entity(chat_id)
            last = None
            for i in range(0, len(text), MAX_LEN):
                last = await self._client.send_message(entity, text[i : i + MAX_LEN], link_preview=False, reply_to=reply_to if i == 0 else None)
            return str(last.id) if last is not None else ""
        return self._call(go)

    def forward(self, from_chat: str, message_ids: list[int], to_chat: str) -> int:
        async def go():
            res = await self._client.forward_messages(await self._entity(to_chat), message_ids, await self._entity(from_chat))
            return len(res) if isinstance(res, list) else 1
        return self._call(go)

    def delete(self, chat_id: str, message_ids: list[int], for_everyone: bool = True) -> int:
        async def go():
            res = await self._client.delete_messages(await self._entity(chat_id), message_ids, revoke=for_everyone)
            return sum(getattr(r, "pts_count", 0) for r in res) if isinstance(res, list) else len(message_ids)
        return self._call(go)

    def mark_read(self, chat_id: str) -> None:
        async def go():
            await self._client.send_read_acknowledge(await self._entity(chat_id))
        self._call(go)

    def profile(self, chat_id: str) -> dict:
        """Name, @username, phone (if shared), bio and last seen of a person; title and members of a group."""
        async def go():
            from telethon.tl.functions.users import GetFullUserRequest

            entity = await self._client.get_entity(await self._entity(chat_id))
            info = {"name": _full_name(entity) if not getattr(entity, "title", None) else entity.title,
                    "username": getattr(entity, "username", None)}
            if getattr(entity, "first_name", None) is not None or getattr(entity, "bot", None) is not None:  # a person or bot
                full = await self._client(GetFullUserRequest(entity))
                info.update(phone=getattr(entity, "phone", None), bio=getattr(full.full_user, "about", None),
                            last_seen=_status(getattr(entity, "status", None)), is_contact=bool(getattr(entity, "contact", False)),
                            bot=bool(getattr(entity, "bot", False)))
            else:
                info.update(members=getattr(entity, "participants_count", None))
            return info
        return self._call(go)


class Accounts:
    """One TelegramAccount per user, each connected with that user's own login. The callbacks get the user id, so
    a message is only ever stored in the conversation of the user whose account received it."""

    def __init__(self) -> None:
        self._by_user: dict[str, TelegramAccount] = {}
        self._lock = threading.Lock()
        self._is_relevant: Callable[[str, str, str], bool] = lambda _user, _chat_id, _kind: False
        self._on_message: Callable[[str, IncomingMessage], None] = lambda _user, _m: None
        self._on_contacts: Callable[[str, list[TelegramUser]], None] = lambda _user, _u: None

    def configure(self, is_relevant: Callable[[str, str, str], bool], on_message: Callable[[str, IncomingMessage], None],
                  on_contacts: Callable[[str, list[TelegramUser]], None]) -> None:
        self._is_relevant, self._on_message, self._on_contacts = is_relevant, on_message, on_contacts

    def get(self, user_id: str) -> TelegramAccount:
        with self._lock:
            acc = self._by_user.get(user_id)
            if acc is None:
                acc = self._by_user[user_id] = TelegramAccount(user_id)
                acc._is_relevant = lambda chat_id, kind: self._is_relevant(user_id, chat_id, kind)
                acc._on_message = lambda m: self._on_message(user_id, m)
                acc._on_contacts = lambda users: self._on_contacts(user_id, users)
            return acc

    def restart(self, user_id: str) -> bool:
        """(Re)connect this user's account with their saved login, e.g. right after logging in from the app."""
        return self.get(user_id).restart()

    def start_all(self) -> None:
        for user_id in credentials.users_with_login():
            self.restart(user_id)

    def stop_all(self) -> None:
        with self._lock:
            all_accounts = list(self._by_user.values())
        for acc in all_accounts:
            acc.stop()


accounts = Accounts()
