import json
import os
from types import SimpleNamespace

import pytest

# Tests run offline: ChatGPT is replaced by a scripted fake, no Telegram account (outgoing messages are only logged).
os.environ["TELEGRAM_API_ID"] = "0"
os.environ["TELEGRAM_API_HASH"] = ""
os.environ["OPENAI_API_KEY"] = ""


# Two app installs: what one user does must never show up for the other.
DEVICE, OTHER_DEVICE = "device-token-of-user-one-0123456789", "device-token-of-user-two-9876543210"


def uid(device: str = DEVICE) -> str:
    from app.services.messaging.credentials import user_id_for

    return user_id_for(device)


U = uid()  # the user most tests act as
U2 = uid(OTHER_DEVICE)


class FakeLLM:
    """Stands in for the OpenAI client: returns the scripted replies in order and records every request."""

    def __init__(self, *replies):
        self.replies = list(replies)
        self.requests: list[dict] = []
        self.chat = SimpleNamespace(completions=SimpleNamespace(create=self._create))

    def _create(self, **kw):
        self.requests.append(kw)
        return self.replies.pop(0)

    def tool_results(self) -> list[str]:
        """What the tools returned in this turn (after the user's latest message), as the model saw it in its last
        request. Earlier turns' tool results are replayed before that and left out here."""
        msgs = self.requests[-1]["messages"]
        last_user = max((i for i, m in enumerate(msgs) if m["role"] == "user"), default=-1)
        return [m["content"] for m in msgs[last_user + 1 :] if m["role"] == "tool"]


def call(name, **args):
    """A model reply that calls one tool."""
    tc = SimpleNamespace(id=f"call-{name}", function=SimpleNamespace(name=name, arguments=json.dumps(args)))
    return SimpleNamespace(choices=[SimpleNamespace(message=SimpleNamespace(content=None, tool_calls=[tc]))])


def say(text):
    """A model reply with the final answer."""
    return SimpleNamespace(choices=[SimpleNamespace(message=SimpleNamespace(content=text, tool_calls=None))])


@pytest.fixture()
def db():
    """A clean test database (never the app's own, see _use_test_database below)."""
    from app.db.database import get_engine, get_session_factory, init_db

    try:
        with get_engine().connect():
            pass
    except Exception as e:  # pragma: no cover
        pytest.skip(f"database not reachable: {e}")
    from app.db.models import Contact, Memory, Message, ScheduledTask, User
    from app.services.messaging.credentials import ensure_user

    init_db()
    s = get_session_factory()()
    for model in (ScheduledTask, Message, Memory, Contact, User):  # nothing left from an earlier test
        s.query(model).delete()
    s.commit()
    ensure_user(U)
    ensure_user(U2)
    yield s
    s.close()


def _use_test_database() -> None:
    """The database tests wipe and reseed their database. Never let that be the app's own: always use a separate
    '<name>_test' database on the same server, created on first use."""
    from sqlalchemy.engine import make_url

    from app.config import Settings

    url = make_url(os.environ.get("DATABASE_URL") or Settings().database_url)
    if not (url.database or "").endswith("_test"):
        url = url.set(database=f"{url.database}_test")
    os.environ["DATABASE_URL"] = url.render_as_string(hide_password=False)
    try:
        import psycopg

        admin = url.set(drivername="postgresql", database="postgres").render_as_string(hide_password=False)
        with psycopg.connect(admin, autocommit=True, connect_timeout=3) as conn:
            if not conn.execute("SELECT 1 FROM pg_database WHERE datname = %s", (url.database,)).fetchone():
                conn.execute(f'CREATE DATABASE "{url.database}"')
    except Exception:
        pass  # server not reachable: the database tests skip themselves


_use_test_database()
