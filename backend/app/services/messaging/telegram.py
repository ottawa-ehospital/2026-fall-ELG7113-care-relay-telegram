"""Sending through a user's own Telegram account (see telegram_account.py). Text, voice notes, or both."""
from __future__ import annotations

import logging

from app.services.messaging import credentials
from app.services.messaging.base import Messenger, SendOutcome
from app.services.messaging.telegram_account import MAX_LEN, accounts

log = logging.getLogger(__name__)


class TelegramMessenger(Messenger):
    platform = "telegram"

    def __init__(self, user_id: str) -> None:
        self.user_id = user_id

    def configured(self) -> bool:
        return credentials.load(self.user_id).complete

    def _send(self, platform_id: str, text: str, voice: list[bytes] | None = None, text_too: bool = True) -> SendOutcome:
        """Send each part (text pieces of up to 4096 characters, then the voice clips) and keep track of what went out.
        A failure after some parts were delivered is reported as partial, never as "nothing was sent". A timeout
        means unknown delivery. Nothing is retried here: a retry could duplicate what already arrived."""
        account = accounts.get(self.user_id)
        if not account.connected:
            return SendOutcome(sent=False, simulated=False, detail=account.error or "Your Telegram account is not connected yet.")
        parts: list[tuple[str, object]] = []
        if text_too or not voice:
            pieces = [text[i : i + MAX_LEN] for i in range(0, len(text), MAX_LEN)] or [text]
            parts += [("the text" if len(pieces) == 1 else f"text part {i} of {len(pieces)}", p) for i, p in enumerate(pieces, 1)]
        clips = voice or []
        parts += [("the voice note" if len(clips) == 1 else f"voice note {i} of {len(clips)}", c) for i, c in enumerate(clips, 1)]
        delivered: list[str] = []
        msg_id = None
        for n, (label, part) in enumerate(parts):
            try:
                if isinstance(part, str):
                    msg_id = account.send_text(platform_id, part)
                else:
                    msg_id = account.send_voice(platform_id, part)
            except Exception as e:
                log.exception("Telegram send failed at %s", label)
                rest = [lab for lab, _ in parts[n + 1 :]]
                error = f"{type(e).__name__}: {e}" if str(e) else type(e).__name__
                if isinstance(e, TimeoutError):
                    detail = _join(delivered, "delivered") + [
                        f"{label} may have been delivered (Telegram did not answer in time; read the chat before retrying)"
                    ] + _join(rest, "not sent")
                    return SendOutcome(sent=True, simulated=False, partial=True, detail="; ".join(detail) + ".",
                                       platform_message_id=msg_id)
                if not delivered:
                    return SendOutcome(sent=False, simulated=False, detail=f"telegram error ({error})")
                detail = _join(delivered, "delivered") + [f"{label} failed ({error})"] + _join(rest, "not sent")
                return SendOutcome(sent=True, simulated=False, partial=True, detail="; ".join(detail) + ".",
                                   platform_message_id=msg_id)
            delivered.append(label)
        with_text = text_too or not voice
        what = ("text and voice note" if with_text else "voice note only") if voice else "text"
        return SendOutcome(sent=True, simulated=False, detail=f"Delivered on Telegram ({what})", platform_message_id=msg_id)


def _join(labels: list[str], verb: str) -> list[str]:
    return [f"{', '.join(labels)} {verb}"] if labels else []
