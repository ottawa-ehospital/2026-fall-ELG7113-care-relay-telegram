"""Operational commands (run inside backend/, or with `docker compose exec backend` in front).

  python -m app.cli check                  test the OpenAI key; how many people have connected Telegram
  python -m app.cli telegram-login         test a Telegram login by code from the terminal (nothing is saved)
  python -m app.cli telegram-qr            test a Telegram login by QR code from the terminal (nothing is saved)
  python -m app.cli reset                  clear everyone's conversations, contacts and saved memories (logins stay)

Telegram logins are per person and are made in the app (Connect Telegram); the terminal tests only check that
Telegram accepts a login with the server's TELEGRAM_API_ID / TELEGRAM_API_HASH, then end that test login again.
"""
from __future__ import annotations

import sys

from app.config import get_settings
from app.db.database import get_session_factory, init_db


def cmd_check():
    s = get_settings()
    ok = True
    print("ChatGPT:")
    if s.llm_ready():
        try:
            from openai import OpenAI

            client = OpenAI(api_key=s.openai_api_key, base_url=s.openai_base_url or None)
            reply = client.chat.completions.create(model=s.openai_model, messages=[{"role": "user", "content": "Reply with the single word: ready"}])
            print(f"  OK  {s.openai_model} replied {reply.choices[0].message.content.strip()!r}")
            print(f"  OK  voice notes on: {s.openai_tts_model} (speech), {s.openai_transcribe_model} (transcription)")
        except Exception as e:
            ok = False
            print(f"  !!  OpenAI check failed: {e}")
    else:
        ok = False
        print("  !!  no OPENAI_API_KEY in backend/.env: the assistant cannot answer without it")

    print("Telegram:")
    from app.services.messaging import credentials

    init_db()
    n = len(credentials.users_with_login())
    print(f"  --  {n} {'person has' if n == 1 else 'people have'} connected their own Telegram account in the app")
    print("  OK  default API id/hash set" if s.telegram_api_id and s.telegram_api_hash
          else "  --  no default API id/hash: each person enters their own (from my.telegram.org) in the app")
    print("\nAll good." if ok else "\nFix the lines marked !! and run check again.")


def _test_api():
    from app.services.messaging import credentials

    s = get_settings()
    if not (s.telegram_api_id and s.telegram_api_hash):
        sys.exit("Put TELEGRAM_API_ID and TELEGRAM_API_HASH in backend/.env to test (from https://my.telegram.org).")
    return s.telegram_api_id, s.telegram_api_hash, credentials.CLIENT_PARAMS


def cmd_telegram_login():
    """Test: phone number, the code, and the 2-step password if set. The test login is ended right after."""
    api_id, api_hash, params = _test_api()
    from telethon.sessions import StringSession
    from telethon.sync import TelegramClient

    print("Test a Telegram login. Phone number in international format, e.g. +16475551234.")
    print('Telegram then sends a code to your Telegram app (the chat called "Telegram").\n')
    with TelegramClient(StringSession(), api_id, api_hash, **params) as client:
        me = client.get_me()
        client.log_out()  # ends only this test login; nothing else in the account changes
    print(f"\nWorks: logged in as {' '.join(filter(None, [me.first_name, me.last_name]))}, and the test login was ended again.")
    print("Now connect in the app: Connect Telegram.")


def cmd_telegram_qr():
    """Test: scan a QR code printed in the terminal (Telegram > Settings > Devices > Link Desktop Device). No code
    involved. The test login is ended right after."""
    import asyncio

    import segno
    from telethon import TelegramClient
    from telethon.errors import SessionPasswordNeededError
    from telethon.sessions import StringSession

    api_id, api_hash, params = _test_api()

    async def go():
        client = TelegramClient(StringSession(), api_id, api_hash, **params)
        await client.connect()
        qr = await client.qr_login()
        for _ in range(10):
            print("\nOn your phone: Telegram > Settings > Devices > Link Desktop Device, and scan this code:\n")
            segno.make(qr.url, error="m").terminal(compact=True)
            print("(waiting up to 30 seconds; a new code follows if it expires)")
            try:
                await qr.wait(30)
                break
            except asyncio.TimeoutError:
                await qr.recreate()
            except SessionPasswordNeededError:
                import getpass

                await client.sign_in(password=getpass.getpass("Two-step verification password: "))
                break
        else:
            sys.exit("Not scanned in time. Run the command again.")
        me = await client.get_me()
        await client.log_out()  # ends only this test login
        return me

    me = asyncio.run(go())
    print(f"\nWorks: logged in as {' '.join(filter(None, [me.first_name, me.last_name]))}, and the test login was ended again.")


def cmd_reset():
    from app.db.models import Contact, Memory, Message

    init_db()
    db = get_session_factory()()
    for model in (Message, Memory, Contact):
        db.query(model).delete()
    db.commit()
    db.close()
    print("Everyone's conversations, contacts and saved memories cleared. Telegram logins are kept;")
    print("contacts come back when the backend restarts (docker compose restart backend).")


if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else "check"
    args = sys.argv[2:]
    commands = {
        "check": cmd_check,
        "telegram-login": cmd_telegram_login,
        "telegram-qr": cmd_telegram_qr,
        "reset": cmd_reset,
        "init": lambda: (init_db(), print("Database ready.")),
    }
    if cmd not in commands:
        sys.exit(__doc__)
    commands[cmd]()
