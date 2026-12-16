from app.services.messaging.base import Messenger, SendOutcome
from app.services.messaging.telegram import TelegramMessenger

__all__ = ["get_messenger", "Messenger", "SendOutcome"]


def get_messenger(user_id: str) -> Messenger:
    """Messages go out through this user's own Telegram account."""
    return TelegramMessenger(user_id)
