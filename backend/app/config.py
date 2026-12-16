"""Application settings, read from backend/.env. Secrets stay on the backend, never in the app."""
import logging
from functools import lru_cache

from pydantic import field_validator
from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    model_config = SettingsConfigDict(env_file=".env", env_file_encoding="utf-8", extra="ignore")

    app_name: str = "Surgical AI Assistant"

    # The operating surgeon: uses the app and owns the connected Telegram account (signs the messages)
    requesting_surgeon: str = "Dr. Sara Lind"

    # Access code the app must send with every request (header X-Access-Code). Required when the backend is reachable
    # from the internet (cloud hosting); empty = no check, only for a backend on your own laptop.
    access_code: str = ""

    # Database
    database_url: str = "postgresql+psycopg://postgres:postgres@localhost:5432/surgical_consult"

    @field_validator("database_url", mode="before")
    @classmethod
    def _psycopg_driver(cls, v):
        """Hosting providers (e.g. Railway) give postgres:// or postgresql:// addresses; use the psycopg 3 driver."""
        v = (v or "").strip()
        for prefix in ("postgres://", "postgresql://"):
            if v.startswith(prefix):
                return "postgresql+psycopg://" + v[len(prefix):]
        return v

    # ChatGPT (OpenAI API). The assistant needs the key; without it the conversation says so.
    openai_api_key: str = ""
    openai_model: str = "gpt-4o-mini"
    openai_base_url: str = ""  # optional proxy / Azure endpoint; empty = api.openai.com

    # Telegram USER accounts (not a bot): each person logs in to their own account in the app (Connect Telegram);
    # the logins are saved per user in the database. Optional: a default api_id/api_hash (https://my.telegram.org)
    # for people who do not enter their own.
    telegram_api_id: int = 0
    telegram_api_hash: str = ""
    telegram_session: str = ""  # ignored: a login is never shared between users

    # Voice notes (need the OpenAI key): text-to-speech for outgoing, transcription for incoming
    openai_tts_model: str = "gpt-4o-mini-tts"
    openai_tts_voice: str = "alloy"
    openai_transcribe_model: str = "whisper-1"
    # The languages the user speaks to the assistant in (ISO 639-1 codes). Their voice requests are transcribed in one
    # of these only: if Whisper hears another language (a short clip or an Arabic dialect taken for Persian, say),
    # the clip is transcribed again in each of these and the one Whisper is most sure of is kept. Empty = any language.
    # Voice messages people send to the account are not limited (they may speak anything).
    voice_languages: str = "ar,en,fr"

    # Two-way: which incoming Telegram messages are brought into the user's conversation (and reported by the assistant)
    #   private   every private message from a real person (never bots, the account itself, deleted accounts or the
    #             Telegram service account 777000), plus groups the user has written to from the app. Channels never.
    #   messaged  only people (and groups) the user has messaged from the app
    relay_incoming: str = "private"
    # Seconds to wait after the last message of a chat before the assistant reports it (several quick messages from
    # one person become one report). 0 = report each message at once.
    relay_delay_seconds: float = 4.0

    @field_validator("relay_incoming", mode="before")
    @classmethod
    def _relay_mode(cls, v):
        v = str(v or "").strip().lower()
        return v if v in ("private", "messaged") else "private"

    @field_validator("telegram_api_id", mode="before")
    @classmethod
    def _empty_id(cls, v):
        return 0 if v in ("", None) else v

    def llm_ready(self) -> bool:
        return bool(self.openai_api_key.strip())

    def voice_available(self) -> bool:
        return self.llm_ready()

    def voice_language_codes(self) -> list[str]:
        """VOICE_LANGUAGES as a list of codes, e.g. ["ar", "en", "fr"]; [] = any language."""
        codes = [c.strip().lower() for c in (self.voice_languages or "").replace(";", ",").split(",")]
        return list(dict.fromkeys(c for c in codes if len(c) == 2 and c.isalpha()))


@lru_cache
def get_settings() -> Settings:
    s = Settings()
    log = logging.getLogger(__name__)
    if not s.llm_ready():
        log.warning("No OPENAI_API_KEY set: the assistant cannot answer until the key is added to backend/.env.")
    if not s.access_code.strip():
        log.warning("No ACCESS_CODE set: anyone who can reach this backend can use it. Set one before putting it online.")
    return s
