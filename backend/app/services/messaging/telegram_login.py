"""Logging in to anyone's Telegram account from the app, instead of `cli telegram-login` and .env. Two ways:

  QR code (no code to wait for, like Telegram Desktop):
  1. start_qr()         a QR code to scan in Telegram on the phone: Settings > Devices > Link Desktop Device
  2. (background)       logged in when scanned, or Telegram asks for the two-step verification password

  Code:
  1. start(phone)       Telegram sends a login code (to the Telegram app, or by SMS / email / call)
  2. submit_code(code)  logged in, or Telegram asks for the two-step verification password

  Then, if asked: submit_password() -> logged in.

Each user of the app has their own LoginFlow (user_id). On success the session is saved on that user only
(credentials.py) and their account connects right away. The same Telethon client is
kept between the steps (Telegram requires the code to be entered on the connection that requested it), on its own
event loop thread, like the account itself. One login at a time.
"""
from __future__ import annotations

import asyncio
import logging
import threading
from typing import Callable

from app.services.messaging import credentials

log = logging.getLogger(__name__)


class LoginError(Exception):
    pass


def _friendly(e: Exception) -> str:
    name = type(e).__name__
    return {
        "PhoneNumberInvalidError": "Telegram does not accept this phone number. Use the international format, e.g. +46701234567.",
        "PhoneNumberBannedError": "Telegram has banned this phone number.",
        "PhoneCodeInvalidError": "That code is not right. Check the code in your Telegram app and try again.",
        "PhoneCodeExpiredError": "The code has expired. Start again to get a new code.",
        "PasswordHashInvalidError": "That two-step verification password is not right.",
        "ApiIdInvalidError": "Telegram does not accept this API id / API hash. Copy them again from my.telegram.org.",
        "FloodWaitError": f"Telegram asks to wait before trying again ({getattr(e, 'seconds', '?')} seconds).",
    }.get(name, f"Telegram: {e}")


_SMS = "by SMS to your phone"
_DELIVERY = {  # how Telegram sent the code (auth.SentCodeType...), in words for the surgeon
    "SentCodeTypeApp": 'as a message inside your Telegram app, not an SMS. Open Telegram (on this phone or any device where '
                       'you are logged in) > Chats > the chat called "Telegram" with a blue check mark (look in Archived '
                       "chats too if you do not see it). The code is in its newest message",
    "SentCodeTypeSms": _SMS, "SentCodeTypeSmsWord": _SMS, "SentCodeTypeSmsPhrase": _SMS, "SentCodeTypeFirebaseSms": _SMS,
    "SentCodeTypeCall": "by a phone call that reads the code",
    "SentCodeTypeFlashCall": "as a missed call: the code is the last digits of the number that called",
    "SentCodeTypeMissedCall": "as a missed call: the code is the last digits of the number that called",
    "SentCodeTypeFragmentSms": "on fragment.com (your number is an anonymous Fragment number)",
}
_NEXT = {  # what "send another way" will use (auth.CodeType...)
    "CodeTypeSms": "Send by SMS instead", "CodeTypeCall": "Call me with the code", "CodeTypeFlashCall": "Send as a missed call",
    "CodeTypeMissedCall": "Send as a missed call", "CodeTypeFragmentSms": "Send on fragment.com",
}


def _delivery(sent) -> tuple[str, str | None]:
    """(how the code was sent, label for sending it another way or None)."""
    kind = getattr(sent, "type", None)
    name = type(kind).__name__
    if name == "SentCodeTypeSetUpEmailRequired":
        raise LoginError("Telegram wants this account to have a login email before it sends codes to new apps. In the "
                         "Telegram app on your phone, look under Settings > Privacy and Security for Login Email, set it "
                         "up, then tap Send code again.")
    if name == "SentCodeTypeEmailCode":
        how = f"by email to {getattr(kind, 'email_pattern', 'your login email')}"
    else:
        how = _DELIVERY.get(name, "to your Telegram app")
    if getattr(kind, "length", None):
        how = f"({kind.length} digits) {how}"
    nxt = getattr(sent, "next_type", None)
    return how, (_NEXT.get(type(nxt).__name__, "Send the code another way") if nxt is not None else None)


def _new_client(api_id: int, api_hash: str):
    from telethon import TelegramClient
    from telethon.sessions import StringSession

    return TelegramClient(StringSession(), api_id, api_hash, **credentials.CLIENT_PARAMS)


class LoginFlow:
    def __init__(self, user_id: str = "", client_factory: Callable = _new_client, on_success: Callable[[], None] = lambda: None):
        self.user_id = user_id
        self._client_factory = client_factory
        self._on_success = on_success
        self._loop: asyncio.AbstractEventLoop | None = None
        self._client = None
        self._phone: str | None = None
        self._phone_code_hash: str | None = None
        self.step = "idle"  # idle | code_sent | qr_waiting | password_needed
        self.code_delivery: str | None = None  # how Telegram sent the code, in words
        self.resend_label: str | None = None  # "Send by SMS instead", when Telegram offers another way
        self.qr_url: str | None = None  # tg://login?token=... shown as a QR code while step == qr_waiting
        self.error: str | None = None  # a QR login that failed in the background
        self._qr = None
        self._qr_task = None

    def _run(self, coro, timeout: float = 60):
        if self._loop is None:
            self._loop = asyncio.new_event_loop()
            threading.Thread(target=self._loop.run_forever, name="telegram-login", daemon=True).start()
        return asyncio.run_coroutine_threadsafe(coro, self._loop).result(timeout)

    @property
    def phone_hint(self) -> str | None:
        """The phone number being logged in, mostly hidden (+46 *** ** 67)."""
        p = self._phone
        return f"{p[:3]} *** {p[-2:]}" if p and len(p) > 5 else None

    def _api(self, api_id: int | None, api_hash: str | None):
        if api_id and api_hash:
            credentials.save(self.user_id, telegram_api_id=int(api_id), telegram_api_hash=api_hash.strip())
        c = credentials.load(self.user_id)
        if not c.has_api:
            raise LoginError("The API id and API hash are needed first (from my.telegram.org > API development tools).")
        return c

    # ------------------------------------------------------------------ log in with a QR code (no code needed)

    def start_qr(self, api_id: int | None = None, api_hash: str | None = None) -> str:
        """Show a QR code; the surgeon scans it in Telegram on the phone (Settings > Devices > Link Desktop Device).
        Waiting for the scan happens in the background; the app polls the state."""
        c = self._api(api_id, api_hash)
        self.cancel()

        async def go():
            self._client = self._client_factory(c.api_id, c.api_hash)
            await self._client.connect()
            return await self._client.qr_login()

        try:
            self._qr = self._run(go())
        except Exception as e:
            self.cancel()
            raise LoginError(_friendly(e)) from e
        self.qr_url, self.step, self.error = self._qr.url, "qr_waiting", None
        self._qr_task = asyncio.run_coroutine_threadsafe(self._wait_for_scan(), self._loop)
        log.info("Telegram QR login started")
        return self.step

    async def _wait_for_scan(self) -> None:
        from telethon.errors import SessionPasswordNeededError

        for _ in range(20):  # each QR code lives about 30 seconds; renew it for up to ~10 minutes
            try:
                await self._qr.wait()
            except asyncio.TimeoutError:
                await self._qr.recreate()
                self.qr_url = self._qr.url
                continue
            except SessionPasswordNeededError:
                self.qr_url, self.step = None, "password_needed"
                return
            except asyncio.CancelledError:
                raise
            except Exception as e:
                log.exception("Telegram QR login failed")
                self.error = _friendly(e)
                break
            else:
                self.qr_url = None
                self.step = await self._finish()
                return
        else:
            self.error = "The QR code expired. Tap Log in with QR code to get a new one."
        await self._client.disconnect()
        self._client, self.qr_url, self.step = None, None, "idle"

    # ------------------------------------------------------------------ log in with a code sent by Telegram

    def start(self, phone: str, api_id: int | None = None, api_hash: str | None = None) -> str:
        phone = "".join(ch for ch in (phone or "") if ch.isdigit() or ch == "+")
        if not phone.startswith("+") or len(phone) < 8:
            raise LoginError("Enter the phone number in international format, starting with + (e.g. +46701234567).")
        c = self._api(api_id, api_hash)
        self.cancel()

        async def go():
            self._client = self._client_factory(c.api_id, c.api_hash)
            await self._client.connect()
            return await self._client.send_code_request(phone)

        try:
            sent = self._run(go())
            self.code_delivery, self.resend_label = _delivery(sent)
        except LoginError:
            self.cancel()
            raise
        except Exception as e:
            self.cancel()
            raise LoginError(_friendly(e)) from e
        log.info("Telegram login code sent (%s)", type(getattr(sent, "type", None)).__name__)
        self._phone_code_hash = sent.phone_code_hash
        self._phone, self.step = phone, "code_sent"
        return self.step

    def resend(self) -> str:
        """Ask Telegram to send the code another way (usually SMS or a call), when it offers one."""
        if self.step != "code_sent":
            raise LoginError("Start again: enter your phone number to get a code.")

        async def go():
            from telethon.tl.functions.auth import ResendCodeRequest

            return await self._client(ResendCodeRequest(phone_number=self._phone, phone_code_hash=self._phone_code_hash))

        try:
            sent = self._run(go())
            self.code_delivery, self.resend_label = _delivery(sent)
        except LoginError:
            raise
        except Exception as e:
            raise LoginError(_friendly(e)) from e
        log.info("Telegram login code re-sent (%s)", type(getattr(sent, "type", None)).__name__)
        self._phone_code_hash = getattr(sent, "phone_code_hash", None) or self._phone_code_hash
        return self.step

    def submit_code(self, code: str) -> str:
        if self.step != "code_sent":
            raise LoginError("Start again: enter your phone number to get a code.")
        code = "".join(ch for ch in (code or "") if ch.isdigit())

        async def go():
            from telethon.errors import SessionPasswordNeededError

            try:
                await self._client.sign_in(phone=self._phone, code=code, phone_code_hash=self._phone_code_hash)
            except SessionPasswordNeededError:
                return "password_needed"
            return await self._finish()

        try:
            self.step = self._run(go())
        except Exception as e:
            if type(e).__name__ == "PhoneCodeExpiredError":
                self.cancel()
            raise LoginError(_friendly(e)) from e
        return self.step

    def submit_password(self, password: str) -> str:
        if self.step != "password_needed":
            raise LoginError("No password was asked for. Start again.")

        async def go():
            await self._client.sign_in(password=password)
            return await self._finish()

        try:
            self.step = self._run(go())
        except Exception as e:
            raise LoginError(_friendly(e)) from e
        return self.step

    async def _finish(self) -> str:
        session = self._client.session.save()
        await self._client.disconnect()
        self._client = None
        credentials.save(self.user_id, telegram_session=session)
        log.info("Telegram login completed from the app")
        await asyncio.get_running_loop().run_in_executor(None, self._on_success)
        self._phone = self._phone_code_hash = None
        return "idle"

    def cancel(self) -> None:
        if self._qr_task is not None:
            self._qr_task.cancel()
            self._qr_task = None
        if self._client is not None:
            try:
                self._run(self._client.disconnect(), timeout=10)
            except Exception:
                pass
        self._client, self._phone, self._phone_code_hash, self.step = None, None, None, "idle"
        self.code_delivery = self.resend_label = self.qr_url = self._qr = self.error = None
