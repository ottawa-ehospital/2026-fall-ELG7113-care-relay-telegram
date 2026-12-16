"""SQLAlchemy models: users, their Telegram contacts, their conversation with the assistant, and its memories."""
from __future__ import annotations

import uuid
from datetime import datetime, timezone

from sqlalchemy import JSON, Boolean, DateTime, ForeignKey, Integer, String, Text
from sqlalchemy.orm import Mapped, mapped_column, relationship

from app.db.database import Base


def _uuid() -> str:
    return str(uuid.uuid4())


def _now() -> datetime:
    return datetime.now(timezone.utc)


class User(Base):
    """One person using the app (one app install), with their own Telegram login, contacts and conversation.

    id is a hash of the random id the app made on first start and sends with every request (X-User-Id): only that
    install can see this user's data. The session is a full login to their Telegram account: never returned by the
    API or written to the log.
    """

    __tablename__ = "users"
    id: Mapped[str] = mapped_column(String, primary_key=True)
    telegram_api_id: Mapped[int] = mapped_column(Integer, default=0)
    telegram_api_hash: Mapped[str] = mapped_column(String, default="")
    telegram_session: Mapped[str] = mapped_column(Text, default="")
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=_now)


class Contact(Base):
    """A contact of one user's Telegram account, read from the account. platform_id = Telegram user id."""

    __tablename__ = "contacts"
    id: Mapped[str] = mapped_column(String, primary_key=True, default=_uuid)
    user_id: Mapped[str] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"), index=True)
    name: Mapped[str] = mapped_column(String, nullable=False)  # "Hesam Jafari"
    platform_id: Mapped[str | None] = mapped_column(String, index=True)
    telegram_name: Mapped[str | None] = mapped_column(String)  # the name saved in the Telegram contact list
    authorized: Mapped[bool] = mapped_column(Boolean, default=True)


class Memory(Base):
    """Something worth keeping that the assistant saved for one user (a decision, a phone number, what someone
    answered, anything the user asked it to remember). The assistant finds it again with search_memory."""

    __tablename__ = "memories"
    id: Mapped[str] = mapped_column(String, primary_key=True, default=_uuid)
    user_id: Mapped[str] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"), index=True)
    about: Mapped[str] = mapped_column(String, default="")  # a short topic, e.g. "Hesam" or "meeting"
    text: Mapped[str] = mapped_column(Text, nullable=False)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=_now, index=True)


class Message(Base):
    """One user's conversation with the assistant (each user only ever sees their own).

    role: surgeon   the surgeon wrote or spoke to the assistant
          assistant the assistant's answer to the surgeon
          sent      a Telegram message that went out from the surgeon's account (contact_id = recipient)
          received  a Telegram message from a contact the surgeon has messaged (contact_id = sender)
    """

    __tablename__ = "messages"
    id: Mapped[str] = mapped_column(String, primary_key=True, default=_uuid)
    user_id: Mapped[str] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"), index=True)
    role: Mapped[str] = mapped_column(String, index=True)
    content: Mapped[str] = mapped_column(Text, nullable=False)
    contact_id: Mapped[str | None] = mapped_column(ForeignKey("contacts.id"), index=True)
    meta: Mapped[dict] = mapped_column(JSON, default=dict)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=_now, index=True)
    contact: Mapped[Contact | None] = relationship()


class ScheduledTask(Base):
    """Something the user asked to happen later (agent/schedule.py, Calendar tab): a Telegram message sent from their
    account, a reminder told to them, or a request the assistant carries out at that time. Optionally repeating.

    A new table: created on start-up next to the others, no schema version bump (that would wipe the database).
    Times are stored as naive UTC (the same on PostgreSQL and SQLite); tz_offset_minutes is the user's offset when it
    was scheduled, used to keep "every weekday at 8" at 8 on their clock."""

    __tablename__ = "scheduled_tasks"
    id: Mapped[str] = mapped_column(String, primary_key=True, default=_uuid)
    user_id: Mapped[str] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"), index=True)
    kind: Mapped[str] = mapped_column(String, default="message")  # message | reminder | agent
    chat_id: Mapped[str | None] = mapped_column(String)  # who a message goes to (resolved when it was scheduled)
    recipient_name: Mapped[str | None] = mapped_column(String)
    text: Mapped[str] = mapped_column(Text, nullable=False)  # the message, the reminder, or the request to the assistant
    format: Mapped[str] = mapped_column(String, default="text")  # text | voice | both
    language: Mapped[str | None] = mapped_column(String)
    run_at: Mapped[datetime] = mapped_column(DateTime, index=True)  # naive UTC: the next time it runs
    repeat: Mapped[str] = mapped_column(String, default="none")  # none | daily | weekdays | weekly | monthly
    tz_offset_minutes: Mapped[int] = mapped_column(Integer, default=0)
    status: Mapped[str] = mapped_column(String, default="pending", index=True)  # pending | running | done | failed | cancelled
    attempts: Mapped[int] = mapped_column(Integer, default=0)  # failed tries of the current run
    runs: Mapped[int] = mapped_column(Integer, default=0)  # how many times it has run
    last_result: Mapped[str | None] = mapped_column(Text)
    last_run_at: Mapped[datetime | None] = mapped_column(DateTime)  # naive UTC
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=_now)


class AppMeta(Base):
    __tablename__ = "app_meta"
    key: Mapped[str] = mapped_column(String, primary_key=True)
    value: Mapped[str] = mapped_column(Text)
