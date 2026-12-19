"""Finding the person or chat the user means: one resolver for every tool that takes a recipient or a chat.

Names come from speech and from people's own spelling, in any script ("Hesam", "Hessam", "حسام", "Сергей", "José"),
so matching is Unicode-aware (case, accents, Persian/Arabic letter forms, punctuation; titles like "Dr." ignored and
repeated letters collapsed, so "Hessam" = "Hesam"). Four rules, strictest first:

  1. the exact name                                                     certain
  2. every word of the query is a word of the name                     certain
  3. a query word (3+ letters) is the start of a word of the name      not certain ("Sam" never matches "Hesam")
  4. close spelling (per word, 4+ letters)                              not certain

For a one-word query rules 1 and 2 count together: "Hesam" fits "Hesam", "Hesam Jafari" and "Hessam Karimi", and the
user is asked which one. A tool acts on a chat only when exactly one CERTAIN match is found among the user's contacts
(always, also without a Telegram connection) and recent chats (when connected), or when it was given an explicit
@username or id. Everything else is a sentence for the agent, and nothing is done: several certain matches (ask which
one), only uncertain ones (ask the user to confirm), or, when the contacts and chats give nothing, people found by
Telegram's own search: strangers until the user confirms one, never used directly.
"""
from __future__ import annotations

import difflib
import logging
import re
import threading
import time
import unicodedata
from dataclasses import dataclass, field, replace

from app.services.messaging.telegram_account import TelegramChat, accounts

log = logging.getLogger(__name__)

TITLES = {"dr", "doctor", "prof", "professor", "mr", "mrs", "ms", "miss", "sir", "dear"}
CACHE_SECONDS = 60
SEARCH_CACHE_SECONDS, SEARCH_CACHE_SIZE = 15 * 60, 100  # people found by Telegram's search, so their id works later
MAX_LISTED = 10
FUZZY_RATIO = 0.82
_cache: dict[str, tuple[float, list[TelegramChat]]] = {}  # user id -> (time, recent chats)
_search_cache: dict[str, dict[str, tuple[float, "Candidate"]]] = {}  # user id -> chat id -> (time, search result)
_search_lock = threading.Lock()

# Arabic letter forms -> Persian ones, tatweel and zero-width characters removed
_UNIFY = str.maketrans({"ي": "ی", "ى": "ی", "ك": "ک", "ة": "ه", "ـ": None, "‌": None, "‍": None,
                        "‎": None, "‏": None, "﻿": None})


# ---------------------------------------------------------------- normalising names

def norm(text: str | None) -> str:
    """Case-folded, accents dropped, Persian/Arabic forms unified, punctuation -> spaces (keeps @ and _)."""
    s = unicodedata.normalize("NFKD", text or "")
    s = "".join(ch for ch in s if not unicodedata.combining(ch))
    s = s.casefold().translate(_UNIFY)
    s = "".join(ch if ch.isalnum() or ch in "@_" or unicodedata.category(ch).startswith("M") else " " for ch in s)
    return " ".join(s.split())


def bare(normalised: str) -> str:
    """Without titles ("dr lee" -> "lee"); unchanged if only titles are left."""
    words = [w for w in normalised.split() if w not in TITLES]
    return " ".join(words) if words else normalised


def squash(normalised: str) -> str:
    """Repeated letters collapsed: "hessam" -> "hesam", "hesaam" -> "hesam"."""
    return re.sub(r"(.)\1+", r"\1", normalised)


def _close(a: str, b: str) -> bool:
    if squash(a) == squash(b):
        return True
    if len(a) < 4 or len(b) < 4:
        return False
    return difflib.SequenceMatcher(None, squash(a), squash(b)).ratio() >= FUZZY_RATIO


# ---------------------------------------------------------------- candidates

@dataclass
class Candidate:
    chat_id: str  # Telegram id of the chat ('' for a contact without a Telegram id)
    name: str
    kind: str = "person"  # person | bot | group | channel | chat
    username: str | None = None
    names: list[str] = field(default_factory=list)  # every name to match against
    contact_id: str | None = None  # the user's Contact row, if any
    in_contacts: bool = False
    unread: int = 0
    last_text: str = ""
    last_date: str | None = None
    last_out: bool = False
    recency: int = 10**6  # position in the recent chats (0 = newest)
    from_search: bool = False

    @property
    def key(self) -> str:
        return self.chat_id or f"contact:{self.contact_id}"


def _from_chat(c: TelegramChat, i: int, from_search: bool = False) -> Candidate:
    return Candidate(chat_id=str(c.chat_id), name=c.name, kind=c.kind, username=c.username, names=[c.name],
                     in_contacts=bool(getattr(c, "contact", False)), unread=c.unread or 0, last_text=c.last_text or "",
                     last_date=c.last_date, last_out=bool(c.last_out), recency=i, from_search=from_search)


def _connected(user_id: str) -> bool:
    try:
        return bool(getattr(accounts.get(user_id), "connected", False))
    except Exception:
        return False


def recent_chats(user_id: str, fresh: bool = False) -> list[TelegramChat]:
    """The user's recent chats (up to 200), cached for a minute for name lookups."""
    hit = _cache.get(user_id)
    if not fresh and hit and time.time() - hit[0] < CACHE_SECONDS:
        return hit[1]
    chats = accounts.get(user_id).chats(limit=200)
    _cache[user_id] = (time.time(), chats)
    return chats


def _remember_search(user_id: str, found: list[Candidate]) -> None:
    """Keep the latest people-search results for a while, so an id the user picks from them is known later."""
    now = time.time()
    with _search_lock:
        kept = _search_cache.setdefault(user_id, {})
        for c in found:
            if c.chat_id:
                kept[c.chat_id] = (now, c)
        for cid in [k for k, (t, _) in kept.items() if now - t > SEARCH_CACHE_SECONDS]:
            del kept[cid]
        while len(kept) > SEARCH_CACHE_SIZE:
            del kept[min(kept, key=lambda k: kept[k][0])]


def _remembered(user_id: str, chat_id: str) -> Candidate | None:
    with _search_lock:
        hit = (_search_cache.get(user_id) or {}).get(chat_id)
    if hit and time.time() - hit[0] <= SEARCH_CACHE_SECONDS:
        return replace(hit[1])
    return None


def forget(user_id: str) -> None:
    """Drop everything kept in memory about this user's chats (after logging out or clearing the conversation)."""
    _cache.pop(user_id, None)
    with _search_lock:
        _search_cache.pop(user_id, None)


def contact_candidates(user_id: str, db=None) -> list[Candidate]:
    from app.db.models import Contact

    own = db is None
    if own:
        from app.db.database import get_session_factory

        try:
            db = get_session_factory()()
        except Exception:
            return []
    try:
        rows = db.query(Contact).filter(Contact.user_id == user_id, Contact.authorized.is_(True)).all()
        return [Candidate(chat_id=c.platform_id or "", name=c.name, kind="person", contact_id=c.id, in_contacts=True,
                          names=[n for n in dict.fromkeys([c.name, c.telegram_name]) if n]) for c in rows]
    except Exception:  # e.g. no database in an offline check: the recent chats still work
        log.debug("contacts not readable", exc_info=True)
        if not own:
            db.rollback()
        return []
    finally:
        if own:
            db.close()


class Pool:
    """Everything a name could refer to, for one lookup."""

    def __init__(self, user_id: str, db=None, fresh: bool = False) -> None:
        self.user_id = user_id
        self.connected = _connected(user_id)
        self.warning = ""
        by_key: dict[str, Candidate] = {}
        for c in contact_candidates(user_id, db):
            by_key.setdefault(c.key, c)
        if self.connected:
            try:
                chats = recent_chats(user_id, fresh=fresh)
            except Exception as e:  # the contacts still work
                chats = []
                self.warning = f" (The recent chats could not be loaded: {e}.)"
            for i, chat in enumerate(chats):
                cand = _from_chat(chat, i)
                known = by_key.get(cand.key)
                if known:  # a contact with a chat: one candidate, with the chat's details
                    known.names = list(dict.fromkeys([chat.name] + known.names))
                    known.name, known.kind, known.username = chat.name or known.name, chat.kind, chat.username
                    known.unread, known.last_text, known.last_date = cand.unread, cand.last_text, cand.last_date
                    known.last_out, known.recency = cand.last_out, i
                else:
                    by_key[cand.key] = cand
        self.items = sorted(by_key.values(), key=lambda c: (not c.in_contacts, c.recency, c.name.casefold()))

    def server_search(self, query: str) -> list[Candidate]:
        if not self.connected:
            return []
        acc = accounts.get(self.user_id)
        if not hasattr(acc, "search_people"):
            return []
        try:
            found = acc.search_people(query, limit=10) or []
        except Exception:
            log.info("Telegram people search failed", exc_info=True)
            return []
        cands = [_from_chat(c, 10**5 + i, from_search=True) for i, c in enumerate(found)]
        _remember_search(self.user_id, cands)
        return cands


# ---------------------------------------------------------------- matching

def _level(q: str, n: str) -> int | None:
    """Which rule a (normalised) query and name meet: 0 exact, 1 all words, 2 word starts, 3 close spelling."""
    qw, nw = q.split(), n.split()
    if not qw or not nw:
        return None
    if n == q or squash(n) == squash(q):
        return 0
    squashed = {squash(x) for x in nw}

    def same(w: str) -> bool:
        return w in nw or squash(w) in squashed

    def start(w: str) -> bool:
        return len(w) >= 3 and any(x.startswith(w) or squash(x).startswith(squash(w)) for x in nw)

    if all(same(w) for w in qw):
        return 1
    if all(same(w) or start(w) for w in qw):
        return 2
    if all(same(w) or start(w) or any(_close(w, x) for x in nw) for w in qw):
        return 3
    return None


def _tiers(query: str, cands: list[Candidate]) -> list[list[Candidate]]:
    """Hits per rule (exact, all words, start of a word, close spelling), strictest first."""
    q_full = norm(query).lstrip("@")
    variants = [v for v in dict.fromkeys([q_full, bare(q_full)]) if v]
    tiers: list[list[Candidate]] = [[], [], [], []]
    placed: set[str] = set()

    def names_of(c: Candidate) -> list[str]:
        out = []
        for n in c.names + ([c.username] if c.username else []):
            nn = norm(n)
            out += [nn, bare(nn)]
        return [n for n in dict.fromkeys(out) if n]

    for c in cands:
        levels = [lv for q in variants for n in names_of(c) if (lv := _level(q, n)) is not None]
        if levels and c.key not in placed:
            tiers[min(levels)].append(c)
            placed.add(c.key)
    return tiers


def _one_word(query: str) -> bool:
    return len(bare(norm(query).lstrip("@")).split()) == 1


def classify(query: str, cands: list[Candidate]) -> tuple[list[Candidate], list[Candidate]]:
    """(certain, uncertain) matches. Certain: rule 1 or 2 (one word: both together; several words: the exact name
    alone if there is one). Uncertain: rules 3 and 4 (never acted on without the user's confirmation)."""
    tiers = _tiers(query, cands)
    certain = tiers[0] + tiers[1] if _one_word(query) else (tiers[0] or tiers[1])
    keys = {c.key for c in certain}
    return certain, [c for c in tiers[2] + tiers[3] if c.key not in keys]


def match(query: str, cands: list[Candidate]) -> list[Candidate]:
    """The certain matches ([] if none)."""
    return classify(query, cands)[0]


_ID = re.compile(r"(?:id\s*:?\s*|#)?(-?\d{2,})")


def _by_id(cid: str, pool: Pool) -> Candidate | None:
    """A chat id that is not among the contacts and recent chats: a person found by an earlier people search, or
    looked up on Telegram. None when Telegram does not know it."""
    known = _remembered(pool.user_id, cid)
    if known:
        return known
    placeholder = Candidate(chat_id=cid, name=cid, kind="chat")
    if not pool.connected:
        return placeholder
    get_chat = getattr(accounts.get(pool.user_id), "get_chat", None)
    if get_chat is None:
        return placeholder
    try:
        chat = get_chat(cid)
    except (ValueError, TypeError, KeyError):  # Telegram has no such chat for this account
        return None
    except Exception:  # temporary trouble: Telegram may still know it
        log.info("Telegram chat lookup failed", exc_info=True)
        return placeholder
    return _from_chat(chat, 10**5) if chat else None


def _direct(query: str, pool: Pool) -> Candidate | None | bool:
    """A chat id or @username given directly. Returns the candidate, None (direct but unknown) or False (a name)."""
    q = (query or "").strip()
    m = _ID.fullmatch(q.lower())
    if m:
        cid = m.group(1)
        hit = next((c for c in pool.items if c.chat_id == cid), None)
        return hit or _by_id(cid, pool)
    if q.startswith("@") and len(q) > 1:
        user = q[1:].casefold()
        hit = next((c for c in pool.items if c.username and c.username.casefold() == user), None)
        if hit:
            return hit
        found = [c for c in pool.server_search(q) if c.username and c.username.casefold() == user]
        return found[0] if found else None
    return False


# ---------------------------------------------------------------- describing candidates

def _when(iso: str | None) -> str:
    return iso[:16].replace("T", " ") if iso else ""


def _short(text: str, n: int = 60) -> str:
    text = " ".join((text or "").split())
    return text if len(text) <= n else text[: n - 1] + "…"


def describe(c: Candidate) -> str:
    """'Hesam Jafari — person, @hesamj, in contacts, last message 2026-11-19 14:00: “Are you free?” (id 111)'"""
    bits = [c.kind]
    if c.username:
        bits.append("@" + c.username)
    if c.in_contacts:
        bits.append("in contacts")
    elif c.from_search:
        bits.append("found by Telegram search")
    if c.unread:
        bits.append(f"{c.unread} unread")
    if c.last_date:
        bits.append(f"last message {_when(c.last_date)}{' (from the user)' if c.last_out else ''}"
                    + (f": “{_short(c.last_text)}”" if c.last_text else ""))
    return f"{_short(c.name, 60)} — {', '.join(bits)} (id {c.chat_id or 'none'})"


def numbered(cands: list[Candidate], cap: int = MAX_LISTED, start: int = 1) -> str:
    lines = [f"{i}. {describe(c)}" for i, c in enumerate(cands[:cap], start)]
    if len(cands) > cap:
        lines.append(f"... and {len(cands) - cap} more")
    return "\n".join(lines)


def _searched(pool: Pool, server: bool) -> str:
    where = ["the user's contacts"]
    if pool.connected:
        where.append("their 200 most recent chats")
        if server:
            where.append("Telegram's people search")
    else:
        where.append("(Telegram is not connected, so the chats could not be searched)")
    return ", ".join(where[:-1]) + " and " + where[-1] if len(where) > 1 else where[0]


OTHER_SCRIPT = ("If the name may be written in another script or spelling (Latin vs Persian/Arabic/Cyrillic, e.g. "
                "Hesam / حسام), try again with that spelling before asking the user.")


def no_match(query: str, pool: Pool, nothing: str = "Nothing was done", server: bool = True) -> str:
    return (f"No contact or chat matches “{query}”. Searched {_searched(pool, server)}. {nothing}.{pool.warning} "
            "Try another spelling or script (e.g. Hesam / Hessam / حسام), only the first name, find_telegram_people or "
            "list_telegram_chats; if that finds nothing, tell the user what you tried and ask.")


def several(query: str, hits: list[Candidate], nothing: str = "Nothing was done") -> str:
    return (f"Several chats match “{query}” ({len(hits)}). {nothing}. Ask the user which one they mean (show the "
            f"numbered list with these details, then use the id of the one they pick):\n{numbered(hits)}")


def closest(query: str, hits: list[Candidate], nothing: str = "Nothing was done") -> str:
    return (f"Closest matches for “{query}” (not certain):\n{numbered(hits)}\n{nothing}. Ask the user to confirm who "
            "they mean, then use the id.")


def search_results(query: str, found: list[Candidate], nothing: str = "Nothing was done") -> str:
    return (f"{OTHER_SCRIPT} No contact or recent chat matches “{query}”. {nothing}. These are people found by "
            "Telegram's search (strangers unless the user confirms); never use one without asking the user, then use "
            f"the id of the one they confirm:\n{numbered(found)}")


# ---------------------------------------------------------------- the resolver

def resolve(user_id: str, query: str, db=None, nothing: str = "Nothing was done") -> Candidate | str:
    """One chat for what the user said, or a sentence for the agent (no match, several, not certain, or only people
    found by Telegram's search). Only a single certain match, an @username or an id is ever returned as a chat."""
    query = (query or "").strip()
    if not query:
        return f"No recipient or chat was given. {nothing}."
    pool = Pool(user_id, db)
    direct = _direct(query, pool)
    if direct is None:
        return no_match(query, pool, nothing)
    if direct is not False:
        return direct
    certain, uncertain = classify(query, pool.items)
    if not certain and pool.connected:  # the chat list may have changed in the last minute
        pool = Pool(user_id, db, fresh=True)
        certain, uncertain = classify(query, pool.items)
    if len(certain) == 1:
        return certain[0]
    if certain:
        return several(query, certain, nothing)
    if uncertain:
        return closest(query, uncertain, nothing)
    found = pool.server_search(query)
    if found:
        return search_results(query, found, nothing)
    return no_match(query, pool, nothing)


def find_all(user_id: str, query: str, db=None) -> str:
    """Every candidate for a name, with details and ids, marked certain / not certain / Telegram search (acts on
    nothing)."""
    query = (query or "").strip()
    if not query:
        return "No name was given."
    pool = Pool(user_id, db)
    direct = _direct(query, pool)
    if isinstance(direct, Candidate):
        return f"Matches for “{query}” (nothing was done):\n1. {describe(direct)}"
    tiers = _tiers(query, pool.items)
    certain, uncertain = tiers[0] + tiers[1], tiers[2] + tiers[3]
    seen = {c.key for c in certain + uncertain}
    found = [c for c in pool.server_search(query) if c.key not in seen]
    if not (certain or uncertain or found):
        return no_match(query, pool, "Nothing found")
    blocks, n = [], 1
    for title, group in (("Certain matches:", certain),
                         ("Not certain (start of a name or close spelling; the user must confirm):", uncertain),
                         ("Found by Telegram's search (strangers unless the user confirms):", found)):
        if group:
            blocks.append(f"{title}\n{numbered(group, start=n)}")
            n += min(len(group), MAX_LISTED)
    total = len(certain) + len(uncertain) + len(found)
    return (f"Matches for “{query}” ({total}), best first. Nothing was done. Only a certain match may be used without "
            "asking; anything else needs the user's confirmation first.\n" + "\n".join(blocks))
