"""The assistant's memory: things worth keeping, saved per user in the database (models.Memory) and found again later,
by the assistant (search_memory) or in the app (GET /api/memory).
"""
from __future__ import annotations

from sqlalchemy import or_
from sqlalchemy.orm import Session

from app.db.models import Memory

MAX_RESULTS = 20

TOOLS = [
    {"type": "function", "function": {
        "name": "save_memory",
        "description": "Save something worth keeping for later: a decision, a date or time, a phone number or address, what "
                       "someone answered, a task, or anything the user asks you to remember.",
        "parameters": {"type": "object", "properties": {
            "about": {"type": "string", "description": "A short topic to find it by, e.g. a person's name or 'meeting'."},
            "text": {"type": "string", "description": "What to remember, complete enough to understand later on its own."},
        }, "required": ["about", "text"], "additionalProperties": False}}},
    {"type": "function", "function": {
        "name": "search_memory",
        "description": "Find what was saved earlier. Words to look for, or an empty string for the most recent memories.",
        "parameters": {"type": "object", "properties": {
            "query": {"type": "string", "description": "Words to look for (any of them), or empty for the latest."},
        }, "required": ["query"], "additionalProperties": False}}},
    {"type": "function", "function": {
        "name": "delete_memory",
        "description": "Delete a saved memory (id from search_memory), when the user asks to forget it.",
        "parameters": {"type": "object", "properties": {
            "memory_id": {"type": "string", "description": "The id shown by search_memory."},
        }, "required": ["memory_id"], "additionalProperties": False}}},
]
NAMES = {t["function"]["name"] for t in TOOLS}


def save(db: Session, user_id: str, about: str, text: str) -> Memory:
    m = Memory(user_id=user_id, about=(about or "").strip()[:200], text=text.strip())
    db.add(m)
    db.commit()
    return m


def search(db: Session, user_id: str, query: str = "", limit: int = MAX_RESULTS) -> list[Memory]:
    """This user's memories containing any of the words (in the topic or the text), newest first."""
    q = db.query(Memory).filter(Memory.user_id == user_id)
    words = [w for w in (query or "").split() if len(w) >= 2]
    if words:
        q = q.filter(or_(*[c.ilike(f"%{w}%") for w in words for c in (Memory.text, Memory.about)]))
    return q.order_by(Memory.created_at.desc()).limit(limit).all()


def delete(db: Session, user_id: str, memory_id: str) -> bool:
    n = db.query(Memory).filter(Memory.user_id == user_id, Memory.id == memory_id).delete()
    db.commit()
    return bool(n)


def run(db: Session, user_id: str, name: str, args: dict) -> str:
    if name == "save_memory":
        text = (args.get("text") or "").strip()
        if not text:
            return "Nothing to save: the text is empty."
        m = save(db, user_id, args.get("about", ""), text)
        return f"Saved (id {m.id})."
    if name == "search_memory":
        found = search(db, user_id, args.get("query", ""))
        if not found:
            return "Nothing saved matches." if (args.get("query") or "").strip() else "Nothing has been saved yet."
        return "Saved memories, newest first:\n" + "\n".join(
            f"[id {m.id}] {m.created_at:%Y-%m-%d %H:%M} UTC, about {m.about or '-'}: {m.text}" for m in found)
    if name == "delete_memory":
        return "Deleted." if delete(db, user_id, args.get("memory_id", "")) else "No saved memory with that id."
    return f"Unknown tool {name}"
