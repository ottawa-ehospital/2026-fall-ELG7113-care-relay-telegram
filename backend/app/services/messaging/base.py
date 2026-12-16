"""Common interface for messaging. Every outbound message is one the surgeon asked to send."""
from __future__ import annotations

import logging
from dataclasses import dataclass

log = logging.getLogger(__name__)


@dataclass
class SendOutcome:
    sent: bool
    simulated: bool  # True when the platform is not configured and the message was only logged
    detail: str
    platform_message_id: str | None = None
    partial: bool = False  # some parts went out (or may have) and others did not: detail says exactly which


class Messenger:
    platform: str = "base"

    def configured(self) -> bool:  # pragma: no cover - trivial
        return False

    def send(self, platform_id: str, text: str, voice: list[bytes] | None = None, text_too: bool = True) -> SendOutcome:
        """Send the text and/or voice clips. text_too=False with voice clips sends only the voice note."""
        if not self.configured():
            extra = f" (+{len(voice)} voice note)" if voice else ""
            what = "voice only" if voice and not text_too else "text"
            log.info("[%s not configured, message logged only%s, %s] to=%s\n%s", self.platform, extra, what, platform_id, text)
            return SendOutcome(sent=True, simulated=True, detail=f"{self.platform} not set up: message logged only")
        try:
            return self._send(platform_id, text, voice, text_too)
        except Exception as exc:  # network errors are reported to the surgeon, not raised
            log.exception("%s send failed", self.platform)
            return SendOutcome(sent=False, simulated=False, detail=f"{self.platform} error ({type(exc).__name__}): {exc}")

    def _send(self, platform_id: str, text: str, voice: list[bytes] | None = None, text_too: bool = True) -> SendOutcome:  # pragma: no cover
        raise NotImplementedError
