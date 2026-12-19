"""Each user's conversation, their Telegram contacts, and sending/receiving on their Telegram account.

Every function takes the user_id and only reads or writes that user's rows: users never see each other's
conversation, contacts or Telegram messages.

Rules:
- A message leaves the user's account only when the user asked the assistant to send it.
- Two-way (RELAY_INCOMING=private, the default): every private Telegram message from a real person comes into the
  user's conversation (voice notes transcribed, other media described) and the assistant tells the user what was said
  (agent/relay.py). Never bots, the account itself, deleted accounts or Telegram's service account 777000 (login
  codes). Groups only when the user has written to that group from the app; channels never.
  RELAY_INCOMING=messaged: only people and groups the user has messaged from this app.
  Every other chat is ignored: not downloaded, transcribed, stored or answered.
- The assistant never answers anyone by itself.
"""
from __future__ import annotations

import logging
import threading
from dataclasses import replace
from datetime import datetime, timedelta, timezone

from sqlalchemy.orm import Session

from app.agent import people
from app.config import get_settings
from app.db.database import get_session_factory
from app.db.models import Contact, Message
from app.services import voice as voice_service
from app.services.messaging import get_messenger

log = logging.getLogger(__name__)
HISTORY_LIMIT = 200
CLIENT_ID_LOOKBACK = 200  # the user's latest messages checked for a repeated client_id (a retried request)
INCOMING_LOOKBACK = 300  # the user's latest messages checked for an incoming message stored twice
SENT_LOOKBACK = 1000  # the user's latest messages checked for a group they wrote to from the app
SERVICE_IDS = frozenset({"777000"})  # Telegram's service account (login codes): never stored, never sent to ChatGPT

_clock_lock = threading.Lock()
_last_time: datetime | None = None
_user_locks: dict[str, threading.Lock] = {}
_user_locks_guard = threading.Lock()


def user_lock(user_id: str) -> threading.Lock:
    """One lock per user, for "check, then insert" steps that two requests (or two incoming updates) could race on.
    In-process only: run the backend as one process (one uvicorn worker)."""
    with _user_locks_guard:
        lock = _user_locks.get(user_id)
        if lock is None:
            lock = _user_locks[user_id] = threading.Lock()
        return lock


# ---------------------------------------------------------------- the conversation

def _next_time() -> datetime:
    """Now, but always later than the previous message of this process: messages added right after each other (the
    user's message and the answer) keep their order even on a clock with coarse resolution."""
    global _last_time
    with _clock_lock:
        now = datetime.now(timezone.utc)
        if _last_time is not None and now <= _last_time:
            now = _last_time + timedelta(microseconds=1)
        _last_time = now
        return now


def add(db: Session, user_id: str, role: str, content: str, contact_id: str | None = None, **meta) -> Message:
    m = Message(user_id=user_id, role=role, content=content, contact_id=contact_id, meta=meta, created_at=_next_time())
    db.add(m)
    db.flush()
    return m


def has_client_id(db: Session, user_id: str, client_id: str | None) -> bool:
    """Whether a message of the user with this client_id (one id per turn, made by the app and reused when it retries
    that turn) is already stored: then that turn was already received and must not run again."""
    if not client_id:
        return False
    rows = (db.query(Message).filter(Message.user_id == user_id, Message.role == "surgeon")
            .order_by(Message.created_at.desc()).limit(CLIENT_ID_LOOKBACK).all())
    return any((m.meta or {}).get("client_id") == client_id for m in rows)


def claim_turn(db: Session, user_id: str, content: str, client_id: str | None = None, **meta) -> Message | None:
    """Store the user's message for a new turn, or None when this client_id was already received (a retry, or the same
    request arriving twice at once): the check and the insert happen under the user's lock and are committed before it
    is released, so two concurrent copies of one turn can never both run the agent."""
    if client_id:
        meta["client_id"] = client_id
    with user_lock(user_id):
        if has_client_id(db, user_id, client_id):
            return None
        m = add(db, user_id, "surgeon", content, **meta)
        db.commit()
        return m


def release_turn(db: Session, m: Message, content: str) -> None:
    """A claimed turn that could not be used (e.g. the voice message could not be transcribed): its content says why,
    and its client_id is removed so the app may retry the same turn."""
    m.content = content
    m.meta = {k: v for k, v in (m.meta or {}).items() if k != "client_id"}  # a new dict, so SQLAlchemy saves it
    db.flush()


def _forget_cached(user_id: str) -> None:
    """What is kept in memory for this user: their recent chats, people-search results and spoken answers."""
    people.forget(user_id)
    voice_service.speech_cache.forget_user(user_id)


def history(db: Session, user_id: str, limit: int = HISTORY_LIMIT) -> list[Message]:
    """This user's latest messages, oldest first."""
    rows = db.query(Message).filter(Message.user_id == user_id).order_by(Message.created_at.desc()).limit(limit).all()
    return list(reversed(rows))


def clear(db: Session, user_id: str) -> None:
    db.query(Message).filter(Message.user_id == user_id).delete()
    db.commit()
    _forget_cached(user_id)


def forget_user_data(db: Session, user_id: str) -> None:
    """After logging out of Telegram: delete this user's conversation, contacts and saved memories, so the next person
    who logs in on this app install starts empty. Reports of incoming messages still waiting are cancelled."""
    from app.agent import relay
    from app.db.models import Memory

    with user_lock(user_id):  # an incoming message being stored right now either lands before this or not at all
        _epochs[user_id] = _epochs.get(user_id, 0) + 1
        relay.cancel_user(user_id)
        db.query(Memory).filter(Memory.user_id == user_id).delete()
        from app.agent import schedule

        schedule.forget_user(db, user_id)  # nothing scheduled by them runs after they log out
        db.query(Message).filter(Message.user_id == user_id).delete()
        db.query(Contact).filter(Contact.user_id == user_id).delete()
        db.commit()
    _forget_cached(user_id)


_epochs: dict[str, int] = {}  # bumped when a user's data is forgotten (logout)


def epoch(user_id: str) -> int:
    return _epochs.get(user_id, 0)


def contacts_of(db: Session, user_id: str) -> list[Contact]:
    return db.query(Contact).filter(Contact.user_id == user_id, Contact.authorized.is_(True)).all()


# ---------------------------------------------------------------- contacts of the connected Telegram account

def find_contacts(db: Session, user_id: str, name: str | None) -> list[Contact]:
    """All of the user's contacts a spoken name ("Hesam", "Dr. Hesam", "Anna Berg", "حسام") fits, from the strictest
    rule that finds anyone (see people.py). More than one result means the user has to choose."""
    hits = people.match(name or "", people.contact_candidates(user_id, db))
    rows = {c.id: c for c in contacts_of(db, user_id)}
    found = [rows[h.contact_id] for h in hits if h.contact_id in rows]
    return sorted(found, key=lambda c: (not c.platform_id, c.name))


def find_contact(db: Session, user_id: str, name: str | None) -> Contact | None:
    hits = find_contacts(db, user_id, name)
    return hits[0] if hits else None


def sync_telegram_contacts(db: Session, user_id: str, users) -> int:
    """Copy this user's Telegram contact list into their contacts, keeping names up to date. Returns how many are new."""
    by_pid = {c.platform_id: c for c in db.query(Contact).filter(Contact.user_id == user_id, Contact.platform_id.isnot(None)).all()}
    count = 0
    for u in users:
        existing = by_pid.get(u.user_id)
        if existing:
            existing.name = existing.telegram_name = u.name
            continue
        db.add(Contact(user_id=user_id, name=u.name, platform_id=u.user_id, telegram_name=u.name, authorized=True))
        count += 1
    db.commit()
    return count


# ---------------------------------------------------------------- sending

def sender_name(user_id: str) -> str:
    """Who the messages are from: the name of the user's connected Telegram account (REQUESTING_SURGEON until then)."""
    from app.services.messaging.telegram_account import accounts

    return accounts.get(user_id).account_name or get_settings().requesting_surgeon


FORMATS = ("text", "voice", "both")


def send_to(db: Session, user_id: str, name: str, text: str, voice: bool = False, *, fmt: str | None = None,
            language: str | None = None) -> str:
    """Send the user's message to the person or chat they named, from their own Telegram account. Returns what
    happened, in words for the assistant. Nothing is sent when the name matches no one or several chats.

    fmt: "text", "voice" (only a voice note) or "both"; without it, voice=True means text and voice note.
    language: the language of the text (the voice note's disclosure line is spoken in it)."""
    text = (text or "").strip()
    if not text:
        return "Nothing to send: the message is empty."
    fmt = fmt if fmt in FORMATS else ("both" if voice else "text")
    language = (language or "").strip() or None
    messenger = get_messenger(user_id)
    target = people.resolve(user_id, name, db, nothing="Nothing was sent")
    if isinstance(target, str):
        return target
    contact = db.get(Contact, target.contact_id) if target.contact_id else None
    if contact is None and target.chat_id:
        contact = db.query(Contact).filter(Contact.user_id == user_id, Contact.platform_id == target.chat_id).first()
    if contact is None and target.chat_id and target.kind == "chat":  # an id Telegram could not describe right now
        heard = heard_from(db, user_id, target.chat_id)  # someone who wrote in: their name and kind are known
        if heard:
            target = replace(target, name=heard[0], kind=heard[1])
    if messenger.configured() and not target.chat_id:
        return f"{target.name} has no Telegram account linked. Nothing was sent."
    if contact is None and target.kind == "person" and target.chat_id:
        # remember them, so their replies come back to the conversation
        contact = Contact(user_id=user_id, name=target.name, platform_id=target.chat_id, telegram_name=target.name, authorized=True)
        db.add(contact)
        db.flush()
    shown = contact.name if contact else target.name
    chat_name = None if contact else target.name
    clips = None
    if fmt in ("voice", "both"):
        if not voice_service.available():
            return "Voice notes need the ChatGPT key. Nothing was sent."
        try:
            clips = voice_service.synthesize(text, sender_name(user_id), language)
        except Exception as e:
            return f"Could not create the voice note ({e}). Nothing was sent. You may try again, or send it as text."
    body = text  # exactly the user's words, from their own account
    outcome = messenger.send(target.chat_id or "-", body, clips, text_too=fmt != "voice")
    if not outcome.sent:  # truly nothing went out
        db.rollback()
        return f"Sending to {shown} failed: {outcome.detail}. Nothing was sent. You may try again once."
    extra = {"chat": chat_name} if chat_name else {}
    if target.chat_id:
        extra["chat_id"] = str(target.chat_id)  # their replies are matched to this chat (groups: only after this)
    if outcome.partial:
        extra["partial"] = True
    # stored whenever anything was (or may have been) delivered, so the recipient's reply comes back
    add(db, user_id, "sent", body, contact.id if contact else None, voice=bool(clips), format=fmt, language=language,
        simulated=outcome.simulated, detail=outcome.detail, **extra)
    db.commit()
    if outcome.partial:
        return (f"Only part of the message to {shown} went out on Telegram: {outcome.detail} Do not send it again "
                "by yourself: tell the user exactly what was delivered and what was not, and send only a missing part "
                "if they ask.")
    if outcome.simulated:
        return f"Telegram is not set up, so the message to {shown} was only logged, not delivered."
    how = {"text": "", "voice": " (voice note only)", "both": " (text and voice note)"}[fmt]
    return f"Sent to {shown} on Telegram{how}."


# ---------------------------------------------------------------- receiving

def _messaged_contact(db: Session, user_id: str, platform_id: str) -> Contact | None:
    """This user's contact with this Telegram id, if the user has messaged them from the app."""
    contact = db.query(Contact).filter(Contact.user_id == user_id, Contact.platform_id == str(platform_id),
                                       Contact.authorized.is_(True)).first()
    if contact and db.query(Message).filter(Message.user_id == user_id, Message.role == "sent", Message.contact_id == contact.id).first():
        return contact
    return None


def _sent_to_chat(db: Session, user_id: str, chat_id: str) -> bool:
    """Whether the user has sent a message to this chat (e.g. a group) from the app."""
    rows = (db.query(Message).filter(Message.user_id == user_id, Message.role == "sent")
            .order_by(Message.created_at.desc()).limit(SENT_LOOKBACK).all())
    return any(str((m.meta or {}).get("chat_id") or "") == chat_id for m in rows)


def should_relay(db: Session, user_id: str, chat_id: str, kind: str = "person") -> bool:
    """Whether an incoming message in this chat is brought into the user's conversation (see the rules at the top).
    The Telegram layer has already left out bots, the account itself and deleted accounts."""
    chat_id = str(chat_id or "")
    if not chat_id or chat_id in SERVICE_IDS:
        return False
    if kind == "group":
        return _sent_to_chat(db, user_id, chat_id)
    if kind != "person":
        return False  # channels
    if get_settings().relay_incoming == "messaged":
        return _messaged_contact(db, user_id, chat_id) is not None or _sent_to_chat(db, user_id, chat_id)
    return True


def _already_stored(db: Session, user_id: str, chat_id: str, telegram_msg_id) -> bool:
    if telegram_msg_id is None:
        return False
    rows = (db.query(Message).filter(Message.user_id == user_id, Message.role == "received")
            .order_by(Message.created_at.desc()).limit(INCOMING_LOOKBACK).all())
    return any(str((m.meta or {}).get("chat_id")) == chat_id and (m.meta or {}).get("telegram_msg_id") == telegram_msg_id
               for m in rows)


def heard_from(db: Session, user_id: str, chat_id: str) -> tuple[str, str] | None:
    """(name, kind) of a chat a message recently came in from, e.g. a stranger who wrote to the user."""
    rows = (db.query(Message).filter(Message.user_id == user_id, Message.role == "received")
            .order_by(Message.created_at.desc()).limit(INCOMING_LOOKBACK).all())
    for m in rows:
        meta = m.meta or {}
        if str(meta.get("chat_id")) == str(chat_id) and meta.get("chat"):
            return str(meta["chat"]), "group" if meta.get("kind") == "group" else "person"
    return None


def route_incoming(db: Session, user_id: str, platform_id: str, text: str, voice_audio: bytes | None = None, *,
                   kind: str = "person", chat_name: str | None = None, sender_name: str | None = None,
                   telegram_msg_id: int | None = None, since_epoch: int | None = None) -> Message | None:
    """A Telegram message to the user's account, in the chat platform_id (the sender's id, or a group's id). Stored
    in the conversation as "received" when should_relay allows it (voice notes transcribed); otherwise ignored, and a
    message already stored (same chat and Telegram message id) is not stored again. Never answered automatically.
    A Contact is only linked when one already exists: people who write in are not added to the contacts."""
    chat_id = str(platform_id or "")
    if not should_relay(db, user_id, chat_id, kind):
        return None
    if _already_stored(db, user_id, chat_id, telegram_msg_id):
        return None
    contact = None
    if kind == "person":
        contact = db.query(Contact).filter(Contact.user_id == user_id, Contact.platform_id == chat_id,
                                           Contact.authorized.is_(True)).first()
    is_voice = voice_audio is not None
    if is_voice:
        if voice_service.available():
            try:
                spoken = voice_service.transcribe(voice_audio)
            except Exception as e:
                log.exception("transcription failed")
                spoken = f"[Voice message received. Transcription failed: {e}]"
        else:
            spoken = "[Voice message received. Transcription needs the ChatGPT key.]"
        text = (text + "\n" if text else "") + (spoken.strip() or "[Voice message received. Nothing could be heard in it.]")
    name = chat_name or (contact.name if contact else None) or sender_name or chat_id
    meta = {"chat_id": chat_id, "chat": name, "telegram_msg_id": telegram_msg_id, "voice": is_voice}
    if kind == "group":
        meta.update(kind="group", sender=sender_name or "someone")
    with user_lock(user_id):  # two copies of one Telegram update are never both stored
        if since_epoch is not None and since_epoch != epoch(user_id):
            return None  # the user logged out while this message was being handled: their data is gone, keep it so
        if _already_stored(db, user_id, chat_id, telegram_msg_id):
            return None
        m = add(db, user_id, "received", text or "[empty message]", contact.id if contact else None, **meta)
        db.commit()
    return m


def is_waiting_for(user_id: str, platform_id: str) -> bool:
    """The old rule (RELAY_INCOMING=messaged): whether the user has messaged this person from the app."""
    db = get_session_factory()()
    try:
        return _messaged_contact(db, user_id, platform_id) is not None
    finally:
        db.close()


def is_relevant(user_id: str, chat_id: str, kind: str = "person") -> bool:
    """Asked by the Telegram layer before anything of an incoming message is downloaded or stored."""
    db = get_session_factory()()
    try:
        return should_relay(db, user_id, chat_id, kind)
    finally:
        db.close()


def receive_from_account(user_id: str, msg) -> None:
    """Called by a user's Telegram account thread (in a worker thread, never on Telethon's loop) for a message that
    passed is_relevant: stored, then reported to the user a few seconds after that chat goes quiet (relay.py)."""
    from app.agent import relay

    since, generation = epoch(user_id), relay.current_generation(user_id)  # before the (slow) transcription
    chat_id = str(getattr(msg, "chat_id", "") or msg.user_id)
    kind = getattr(msg, "kind", "person") or "person"
    db = get_session_factory()()
    try:
        m = route_incoming(db, user_id, chat_id, msg.text, voice_audio=msg.voice, kind=kind,
                           chat_name=getattr(msg, "chat_name", None) or None, sender_name=msg.sender_name,
                           telegram_msg_id=getattr(msg, "telegram_msg_id", None), since_epoch=since)
        log.info("Telegram %s (%s) -> %s", "voice note" if msg.voice else "message", kind, "shown" if m else "ignored")
    finally:
        db.close()
    if m is not None:
        relay.schedule(user_id, chat_id, generation=generation)


def contacts_from_account(user_id: str, users) -> None:
    db = get_session_factory()()
    try:
        log.info("Telegram contacts synced (%d new)", sync_telegram_contacts(db, user_id, users))
    finally:
        db.close()
