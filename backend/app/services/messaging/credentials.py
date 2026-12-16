"""Each user's Telegram login: api_id, api_hash and the session string, saved from the app (Connect Telegram) on
that user's row (models.User). Users never share a login.

TELEGRAM_API_ID / TELEGRAM_API_HASH in backend/.env (or the hosting variables) are only a default api_id/api_hash for
users who did not enter their own. A session is never taken from .env: it would be one person's account for everyone.

The session string is a full login to the account: it is never returned by the API or written to the log.
"""
from __future__ import annotations

import hashlib
from dataclasses import dataclass

from app.config import get_settings

KEYS = ("telegram_api_id", "telegram_api_hash", "telegram_session")


@dataclass
class TelegramCredentials:
    api_id: int
    api_hash: str
    session: str

    @property
    def has_api(self) -> bool:
        return bool(self.api_id and self.api_hash)

    @property
    def complete(self) -> bool:
        return self.has_api and bool(self.session)


def user_id_for(device_token: str) -> str:
    """The user id stored for the random id an app install sends (stored hashed, so the database alone cannot be
    used to act as that install)."""
    return hashlib.sha256(device_token.encode()).hexdigest()


def ensure_user(user_id: str) -> None:
    from app.db.database import get_session_factory
    from app.db.models import User

    db = get_session_factory()()
    try:
        if db.get(User, user_id) is None:
            db.add(User(id=user_id))
            db.commit()
    finally:
        db.close()


def load(user_id: str) -> TelegramCredentials:
    from app.db.database import get_session_factory
    from app.db.models import User

    s = get_settings()
    try:
        db = get_session_factory()()
        try:
            u = db.get(User, user_id)
        finally:
            db.close()
    except Exception:  # database not ready yet
        u = None
    api_id = (u.telegram_api_id if u else 0) or 0
    api_hash = (u.telegram_api_hash if u else "") or ""
    if not (api_id and api_hash):  # the shared default api_id/api_hash, if the server has one
        api_id, api_hash = s.telegram_api_id or 0, s.telegram_api_hash or ""
    return TelegramCredentials(api_id=int(api_id), api_hash=api_hash.strip(), session=((u.telegram_session if u else "") or "").strip())


def save(user_id: str, **values) -> None:
    """save(user_id, telegram_api_id=..., telegram_api_hash=..., telegram_session=...); only the given keys change."""
    from app.db.database import get_session_factory
    from app.db.models import User

    db = get_session_factory()()
    try:
        u = db.get(User, user_id)
        if u is None:
            u = User(id=user_id)
            db.add(u)
        for key, value in values.items():
            assert key in KEYS, key
            setattr(u, key, int(value) if key == "telegram_api_id" else str(value))
        db.commit()
    finally:
        db.close()


def users_with_login() -> list[str]:
    """Users with a saved Telegram login, to reconnect when the backend starts."""
    from app.db.database import get_session_factory
    from app.db.models import User

    db = get_session_factory()()
    try:
        return [u.id for u in db.query(User).filter(User.telegram_session != "").all()]
    finally:
        db.close()


# How the backend introduces itself to Telegram. Since January 2026 Telegram often says a login code was sent
# (SentCodeTypeApp) to third-party clients and then never delivers it. Users reported that a mobile device profile,
# and especially system_lang_code "en-US" instead of Telethon's default "en", makes the codes arrive again
# (github.com/LonamiWebs/Telethon/issues/4730). Used for every Telegram connection, so the login and the account match.
# In Telegram > Settings > Devices the assistant therefore shows as "Pixel 5".
CLIENT_PARAMS = dict(device_model="Pixel 5", system_version="11", app_version="8.4.1", lang_code="en", system_lang_code="en-US")
