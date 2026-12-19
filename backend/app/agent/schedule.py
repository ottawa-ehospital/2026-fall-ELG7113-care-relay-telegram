"""Scheduling (the Calendar tab, and the agent): things that happen later, optionally repeating.

  message   a Telegram message sent from the user's account ("5 December at 9: send Hesam happy birthday")
  reminder  told to the user in the conversation ("remind me at 5 to call Anna")
  agent     a request the assistant carries out at that time, as if the user said it then ("every morning at 8 tell me
            what is new", "on Friday at 5 ask Hesam whether he is free and tell me what he says")

Made by the agent through the tools below, or from the app's Calendar tab (api/routes.py, /api/schedule).

A background thread (start / stop, from main.py) looks every SCHEDULER_SECONDS for tasks that are due and runs them.
A message goes to the chat chosen when it was scheduled (a name that fits several people is asked about then, never
guessed at send time). The user is told with an assistant message (meta.notice), which the app reads aloud when it is
open. A failed send is tried again (RETRY_MINUTES later, MAX_ATTEMPTS in all) before it counts as failed. Repeating
tasks then move to their next time, on the user's clock (tz_offset_minutes).

Run as one backend process (one uvicorn worker), like the rest: a task is claimed before it runs, but only within
one process. The database keeps the tasks, so a restart loses nothing; what fell due meanwhile runs on start.
"""
from __future__ import annotations

import calendar
import logging
import threading
from datetime import datetime, timedelta, timezone

from sqlalchemy.orm import Session

from app.db.database import get_session_factory
from app.db.models import ScheduledTask

log = logging.getLogger(__name__)
SCHEDULER_SECONDS = 15
RETRY_MINUTES = 5
MAX_ATTEMPTS = 3
KINDS = ("message", "reminder", "agent")
REPEATS = ("none", "daily", "weekdays", "weekly", "monthly")
FORMATS = ("text", "voice", "both")
MAX_PENDING = 200  # per user
EARLY_SLACK = timedelta(seconds=60)  # "now" may be a few seconds in the past by the time it arrives


def utcnow() -> datetime:
    """Naive UTC, as the tasks are stored."""
    return datetime.now(timezone.utc).replace(tzinfo=None)


def to_utc(local_iso: str, tz_offset_minutes: int) -> datetime:
    """'2026-12-05T09:00' on the user's clock -> naive UTC. A time with its own offset ('...+03:00' or 'Z') is used as
    given."""
    t = datetime.fromisoformat((local_iso or "").strip().replace("Z", "+00:00"))
    if t.tzinfo is not None:
        return t.astimezone(timezone.utc).replace(tzinfo=None)
    return t - timedelta(minutes=tz_offset_minutes)


def local(t: datetime, tz_offset_minutes: int) -> datetime:
    return t + timedelta(minutes=tz_offset_minutes)


def when_text(t: datetime, tz_offset_minutes: int) -> str:
    """'Sat 05 Dec 09:00' on the user's clock."""
    return local(t, tz_offset_minutes).strftime("%a %d %b %H:%M")


def next_run(t: datetime, repeat: str, tz_offset_minutes: int) -> datetime | None:
    """The time after t for a repeating task (None for a one-off), counted on the user's clock."""
    if repeat == "daily":
        return t + timedelta(days=1)
    if repeat == "weekly":
        return t + timedelta(days=7)
    if repeat == "weekdays":
        n = t + timedelta(days=1)
        while local(n, tz_offset_minutes).weekday() >= 5:  # Saturday, Sunday
            n += timedelta(days=1)
        return n
    if repeat == "monthly":
        lt = local(t, tz_offset_minutes)
        year, month = (lt.year + 1, 1) if lt.month == 12 else (lt.year, lt.month + 1)
        day = min(lt.day, calendar.monthrange(year, month)[1])
        return lt.replace(year=year, month=month, day=day) - timedelta(minutes=tz_offset_minutes)
    return None


# ---------------------------------------------------------------- making, listing, cancelling

class ScheduleError(ValueError):
    pass


def create(db: Session, user_id: str, *, kind: str, text: str, run_at: datetime, repeat: str = "none",
           tz_offset_minutes: int = 0, chat_id: str | None = None, recipient_name: str | None = None,
           fmt: str = "text", language: str | None = None) -> ScheduledTask:
    text = (text or "").strip()
    if kind not in KINDS:
        raise ScheduleError("Unknown kind: a message, a reminder, or a request to the assistant.")
    if not text:
        raise ScheduleError("Nothing to schedule: the text is empty.")
    if kind == "message" and not chat_id:
        raise ScheduleError("A scheduled message needs a recipient.")
    if repeat not in REPEATS:
        raise ScheduleError(f"Repeat must be one of: {', '.join(REPEATS)}.")
    if fmt not in FORMATS:
        raise ScheduleError(f"Format must be one of: {', '.join(FORMATS)}.")
    if run_at < utcnow() - EARLY_SLACK:
        raise ScheduleError(f"That time has passed ({when_text(run_at, tz_offset_minutes)}). Nothing was scheduled.")
    if run_at > utcnow() + timedelta(days=400):
        raise ScheduleError("That is more than a year ahead. Nothing was scheduled.")
    if db.query(ScheduledTask).filter(ScheduledTask.user_id == user_id, ScheduledTask.status == "pending").count() >= MAX_PENDING:
        raise ScheduleError(f"There are already {MAX_PENDING} scheduled items. Cancel some first.")
    t = ScheduledTask(user_id=user_id, kind=kind, text=text, run_at=run_at, repeat=repeat, tz_offset_minutes=tz_offset_minutes,
                      chat_id=chat_id if kind == "message" else None, recipient_name=recipient_name if kind == "message" else None,
                      format=fmt, language=language)
    db.add(t)
    db.commit()
    return t


def pending(db: Session, user_id: str) -> list[ScheduledTask]:
    return (db.query(ScheduledTask).filter(ScheduledTask.user_id == user_id, ScheduledTask.status.in_(("pending", "running")))
            .order_by(ScheduledTask.run_at).all())


def history(db: Session, user_id: str, limit: int = 50) -> list[ScheduledTask]:
    """Finished one-offs (done, failed, cancelled), newest first."""
    return (db.query(ScheduledTask).filter(ScheduledTask.user_id == user_id, ScheduledTask.status.in_(("done", "failed", "cancelled")))
            .order_by(ScheduledTask.created_at.desc()).limit(limit).all())


def get(db: Session, user_id: str, task_id: str) -> ScheduledTask | None:
    return db.query(ScheduledTask).filter(ScheduledTask.user_id == user_id, ScheduledTask.id == task_id).first()


def cancel(db: Session, user_id: str, task_id: str) -> ScheduledTask | None:
    t = get(db, user_id, task_id)
    if t is None or t.status != "pending":
        return None
    t.status = "cancelled"
    db.commit()
    return t


def forget_user(db: Session, user_id: str) -> None:
    db.query(ScheduledTask).filter(ScheduledTask.user_id == user_id).delete()


def describe(t: ScheduledTask) -> str:
    if t.kind == "message":
        what = f"message to {t.recipient_name or t.chat_id}" + {"voice": " (voice note)", "both": " (text and voice note)"}.get(t.format, "")
    else:
        what = "reminder" if t.kind == "reminder" else "request to the assistant"
    rep = "" if t.repeat == "none" else f", repeats {t.repeat}"
    return f"[id {t.id}] {when_text(t.run_at, t.tz_offset_minutes)}: {what}{rep}: “{t.text}” ({t.status})"


# ---------------------------------------------------------------- running what is due

def _notice(db: Session, user_id: str, text: str, t: ScheduledTask, ok: bool) -> None:
    from app.agent import conversation

    conversation.add(db, user_id, "assistant", text, notice=True, scheduled=t.id, error=not ok)


def run_task(db: Session, t: ScheduledTask) -> str:
    """Run one claimed task now. Returns what happened, in words."""
    from app.agent import conversation

    if t.kind == "reminder":
        ok, result = True, "Reminded."
        _notice(db, t.user_id, f"⏰ Reminder: {t.text}", t, True)
    elif t.kind == "agent":
        from app.agent import assistant

        reply = assistant.respond(db, t.user_id, t.text, extra_meta={"scheduled": t.id}, tz_offset_minutes=t.tz_offset_minutes)
        ok = not (reply.meta or {}).get("error")
        result = (reply.content or "")[:500]
        reply.meta = {**(reply.meta or {}), "notice": True, "scheduled": t.id}  # read aloud when it arrives
    else:
        result = conversation.send_to(db, t.user_id, t.chat_id or "", t.text, fmt=t.format, language=t.language)
        ok = result.startswith(("Sent to", "Only part of", "Telegram is not set up"))
        if ok:
            _notice(db, t.user_id, f"⏰ Scheduled message sent to {t.recipient_name or t.chat_id}: “{t.text}”", t, True)
    t.last_result, t.last_run_at = result.split(" Do not send it again")[0][:1000], utcnow()
    if ok:
        t.runs += 1
        t.attempts = 0
        _advance(t, done="done")
    else:
        t.attempts += 1
        if t.attempts < MAX_ATTEMPTS:
            t.run_at, t.status = utcnow() + timedelta(minutes=RETRY_MINUTES), "pending"
        else:
            what = f"message to {t.recipient_name or t.chat_id}" if t.kind == "message" else "request"
            _notice(db, t.user_id, f"⏰ The scheduled {what} could not be done ({t.last_result}). “{t.text}”", t, False)
            t.attempts = 0
            _advance(t, done="failed")
    db.commit()
    return t.last_result or ""


def _advance(t: ScheduledTask, done: str) -> None:
    """After a run: a one-off is finished; a repeating task moves to its next time (skipping any it missed)."""
    n = next_run(t.run_at, t.repeat, t.tz_offset_minutes)
    if n is None:
        t.status = done
        return
    now = utcnow()
    while n <= now:
        n = next_run(n, t.repeat, t.tz_offset_minutes)
    t.run_at, t.status = n, "pending"


def claim(db: Session, t: ScheduledTask) -> bool:
    """Mark a due task as running, unless something else got it first."""
    n = (db.query(ScheduledTask).filter(ScheduledTask.id == t.id, ScheduledTask.status == "pending")
         .update({ScheduledTask.status: "running"}, synchronize_session=False))
    db.commit()
    if n:
        db.refresh(t)
    return bool(n)


def run_due(now: datetime | None = None) -> int:
    """Run every task that is due. Returns how many ran."""
    db = get_session_factory()()
    count = 0
    try:
        due = (db.query(ScheduledTask).filter(ScheduledTask.status == "pending", ScheduledTask.run_at <= (now or utcnow()))
               .order_by(ScheduledTask.run_at).limit(50).all())
        for t in due:
            if not claim(db, t):
                continue
            try:
                run_task(db, t)
                count += 1
            except Exception as e:  # one broken task never stops the others
                log.exception("scheduled task failed")
                db.rollback()
                t = db.get(ScheduledTask, t.id)
                if t is not None:
                    t.status, t.last_result = "pending", f"Error: {e}"
                    t.attempts += 1
                    t.run_at = utcnow() + timedelta(minutes=RETRY_MINUTES)
                    if t.attempts >= MAX_ATTEMPTS:
                        t.status = "failed"
                    db.commit()
    finally:
        db.close()
    return count


def recover_running() -> None:
    """On start: tasks left 'running' by a stop in the middle are due again (they may run twice; better than never)."""
    db = get_session_factory()()
    try:
        db.query(ScheduledTask).filter(ScheduledTask.status == "running").update({ScheduledTask.status: "pending"}, synchronize_session=False)
        db.commit()
    finally:
        db.close()


_stop = threading.Event()
_thread: threading.Thread | None = None


def start() -> None:
    global _thread
    if _thread is not None and _thread.is_alive():
        return
    _stop.clear()
    recover_running()

    def loop() -> None:
        while not _stop.wait(SCHEDULER_SECONDS):
            try:
                run_due()
            except Exception:
                log.exception("scheduler round failed")

    _thread = threading.Thread(target=loop, name="scheduler", daemon=True)
    _thread.start()


def stop() -> None:
    _stop.set()


# ---------------------------------------------------------------- the agent's tools

_WHEN = ("The local date and time on the user's clock, ISO 8601 like '2026-12-05T09:00' (use the user's local time "
         "given above to work out 'tomorrow', 'in 2 hours', 'Monday at 8', '5 December').")
_REPEAT = {"type": "string", "enum": list(REPEATS), "description": "none, or repeat daily / on weekdays / weekly / monthly."}
TOOLS = [
    {"type": "function", "function": {
        "name": "schedule_message",
        "description": "Schedule a Telegram message to be sent later from the user's account (optionally repeating). "
                       "Sent by the backend at that time even if the app is closed. Shown in the app's Calendar.",
        "parameters": {"type": "object", "properties": {
            "recipient": {"type": "string", "description": "The name as the user said it, an @username, or a chat id."},
            "text": {"type": "string", "description": "The message: only what the user wants to say, in the language it should be sent in."},
            "format": {"type": "string", "enum": list(FORMATS), "description": "text; voice = only a voice note; both."},
            "language": {"type": "string", "description": "The language of text, e.g. 'English', 'Arabic', 'French'."},
            "when": {"type": "string", "description": _WHEN},
            "repeat": _REPEAT,
        }, "required": ["recipient", "text", "format", "language", "when", "repeat"], "additionalProperties": False}}},
    {"type": "function", "function": {
        "name": "schedule_reminder",
        "description": "Remind the user of something at a time (told in this conversation, read aloud if the app is open).",
        "parameters": {"type": "object", "properties": {
            "text": {"type": "string", "description": "What to remind them of, in the user's language."},
            "when": {"type": "string", "description": _WHEN},
            "repeat": _REPEAT,
        }, "required": ["text", "when", "repeat"], "additionalProperties": False}}},
    {"type": "function", "function": {
        "name": "schedule_assistant_task",
        "description": "Have the assistant do something at a later time, as if the user asked then: e.g. 'every morning "
                       "at 8 tell me what is new', 'on Friday at 5 ask Hesam whether he is free and tell me the answer'.",
        "parameters": {"type": "object", "properties": {
            "request": {"type": "string", "description": "The request, written as the user would say it then, in their language."},
            "when": {"type": "string", "description": _WHEN},
            "repeat": _REPEAT,
        }, "required": ["request", "when", "repeat"], "additionalProperties": False}}},
    {"type": "function", "function": {
        "name": "list_scheduled",
        "description": "The user's scheduled messages, reminders and assistant tasks (with ids), soonest first.",
        "parameters": {"type": "object", "properties": {
            "include_finished": {"type": "boolean", "description": "Also the recent ones already done, failed or cancelled."},
        }, "required": ["include_finished"], "additionalProperties": False}}},
    {"type": "function", "function": {
        "name": "cancel_scheduled",
        "description": "Cancel something scheduled (id from list_scheduled), when the user asks.",
        "parameters": {"type": "object", "properties": {
            "task_id": {"type": "string", "description": "The id shown by list_scheduled."},
        }, "required": ["task_id"], "additionalProperties": False}}},
]
NAMES = {t["function"]["name"] for t in TOOLS}


def run(db: Session, user_id: str, name: str, args: dict, tz_offset_minutes: int = 0) -> str:
    try:
        return _run(db, user_id, name, args, tz_offset_minutes)
    except ScheduleError as e:
        return str(e)
    except ValueError:
        return "That date and time could not be read: give it as 2026-12-05T09:00. Nothing was scheduled."


def _repeat_text(repeat: str) -> str:
    return "" if repeat == "none" else f", repeating {repeat}"


def _run(db: Session, user_id: str, name: str, args: dict, tz: int) -> str:
    if name in ("schedule_message", "schedule_reminder", "schedule_assistant_task"):
        run_at = to_utc(args.get("when", ""), tz)
        repeat = args.get("repeat") or "none"
        if name == "schedule_reminder":
            t = create(db, user_id, kind="reminder", text=args.get("text", ""), run_at=run_at, repeat=repeat, tz_offset_minutes=tz)
            return f"Reminder scheduled for {when_text(t.run_at, tz)}{_repeat_text(repeat)} (id {t.id})."
        if name == "schedule_assistant_task":
            t = create(db, user_id, kind="agent", text=args.get("request", ""), run_at=run_at, repeat=repeat, tz_offset_minutes=tz)
            return f"I will do that on {when_text(t.run_at, tz)}{_repeat_text(repeat)} (id {t.id})."
        from app.agent import people

        target = people.resolve(user_id, args.get("recipient", ""), db, nothing="Nothing was scheduled")
        if isinstance(target, str):
            return target  # several people fit, or nobody: the agent asks
        if not target.chat_id:
            return f"{target.name} has no Telegram chat. Nothing was scheduled."
        t = create(db, user_id, kind="message", text=args.get("text", ""), run_at=run_at, repeat=repeat, tz_offset_minutes=tz,
                   chat_id=str(target.chat_id), recipient_name=target.name, fmt=args.get("format") or "text",
                   language=args.get("language"))
        how = {"voice": " as a voice note", "both": " as text and a voice note"}.get(t.format, "")
        return (f"Scheduled: a message to {t.recipient_name}{how} on {when_text(t.run_at, tz)}{_repeat_text(repeat)} "
                f"(id {t.id}). It is sent even if the app is closed.")
    if name == "list_scheduled":
        rows = pending(db, user_id) + (history(db, user_id, 10) if args.get("include_finished") else [])
        if not rows:
            return "Nothing is scheduled."
        return "Scheduled, soonest first:\n" + "\n".join(describe(t) for t in rows)
    if name == "cancel_scheduled":
        t = cancel(db, user_id, (args.get("task_id") or "").strip())
        return f"Cancelled: {describe(t)}" if t else "No scheduled item with that id is waiting (it may have run already)."
    return f"Unknown tool {name}"
