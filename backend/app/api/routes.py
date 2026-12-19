"""REST API used by the app.

Every request carries X-User-Id: a random id the app install made on first start. It decides whose conversation,
contacts and Telegram login a request sees: each user only ever gets their own. (Plus the shared access code, checked
in main.py, which keeps strangers off the backend.)
"""
import base64
import binascii
import logging
import threading
from datetime import timezone

from fastapi import APIRouter, Depends, Header, HTTPException, Request, Response
from sqlalchemy.orm import Session

from app.agent import assistant, conversation, memory, people, schedule
from app.api import qr_page
from app.config import get_settings
from app.db.database import get_db
from app.db.models import Message
from app.schemas import (ChatIn, ChatOut, ChatSendIn, ChatSendOut, ContactOut, DayCount, MemoryOut, MessageOut, NameCount, ScheduledOut,
                         ScheduleIn, ScheduleListOut, StatsOut,
                         StatusOut, SyncOut, TelegramApiIn, TelegramCodeIn, TelegramMessageOut, TelegramPasswordIn, TelegramSetupOut,
                         TelegramStartIn, VoiceIn)
from app.services import voice as voice_service
from app.services.messaging import credentials, get_messenger
from app.services.messaging.telegram_account import accounts
from app.services.messaging.telegram_login import LoginError, LoginFlow

log = logging.getLogger(__name__)
router = APIRouter()
MIN_USER_ID = 20  # characters; the app sends a random 32-character id
MAX_VOICE_BYTES = 20 * 1024 * 1024  # a recorded voice request (Whisper accepts up to 25 MB)
_known: set[str] = set()
_logins: dict[str, LoginFlow] = {}
_logins_lock = threading.Lock()


def current_user(x_user_id: str = Header(default="")) -> str:
    token = x_user_id.strip()
    if len(token) < MIN_USER_ID:
        raise HTTPException(400, "This app version is too old: update it from TestFlight.")
    user_id = credentials.user_id_for(token)
    if user_id not in _known:
        credentials.ensure_user(user_id)
        _known.add(user_id)
    return user_id


def login_for(user_id: str) -> LoginFlow:
    """This user's Connect Telegram flow (each user logs in to their own account)."""
    with _logins_lock:
        flow = _logins.get(user_id)
        if flow is None:
            flow = _logins[user_id] = LoginFlow(user_id, on_success=lambda: _connect_new_login(user_id))
        return flow


def _connect_new_login(user_id: str) -> None:
    people.forget(user_id)  # a chat list cached from an earlier login is never shown to the new one
    accounts.restart(user_id)


def cancel_all_logins() -> None:
    with _logins_lock:
        flows = list(_logins.values())
    for flow in flows:
        flow.cancel()


def _out(m: Message) -> MessageOut:
    meta = {k: v for k, v in (m.meta or {}).items() if k != "trace"}  # the tool trace is for the model, not the app
    at = m.created_at if m.created_at.tzinfo else m.created_at.replace(tzinfo=timezone.utc)  # always UTC with a zone
    return MessageOut(id=m.id, role=m.role, content=m.content,
                      contact_name=m.contact.name if m.contact else (m.meta or {}).get("chat"),
                      meta=meta, created_at=at)


@router.get("/status", response_model=StatusOut)
def status(db: Session = Depends(get_db), user: str = Depends(current_user)):
    s = get_settings()
    acc = accounts.get(user)
    return StatusOut(llm_ready=s.llm_ready(), requesting_surgeon=conversation.sender_name(user), telegram_configured=get_messenger(user).configured(),
                     telegram_connected=acc.connected, telegram_account=acc.account_name, telegram_error=acc.error,
                     voice=s.voice_available(), voice_input=s.voice_available(),
                     voice_languages=s.voice_language_codes(), relay_incoming=s.relay_incoming)


# ---- the user's conversation ----
@router.get("/conversation", response_model=list[MessageOut])
def get_conversation(db: Session = Depends(get_db), user: str = Depends(current_user)):
    return [_out(m) for m in conversation.history(db, user)]


@router.post("/conversation", response_model=list[MessageOut])
def say(body: ChatIn, db: Session = Depends(get_db), user: str = Depends(current_user)):
    """The user writes or speaks to the assistant. Returns their whole conversation, with the answer."""
    if not body.text.strip():
        raise HTTPException(400, "empty message")
    # stored under the user's lock: a retry (or a second copy arriving at the same time) of a turn already received
    # gets None and is not run again
    turn = conversation.claim_turn(db, user, body.text.strip(), body.client_id, via_voice=body.via_voice)
    if turn is not None:
        assistant.respond(db, user, body.text, body.via_voice, turn=turn,
                          context=assistant.context_line(body.context_chat_id, body.context_chat_name),
                          tz_offset_minutes=body.tz_offset_minutes)
    return [_out(m) for m in conversation.history(db, user)]


@router.post("/conversation/voice", response_model=list[MessageOut])
def say_by_voice(body: VoiceIn, db: Session = Depends(get_db), user: str = Depends(current_user)):
    """The user spoke to the assistant: the recorded audio is transcribed here (Whisper, any language, detected
    automatically), stored as their message (the app shows it as a voice message, not as text) and answered.
    Returns their whole conversation, with the answer. A repeated client_id (the app retrying the same recording)
    is not transcribed or answered again: the conversation is returned as it is."""
    data = (body.audio_base64 or "").strip()
    if "," in data[:100] and data.startswith("data:"):  # a data: URL
        data = data.split(",", 1)[1]
    if len(data) * 3 // 4 > MAX_VOICE_BYTES + 3:
        raise HTTPException(413, "The voice message is too long (20 MB at most).")
    try:
        audio = base64.b64decode(data, validate=True)
    except (binascii.Error, ValueError):
        raise HTTPException(400, "The voice message is not valid base64 audio.")
    if not audio:
        raise HTTPException(400, "The voice message is empty.")
    if len(audio) > MAX_VOICE_BYTES:
        raise HTTPException(413, "The voice message is too long (20 MB at most).")
    mime = (body.mime or "").split(";")[0].strip().lower()
    ext = voice_service.EXTENSIONS.get(mime)
    if ext is None:
        raise HTTPException(400, f"Unsupported audio type {body.mime!r}.")
    if conversation.has_client_id(db, user, body.client_id):
        return [_out(m) for m in conversation.history(db, user)]
    if not voice_service.available():
        raise HTTPException(503, "Voice needs the OpenAI key on the backend.")
    seconds = round(float(body.seconds), 2) if body.seconds is not None and body.seconds >= 0 else None
    # The turn is stored (with its client_id) BEFORE transcribing: a retry that arrives while this one is still being
    # transcribed or answered is recognised and not run a second time.
    turn = conversation.claim_turn(db, user, "(transcribing…)", body.client_id, via_voice=True, voice_input=True, seconds=seconds)
    if turn is None:
        return [_out(m) for m in conversation.history(db, user)]
    try:
        heard = voice_service.transcribe_request(audio, filename=f"voice.{ext}")  # only in the user's languages
        transcript = heard.text
    except Exception as e:  # shown in the conversation; the user can simply try again (the client_id is released)
        log.exception("transcription failed")
        conversation.release_turn(db, turn, "(voice message)")
        conversation.add(db, user, "assistant", f"I could not process that voice message ({e}). Please try again.", error=True)
        db.commit()
        return [_out(m) for m in conversation.history(db, user)]
    if not transcript.strip():
        conversation.release_turn(db, turn, "(inaudible voice message)")
        conversation.add(db, user, "assistant", "I could not hear anything in that voice message. Please try again.")
        db.commit()
        return [_out(m) for m in conversation.history(db, user)]
    turn.content = transcript.strip()
    if heard.language:  # e.g. "ar": the app shows it on the voice bubble
        turn.meta = {**(turn.meta or {}), "language": heard.language}  # a new dict, so SQLAlchemy saves it
    db.flush()
    assistant.respond(db, user, transcript, via_voice=True, turn=turn,
                      context=assistant.context_line(body.context_chat_id, body.context_chat_name),
                      tz_offset_minutes=body.tz_offset_minutes)
    return [_out(m) for m in conversation.history(db, user)]


@router.get("/conversation/{message_id}/speech")
def speech(message_id: str, db: Session = Depends(get_db), user: str = Depends(current_user)):
    """One of the assistant's answers, spoken (MP3), for the app to play."""
    m = db.query(Message).filter(Message.id == message_id, Message.user_id == user).first()
    if m is None or m.role != "assistant":
        raise HTTPException(404, "No answer of the assistant with that id.")
    audio = voice_service.speech_cache.get(user, m.id)
    if audio is None:
        if not voice_service.available():
            raise HTTPException(503, "Voice needs the OpenAI key on the backend.")
        try:
            audio = voice_service.speak(m.content)
        except Exception as e:
            log.exception("text-to-speech failed")
            raise HTTPException(502, f"Text-to-speech failed: {e}")
        voice_service.speech_cache.put(user, m.id, audio)
    return Response(content=audio, media_type="audio/mpeg", headers={"Cache-Control": "private, max-age=86400"})


@router.delete("/conversation", response_model=list[MessageOut])
def new_conversation(db: Session = Depends(get_db), user: str = Depends(current_user)):
    conversation.clear(db, user)
    return []


# ---- what the assistant saved for the user ----
@router.get("/memory", response_model=list[MemoryOut])
def memories(q: str = "", db: Session = Depends(get_db), user: str = Depends(current_user)):
    """The user's saved memories, newest first (q: words to look for)."""
    return [MemoryOut(id=m.id, about=m.about, text=m.text, created_at=m.created_at) for m in memory.search(db, user, q, limit=200)]


@router.delete("/memory/{memory_id}")
def delete_memory(memory_id: str, db: Session = Depends(get_db), user: str = Depends(current_user)):
    if not memory.delete(db, user, memory_id):
        raise HTTPException(404, "No saved memory with that id.")
    return {"deleted": True}


# ---- the user's Telegram contacts ----
@router.get("/contacts", response_model=list[ContactOut])
def contacts(db: Session = Depends(get_db), user: str = Depends(current_user)):
    people = conversation.contacts_of(db, user)
    return [ContactOut(id=c.id, name=c.name, linked=bool(c.platform_id)) for c in sorted(people, key=lambda c: c.name.lower())]


@router.post("/telegram/sync-contacts", response_model=SyncOut)
def sync_contacts(db: Session = Depends(get_db), user: str = Depends(current_user)):
    """Re-read the contact list of the user's Telegram account."""
    acc = accounts.get(user)
    if not acc.connected:
        raise HTTPException(409, acc.error or "Telegram is not connected yet: use Connect Telegram in the app.")
    try:
        users = acc.contacts()
    except Exception as e:
        raise HTTPException(502, f"Telegram: {e}")
    n = conversation.sync_telegram_contacts(db, user, users)
    return SyncOut(new_contacts=n, total_contacts=len(conversation.contacts_of(db, user)))


# ---- the Chats tab: the user's Telegram chats, read and answered directly ----
MAX_LIST_CHATS, MAX_LIST_MESSAGES = 100, 100


def _connected(user: str):
    acc = accounts.get(user)
    if not acc.connected:
        raise HTTPException(409, acc.error or "Telegram is not connected yet: use Connect Telegram in the app.")
    return acc


def _chat_id(chat_id: str) -> str:
    cid = (chat_id or "").strip()
    if not cid.lstrip("-").isdigit() or len(cid) > 21:
        raise HTTPException(400, "Not a Telegram chat id.")
    return cid


@router.get("/telegram/chats", response_model=list[ChatOut])
def telegram_chats(limit: int = 50, user: str = Depends(current_user)):
    """The user's most recent Telegram chats, newest first (people, groups, channels, bots), with unread counts."""
    acc = _connected(user)
    try:
        chats = acc.chats(limit=max(1, min(limit, MAX_LIST_CHATS)))
    except Exception as e:
        raise HTTPException(502, f"Telegram: {e}")
    return [ChatOut(chat_id=c.chat_id, name=c.name, kind=c.kind, username=c.username, unread=c.unread,
                    last_text=c.last_text or "", last_date=c.last_date, last_out=c.last_out) for c in chats]


@router.get("/telegram/chats/{chat_id}/messages", response_model=list[TelegramMessageOut])
def telegram_chat_messages(chat_id: str, limit: int = 40, user: str = Depends(current_user)):
    """The latest messages of one chat, oldest first. Voice messages are listed, not downloaded (ask the assistant
    what was said in them)."""
    acc, cid = _connected(user), _chat_id(chat_id)
    try:
        msgs = acc.messages(cid, limit=max(1, min(limit, MAX_LIST_MESSAGES)), voices=0)
    except Exception as e:
        raise HTTPException(502, f"Telegram: {e}")
    return [TelegramMessageOut(id=m.id, date=m.date, sender=m.sender, out=m.out, text=m.text or "",
                               voice=(m.text or "").startswith("[voice message]")) for m in msgs]


@router.post("/telegram/chats/{chat_id}/send", response_model=ChatSendOut)
def telegram_chat_send(chat_id: str, body: ChatSendIn, db: Session = Depends(get_db), user: str = Depends(current_user)):
    """The user typed a reply in a chat (Chats tab): sent from their account as they wrote it (text, or a voice note
    read by text-to-speech), and shown in their conversation like everything the assistant sends."""
    cid = _chat_id(chat_id)
    text = body.text.strip()
    if not text:
        raise HTTPException(400, "empty message")
    if body.format != "text" and not voice_service.available():
        raise HTTPException(503, "Voice notes need the OpenAI key on the backend.")
    detail = conversation.send_to(db, user, cid, text, fmt=body.format, language=body.language)
    ok = detail.startswith(("Sent to", "Only part of"))
    return ChatSendOut(ok=ok, detail=detail.split(" Do not send it again")[0])


# ---- the Calendar tab: scheduled messages, reminders and assistant tasks ----
def _sched_out(t) -> ScheduledOut:
    utc = lambda d: d.replace(tzinfo=timezone.utc) if d is not None and d.tzinfo is None else d  # noqa: E731
    return ScheduledOut(id=t.id, kind=t.kind, text=t.text, run_at=utc(t.run_at), repeat=t.repeat, status=t.status, chat_id=t.chat_id,
                        recipient_name=t.recipient_name, format=t.format, runs=t.runs, attempts=t.attempts,
                        last_result=t.last_result, last_run_at=utc(t.last_run_at))


@router.get("/schedule", response_model=ScheduleListOut)
def list_schedule(db: Session = Depends(get_db), user: str = Depends(current_user)):
    """What is scheduled (soonest first), and the recent ones that ran, failed or were cancelled."""
    return ScheduleListOut(upcoming=[_sched_out(t) for t in schedule.pending(db, user)],
                           history=[_sched_out(t) for t in schedule.history(db, user)])


@router.post("/schedule", response_model=ScheduledOut)
def add_schedule(body: ScheduleIn, db: Session = Depends(get_db), user: str = Depends(current_user)):
    """Schedule a message (to a chat id from the Chats tab, or a name resolved like the assistant does), a reminder,
    or a request to the assistant."""
    run_at = body.run_at.astimezone(timezone.utc).replace(tzinfo=None) if body.run_at.tzinfo else body.run_at
    chat_id, name = None, None
    if body.kind == "message":
        who = (body.chat_id or body.recipient or "").strip()
        if not who:
            raise HTTPException(400, "Who should the message go to?")
        target = people.resolve(user, who, db, nothing="Nothing was scheduled")
        if isinstance(target, str):
            raise HTTPException(409, target)  # nobody, or several people fit: the app asks the user to pick
        if not target.chat_id:
            raise HTTPException(400, f"{target.name} has no Telegram chat.")
        chat_id, name = str(target.chat_id), target.name
    try:
        t = schedule.create(db, user, kind=body.kind, text=body.text, run_at=run_at, repeat=body.repeat,
                            tz_offset_minutes=body.tz_offset_minutes, chat_id=chat_id, recipient_name=name,
                            fmt=body.format, language=body.language)
    except schedule.ScheduleError as e:
        raise HTTPException(400, str(e))
    return _sched_out(t)


@router.delete("/schedule/{task_id}", response_model=ScheduledOut)
def cancel_schedule(task_id: str, db: Session = Depends(get_db), user: str = Depends(current_user)):
    t = schedule.cancel(db, user, task_id)
    if t is None:
        raise HTTPException(404, "Nothing with that id is waiting to run.")
    return _sched_out(t)


@router.post("/schedule/{task_id}/run", response_model=ScheduledOut)
def run_schedule_now(task_id: str, db: Session = Depends(get_db), user: str = Depends(current_user)):
    """Do it now instead of waiting. A repeating one then goes on at its next time."""
    t = schedule.get(db, user, task_id)
    if t is None or t.status != "pending":
        raise HTTPException(404, "Nothing with that id is waiting to run.")
    if not schedule.claim(db, t):
        raise HTTPException(409, "It is running right now.")
    schedule.run_task(db, t)
    return _sched_out(t)


# ---- the Insights tab ----
@router.get("/stats", response_model=StatsOut)
def stats(days: int = 7, tz_offset_minutes: int = 0, db: Session = Depends(get_db), user: str = Depends(current_user)):
    """Numbers about the user's own conversation: activity per day and per hour (in the user's local time, from
    tz_offset_minutes), top people, voice vs text, languages, tools."""
    from collections import Counter
    from datetime import datetime, timedelta

    from app.db.models import Contact, Memory

    days = max(1, min(days, 31))
    shift = timedelta(minutes=max(-14 * 60, min(tz_offset_minutes, 14 * 60)))
    today = (datetime.now(timezone.utc) + shift).date()
    hours = [0] * 24
    span = [today - timedelta(days=i) for i in range(days - 1, -1, -1)]
    per_day = {d.isoformat(): DayCount(day=d.isoformat()) for d in span}
    people_count, langs, tools = Counter(), Counter(), Counter()
    sent = received = voice_req = text_req = voice_recv = 0
    rows = db.query(Message).filter(Message.user_id == user).order_by(Message.created_at.desc()).limit(5000).all()
    for m in rows:
        meta = m.meta or {}
        local = (m.created_at if m.created_at.tzinfo else m.created_at.replace(tzinfo=timezone.utc)) + shift
        day = local.date().isoformat()
        if m.role in ("sent", "received"):
            hours[local.hour] += 1
        bucket = per_day.get(day)
        who = m.contact.name if m.contact else meta.get("chat")
        if m.role == "sent":
            sent += 1
            if bucket:
                bucket.sent += 1
            if who:
                people_count[who] += 1
        elif m.role == "received":
            received += 1
            voice_recv += bool(meta.get("voice"))
            if bucket:
                bucket.received += 1
            if who:
                people_count[meta.get("sender") if meta.get("kind") == "group" and meta.get("sender") else who] += 1
        elif m.role == "surgeon":
            if meta.get("voice_input"):
                voice_req += 1
                if meta.get("language"):
                    langs[meta["language"]] += 1
            else:
                text_req += 1
            if bucket:
                bucket.requests += 1
        elif m.role == "assistant" and not meta.get("relay"):
            tools.update(meta.get("used") or [])
    top = lambda c, n: [NameCount(name=k, count=v) for k, v in c.most_common(n)]  # noqa: E731
    return StatsOut(days=list(per_day.values()), hours=hours, top_people=top(people_count, 6), sent=sent, received=received,
                    voice_requests=voice_req, text_requests=text_req, voice_received=voice_recv,
                    languages=top(langs, 10), tools=top(tools, 10),
                    memories=db.query(Memory).filter(Memory.user_id == user).count(),
                    contacts=len(conversation.contacts_of(db, user)))


# ---- Connect Telegram: each user logs in to their own account ----
def _setup(user: str, request: Request | None = None) -> TelegramSetupOut:
    c = credentials.load(user)
    login = login_for(user)
    acc = accounts.get(user)
    token = qr_page.current_token(user) if login.step == "qr_waiting" else None
    link = f"{str(request.base_url).rstrip('/')}/qr/{token}" if token and request is not None else None
    return TelegramSetupOut(has_api_credentials=c.has_api, api_id=c.api_id or None, logged_in=bool(c.session), connected=acc.connected,
                            account=acc.account_name, error=acc.error, step=login.step, phone_hint=login.phone_hint,
                            code_delivery=login.code_delivery, resend_label=login.resend_label, qr_url=login.qr_url,
                            login_error=login.error, qr_link=link)


def _login(user: str, request: Request, fn):
    try:
        fn()
    except LoginError as e:
        raise HTTPException(400, str(e))
    return _setup(user, request)


@router.get("/telegram/setup", response_model=TelegramSetupOut)
def telegram_setup(request: Request, user: str = Depends(current_user)):
    return _setup(user, request)


@router.post("/telegram/login/start", response_model=TelegramSetupOut)
def telegram_login_start(body: TelegramStartIn, request: Request, user: str = Depends(current_user)):
    """Telegram sends a login code to the user's Telegram app."""
    return _login(user, request, lambda: login_for(user).start(body.phone, body.api_id, body.api_hash))


@router.post("/telegram/login/qr", response_model=TelegramSetupOut)
def telegram_login_qr(body: TelegramApiIn, request: Request, user: str = Depends(current_user)):
    """Log in by scanning a QR code with Telegram on the phone (Settings > Devices > Link Desktop Device). No code needed."""
    qr_page.forget(user)
    return _login(user, request, lambda: login_for(user).start_qr(body.api_id, body.api_hash))


@router.post("/telegram/login/qr-link", response_model=TelegramSetupOut)
def telegram_login_qr_link(body: TelegramApiIn, request: Request, user: str = Depends(current_user)):
    """The QR code on another screen: a temporary link (qr_link) to open in any browser, for when the app runs on the
    same phone as Telegram. Starts a QR login if none is waiting."""
    def go():
        login = login_for(user)
        if login.step != "qr_waiting":
            login.start_qr(body.api_id, body.api_hash)
        qr_page.new_token(user)

    return _login(user, request, go)


@router.post("/telegram/login/resend", response_model=TelegramSetupOut)
def telegram_login_resend(request: Request, user: str = Depends(current_user)):
    """Ask Telegram to send the login code another way (e.g. SMS), when it offers one."""
    return _login(user, request, login_for(user).resend)


@router.post("/telegram/login/code", response_model=TelegramSetupOut)
def telegram_login_code(body: TelegramCodeIn, request: Request, user: str = Depends(current_user)):
    return _login(user, request, lambda: login_for(user).submit_code(body.code))


@router.post("/telegram/login/password", response_model=TelegramSetupOut)
def telegram_login_password(body: TelegramPasswordIn, request: Request, user: str = Depends(current_user)):
    return _login(user, request, lambda: login_for(user).submit_password(body.password))


@router.post("/telegram/login/cancel", response_model=TelegramSetupOut)
def telegram_login_cancel(request: Request, user: str = Depends(current_user)):
    qr_page.forget(user)
    login_for(user).cancel()
    return _setup(user, request)


@router.post("/telegram/logout", response_model=TelegramSetupOut)
def telegram_logout(request: Request, db: Session = Depends(get_db), user: str = Depends(current_user)):
    """End the user's login on Telegram's side, forget it here, and delete their conversation and contacts."""
    accounts.get(user).log_out()
    conversation.forget_user_data(db, user)
    return _setup(user, request)
