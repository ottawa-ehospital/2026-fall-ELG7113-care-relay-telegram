import logging
from collections.abc import Generator

from sqlalchemy import create_engine, inspect, text
from sqlalchemy.orm import DeclarativeBase, Session, sessionmaker

from app.config import get_settings

log = logging.getLogger(__name__)

# Bump when the table layout changes. A database built by another version is wiped and rebuilt
# (prototype data), so upgrading never needs manual migration steps.
SCHEMA_VERSION = "8"


class Base(DeclarativeBase):
    pass


_engine = None
_SessionLocal = None


def get_engine():
    global _engine
    if _engine is None:
        _engine = create_engine(get_settings().database_url, pool_pre_ping=True, future=True)
    return _engine


def get_session_factory():
    global _SessionLocal
    if _SessionLocal is None:
        _SessionLocal = sessionmaker(bind=get_engine(), autoflush=False, expire_on_commit=False)
    return _SessionLocal


def get_db() -> Generator[Session, None, None]:
    db = get_session_factory()()
    try:
        yield db
    finally:
        db.close()


def _stored_schema_version(engine) -> str | None:
    if "app_meta" not in inspect(engine).get_table_names():
        return None
    with engine.connect() as conn:
        row = conn.execute(text("SELECT value FROM app_meta WHERE key = 'schema_version'")).first()
    return row[0] if row else None


def init_db() -> None:
    """Create the tables. If the database was built by an older version, rebuild it from scratch."""
    from app.db import models  # noqa: F401  (register models)

    engine = get_engine()
    existing = inspect(engine).get_table_names()
    if existing and _stored_schema_version(engine) != SCHEMA_VERSION:
        log.warning("Database layout is from another version: rebuilding it (everyone connects Telegram again)")
        with engine.begin() as conn:
            for t in existing:
                conn.execute(text(f'DROP TABLE IF EXISTS "{t}" CASCADE'))
    Base.metadata.create_all(engine)
    with engine.begin() as conn:
        conn.execute(text("DELETE FROM app_meta WHERE key = 'schema_version'"))
        conn.execute(text("INSERT INTO app_meta (key, value) VALUES ('schema_version', :v)"), {"v": SCHEMA_VERSION})
