"""API models."""
from __future__ import annotations

from datetime import datetime

from pydantic import BaseModel, Field

CLIENT_ID_HELP = "One random id per user turn, made by the app and reused when it retries that turn: a repeat is not run again."


CONTEXT_HELP = ("The Telegram chat the user has open in the app (Chats tab), if any: the assistant then takes 'this chat', "
                "'him' or 'her' to mean it.")


class ChatIn(BaseModel):
    text: str
    via_voice: bool = False
    client_id: str | None = Field(default=None, max_length=64, description=CLIENT_ID_HELP)
    context_chat_id: str | None = Field(default=None, max_length=32, description=CONTEXT_HELP)
    context_chat_name: str | None = Field(default=None, max_length=200)
    tz_offset_minutes: int = Field(default=0, ge=-14 * 60, le=14 * 60, description="The phone's offset from UTC, for times like 'tomorrow at 9'.")


class VoiceIn(BaseModel):
    """A voice request recorded in the app: the audio itself, transcribed on the backend (in VOICE_LANGUAGES)."""
    audio_base64: str
    mime: str = "audio/wav"  # audio/wav, audio/m4a, audio/mp4, audio/aac, audio/webm, audio/ogg or audio/mpeg
    seconds: float | None = None
    client_id: str | None = Field(default=None, max_length=64, description=CLIENT_ID_HELP)
    context_chat_id: str | None = Field(default=None, max_length=32, description=CONTEXT_HELP)
    context_chat_name: str | None = Field(default=None, max_length=200)
    tz_offset_minutes: int = Field(default=0, ge=-14 * 60, le=14 * 60, description="The phone's offset from UTC, for times like 'tomorrow at 9'.")


class ChatOut(BaseModel):
    """One of the user's Telegram chats (Chats tab)."""
    chat_id: str
    name: str
    kind: str  # person | bot | group | channel
    username: str | None = None
    unread: int = 0
    last_text: str = ""
    last_date: datetime | None = None
    last_out: bool = False  # the last message was sent by the user


class TelegramMessageOut(BaseModel):
    id: int
    date: datetime | None = None
    sender: str
    out: bool  # sent by the user
    text: str
    voice: bool = False


class ChatSendIn(BaseModel):
    text: str = Field(min_length=1, max_length=8000)
    format: str = Field(default="text", pattern="^(text|voice|both)$")
    language: str | None = Field(default=None, max_length=40)


class ChatSendOut(BaseModel):
    ok: bool
    detail: str  # what happened, in words (e.g. "Sent to Hesam Jafari on Telegram.")


class DayCount(BaseModel):
    day: str  # YYYY-MM-DD (UTC)
    sent: int = 0
    received: int = 0
    requests: int = 0  # the user's own requests to the assistant


class NameCount(BaseModel):
    name: str
    count: int


class StatsOut(BaseModel):
    """Numbers for the Insights tab, from this user's own conversation."""
    days: list[DayCount]
    hours: list[int]  # Telegram messages (sent + received) per hour of the day, in the user's local time
    top_people: list[NameCount]
    sent: int
    received: int
    voice_requests: int
    text_requests: int
    voice_received: int
    languages: list[NameCount]  # languages the user's voice requests were understood in ("ar", "en", "fr")
    tools: list[NameCount]  # what the assistant used ("telegram", "memory")
    memories: int
    contacts: int


class MessageOut(BaseModel):
    id: str
    role: str  # surgeon (the user) | assistant | sent | received
    content: str
    contact_name: str | None = None
    meta: dict  # e.g. via_voice, voice_input, seconds, client_id, used, error, format, partial (never the tool trace)
    created_at: datetime


class ContactOut(BaseModel):
    id: str
    name: str
    linked: bool


class SyncOut(BaseModel):
    new_contacts: int
    total_contacts: int


class TelegramSetupOut(BaseModel):
    """Where the Telegram login stands. Never contains the API hash or the session."""
    has_api_credentials: bool  # api_id and api_hash are known (saved from the app or in .env)
    api_id: int | None = None
    logged_in: bool  # a session is saved
    connected: bool
    account: str | None = None
    error: str | None = None
    step: str  # idle | code_sent | qr_waiting | password_needed
    phone_hint: str | None = None
    code_delivery: str | None = None  # how Telegram sent the code, in words
    resend_label: str | None = None  # e.g. "Send by SMS instead", when Telegram offers another way
    qr_url: str | None = None  # tg://login?token=..., shown as a QR code while step == qr_waiting
    login_error: str | None = None  # a QR login that failed in the background
    qr_link: str | None = None  # https://.../qr/<token>: the QR code in any browser, for another screen (10 minutes)


class TelegramStartIn(BaseModel):
    phone: str
    api_id: int | None = None
    api_hash: str | None = None


class TelegramApiIn(BaseModel):
    api_id: int | None = None
    api_hash: str | None = None


class TelegramCodeIn(BaseModel):
    code: str


class TelegramPasswordIn(BaseModel):
    password: str


class StatusOut(BaseModel):
    llm_ready: bool
    requesting_surgeon: str  # who the messages are from: the connected Telegram account's name
    telegram_configured: bool
    telegram_connected: bool = False
    telegram_account: str | None = None  # name of the connected Telegram account
    telegram_error: str | None = None
    voice: bool = False  # voice notes available (needs the OpenAI key)
    voice_input: bool = False  # recorded voice requests can be transcribed (POST /api/conversation/voice)
    voice_languages: list[str] = []  # the languages voice requests are understood in, e.g. ["ar", "en", "fr"]; [] = any
    relay_incoming: str = "private"  # which incoming messages come into the conversation (private | messaged)


class MemoryOut(BaseModel):
    id: str
    about: str
    text: str
    created_at: datetime


class ScheduleIn(BaseModel):
    """Something scheduled from the app's Calendar: a message, a reminder, or a request to the assistant."""
    kind: str = Field(pattern="^(message|reminder|agent)$")
    text: str = Field(min_length=1, max_length=8000)
    run_at: datetime  # with its time zone (the app sends UTC)
    repeat: str = Field(default="none", pattern="^(none|daily|weekdays|weekly|monthly)$")
    chat_id: str | None = Field(default=None, max_length=32)  # who a message goes to (from the Chats tab), or
    recipient: str | None = Field(default=None, max_length=200)  # a name or @username (resolved like the assistant does)
    format: str = Field(default="text", pattern="^(text|voice|both)$")
    language: str | None = Field(default=None, max_length=40)
    tz_offset_minutes: int = Field(default=0, ge=-14 * 60, le=14 * 60)


class ScheduledOut(BaseModel):
    id: str
    kind: str  # message | reminder | agent
    text: str
    run_at: datetime  # UTC: the next time it runs
    repeat: str
    status: str  # pending | running | done | failed | cancelled
    chat_id: str | None = None
    recipient_name: str | None = None
    format: str = "text"
    runs: int = 0
    attempts: int = 0
    last_result: str | None = None
    last_run_at: datetime | None = None


class ScheduleListOut(BaseModel):
    upcoming: list[ScheduledOut]
    history: list[ScheduledOut]
