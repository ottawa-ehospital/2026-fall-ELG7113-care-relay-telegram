import hmac
import logging
from contextlib import asynccontextmanager

from fastapi import FastAPI, Request
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import JSONResponse

from app.api import qr_page
from app.api.routes import router
from app.config import get_settings
from app.db.database import init_db
from app.agent import conversation, schedule
from app.services.messaging.telegram_account import accounts

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s: %(message)s")
logging.getLogger("httpx").setLevel(logging.WARNING)  # keeps keys out of the log
logging.getLogger("telethon").setLevel(logging.WARNING)


@asynccontextmanager
async def lifespan(app: FastAPI):
    init_db()
    # Connects every user's own Telegram account (those who logged in) and listens for incoming messages (two-way, see
    # RELAY_INCOMING); each message goes only to the conversation of the user whose account received it.
    accounts.configure(is_relevant=conversation.is_relevant, on_message=conversation.receive_from_account,
                       on_contacts=conversation.contacts_from_account)
    accounts.start_all()
    schedule.start()  # scheduled messages, reminders and assistant tasks, run on time (agent/schedule.py)
    yield
    schedule.stop()
    accounts.stop_all()
    from app.api.routes import cancel_all_logins

    cancel_all_logins()


app = FastAPI(title=get_settings().app_name, version="3.3.0", lifespan=lifespan)


@app.middleware("http")
async def require_access_code(request: Request, call_next):
    """Every /api request must carry the access code (X-Access-Code header) when ACCESS_CODE is set.
    /health stays open so the hosting provider can check that the backend is up; it reveals nothing private."""
    code = get_settings().access_code.strip()
    if code and request.url.path.startswith("/api") and request.method != "OPTIONS":
        given = request.headers.get("x-access-code", "")
        if not hmac.compare_digest(given.encode(), code.encode()):
            return JSONResponse({"detail": "Wrong or missing access code."}, status_code=401)
    return await call_next(request)


# Added after the access check, so it wraps it: browser preflights and 401 answers still carry CORS headers.
app.add_middleware(CORSMiddleware, allow_origins=["*"], allow_methods=["*"], allow_headers=["*"])
app.include_router(router, prefix="/api")
app.include_router(qr_page.router)  # /qr/<token>: no access code, the temporary token is the permission


@app.get("/health")
def health():
    return {"status": "ok", "access_code_required": bool(get_settings().access_code.strip())}
