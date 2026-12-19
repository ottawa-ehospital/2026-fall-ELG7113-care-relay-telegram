"""The Telegram QR code on another screen, for when the app runs on the same phone as Telegram (a phone cannot scan
its own screen, and Telegram refuses a QR login link opened from another app).

The app asks for a short temporary link (/qr/<token>, valid 10 minutes). The surgeon opens it in any browser (a laptop,
a tablet, someone else's phone) and scans the code with Telegram on their own phone. The page needs no access code:
the random token is the permission, it only works while that QR login is waiting, and it shows no account details.
"""
from __future__ import annotations

import secrets
import time

from fastapi import APIRouter, HTTPException
from fastapi.responses import HTMLResponse

router = APIRouter()

LIFETIME = 10 * 60  # seconds; the QR login itself renews its code for about 10 minutes
_ALPHABET = "abcdefghjkmnpqrstuvwxyz23456789"  # no 0/o, 1/l/i: easy to type from the phone screen
_links: dict[str, tuple[str, float]] = {}  # token -> (user id, expiry); one link per user at a time


def new_token(user_id: str) -> str:
    forget(user_id)
    token = "".join(secrets.choice(_ALPHABET) for _ in range(8))
    _links[token] = (user_id, time.time() + LIFETIME)
    return token


def current_token(user_id: str) -> str | None:
    now = time.time()
    for token, (owner, expires) in list(_links.items()):
        if expires < now:
            _links.pop(token, None)
        elif owner == user_id:
            return token
    return None


def forget(user_id: str) -> None:
    for token, (owner, _) in list(_links.items()):
        if owner == user_id:
            _links.pop(token, None)


def _owner(token: str) -> str:
    """The user whose QR login this link shows (404 if the link is unknown or expired)."""
    for known, (owner, expires) in list(_links.items()):
        if secrets.compare_digest(token, known) and time.time() < expires:
            return owner
    raise HTTPException(404, "This link has expired. Get a new one in the app.")


def _svg(data: str) -> str:
    import segno

    return segno.make(data, error="m").svg_inline(scale=7, border=2, dark="#000", light="#fff")


@router.get("/qr/{token}/state")
def qr_state(token: str):
    from app.api.routes import login_for
    from app.services.messaging import credentials

    user_id = _owner(token)
    login = login_for(user_id)
    if login.step == "qr_waiting" and login.qr_url:
        return {"state": "waiting", "svg": _svg(login.qr_url)}
    if login.step == "qr_waiting" and not login.qr_url and not login.error:
        # just scanned: the login is being saved (a moment). Not "ended": the page keeps waiting for "done".
        return {"state": "connecting", "text": "Scanned. Connecting…"}
    if login.step == "password_needed":
        return {"state": "password", "text": "Scanned. Now enter your two-step verification password in the app."}
    if login.step == "idle" and credentials.load(user_id).session and not login.error:
        forget(user_id)
        return {"state": "done", "text": "Connected. You can close this page and go back to the app."}
    return {"state": "ended", "text": login.error or "This QR login has ended. Get a new link in the app."}


@router.get("/qr/{token}", response_class=HTMLResponse)
def qr_page(token: str):
    _owner(token)
    return HTMLResponse(_PAGE.replace("__TOKEN__", token), headers={"Cache-Control": "no-store", "Referrer-Policy": "no-referrer"})


_PAGE = """<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex"><title>Connect Telegram</title>
<style>
  body { margin: 0; font-family: system-ui, -apple-system, Segoe UI, sans-serif; background: #f4f6f8; color: #1d2733; }
  main { max-width: 420px; margin: 0 auto; padding: 28px 16px; text-align: center; }
  h1 { font-size: 22px; margin: 0 0 8px; }
  ol { text-align: left; line-height: 1.6; padding-left: 22px; }
  #qr { background: #fff; border-radius: 14px; padding: 14px; display: inline-block; min-width: 240px; min-height: 240px; }
  #qr svg { width: 260px; height: 260px; display: block; }
  #msg { font-size: 17px; font-weight: 600; margin-top: 18px; }
  .muted { color: #5f6b7a; font-size: 14px; }
</style></head>
<body><main>
  <h1>Connect Telegram</h1>
  <ol>
    <li>On the phone you use with the assistant, open <b>Telegram</b></li>
    <li><b>Settings</b> &gt; <b>Devices</b> &gt; <b>Link Desktop Device</b></li>
    <li>Point the camera at this code</li>
  </ol>
  <div id="qr"><p class="muted">Loading...</p></div>
  <div id="msg"></div>
  <p class="muted">The code renews itself every 30 seconds. This page works for 10 minutes.</p>
</main>
<script>
  const qr = document.getElementById('qr'), msg = document.getElementById('msg');
  async function tick() {
    try {
      const r = await fetch('/qr/__TOKEN__/state', {cache: 'no-store'});
      if (r.status === 404) { qr.style.display = 'none'; msg.textContent = 'This link has expired. Get a new one in the app.'; return; }
      const s = await r.json();
      if (s.state === 'waiting') { qr.innerHTML = s.svg; msg.textContent = ''; }
      else { qr.style.display = 'none'; msg.textContent = s.text; if (s.state !== 'password' && s.state !== 'connecting') return; }
    } catch (e) { msg.textContent = 'No connection, trying again...'; }
    setTimeout(tick, 2000);
  }
  tick();
</script>
</body></html>
"""
