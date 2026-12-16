"""Voice through the OpenAI API.

  transcribe   speech -> text (Whisper), any language, detected automatically: voice messages read from Telegram
  transcribe_request
               the user's own voice requests recorded in the app: only in VOICE_LANGUAGES (default Arabic, English,
               French), detected among those
  synthesize   text -> OGG/Opus voice notes for Telegram: one short disclosure line in the message's language (who
               it is from, read by an AI assistant), then exactly the message
  speak        text -> MP3 for the app, to read the assistant's answers aloud (no disclosure line)

Without an OpenAI key all of them are unavailable and everything stays text.
"""
from __future__ import annotations

import logging
import re
import threading
from collections import OrderedDict
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass

from app.config import get_settings

log = logging.getLogger(__name__)
TTS_LIMIT = 4000  # the speech endpoint accepts up to 4096 characters per request

# Audio types the app may upload -> the file extension Whisper needs to read them
EXTENSIONS = {
    "audio/wav": "wav", "audio/x-wav": "wav", "audio/wave": "wav", "audio/vnd.wave": "wav",
    "audio/m4a": "m4a", "audio/x-m4a": "m4a", "audio/mp4": "m4a", "audio/aac": "m4a",  # AAC from phones is in an MP4 box
    "audio/webm": "webm", "audio/ogg": "ogg", "audio/opus": "ogg",
    "audio/mpeg": "mp3", "audio/mp3": "mp3", "audio/flac": "flac", "audio/x-flac": "flac",
}

# The spoken disclosure line of a Telegram voice note, in the message's language
DISCLOSURES = {
    "en": "Message from {sender}, read by an AI assistant.",
    "fa": "پیام از طرف {sender}، با صدای دستیار هوش مصنوعی.",
    "ar": "رسالة من {sender}، يقرؤها مساعد ذكاء اصطناعي.",
    "de": "Nachricht von {sender}, vorgelesen von einem KI-Assistenten.",
    "fr": "Message de {sender}, lu par un assistant IA.",
    "es": "Mensaje de {sender}, leído por un asistente de IA.",
    "it": "Messaggio da {sender}, letto da un assistente IA.",
    "tr": "{sender} tarafından gönderilen mesaj, bir yapay zekâ asistanı tarafından okunuyor.",
    "ru": "Сообщение от {sender}, озвучено ИИ-ассистентом.",
    "sv": "Meddelande från {sender}, uppläst av en AI-assistent.",
    "pt": "Mensagem de {sender}, lida por um assistente de IA.",
    "nl": "Bericht van {sender}, voorgelezen door een AI-assistent.",
    "zh": "来自{sender}的消息，由AI助手朗读。",
}
_LANGUAGES = {
    "en": ["english", "eng", "en-us", "en-gb"],
    "fa": ["persian", "farsi", "فارسی", "fas", "per", "pes", "fa-ir"],
    "ar": ["arabic", "عربی", "العربية", "عربي", "ara"],
    "de": ["german", "deutsch", "deu", "ger"],
    "fr": ["french", "français", "francais", "fra", "fre"],
    "es": ["spanish", "español", "espanol", "castellano", "spa"],
    "it": ["italian", "italiano", "ita"],
    "tr": ["turkish", "türkçe", "turkce", "tur"],
    "ru": ["russian", "русский", "rus"],
    "sv": ["swedish", "svenska", "swe"],
    "pt": ["portuguese", "português", "portugues", "por", "pt-br", "pt-pt", "brazilian"],
    "nl": ["dutch", "nederlands", "flemish", "nld", "dut"],
    "zh": ["chinese", "mandarin", "中文", "汉语", "普通话", "zho", "chi", "zh-cn", "zh-tw"],
}
_ALIASES = {alias: code for code, names in _LANGUAGES.items() for alias in [code, *names]}


def available() -> bool:
    return get_settings().voice_available()


def _client():
    from openai import OpenAI

    s = get_settings()
    return OpenAI(api_key=s.openai_api_key, base_url=s.openai_base_url or None, timeout=120, max_retries=2)


def language_code(language: str | None) -> str | None:
    """'Persian', 'farsi', 'فارسی', 'fa', 'English (US)' -> 'fa' / 'en'; None if unknown."""
    key = (language or "").strip().casefold()
    if not key:
        return None
    if key in _ALIASES:
        return _ALIASES[key]
    first = re.split(r"[\s(,;/_]+", key)[0]
    return _ALIASES.get(first) or _ALIASES.get(first.split("-")[0])


def disclosure(sender: str | None = None, language: str | None = None) -> str:
    line = DISCLOSURES.get(language_code(language) or "en", DISCLOSURES["en"])
    return line.format(sender=sender or get_settings().requesting_surgeon)


def spoken_text(text: str, sender: str | None = None, language: str | None = None) -> str:
    """What the voice note says: a disclosure line (who it is from), then the message."""
    return f"{disclosure(sender, language)} {text}"


def _chunks(text: str, limit: int = TTS_LIMIT) -> list[str]:
    """Pieces of at most `limit` characters, in the original order. Cut between sentences; a sentence longer than a
    whole piece is cut at spaces (or anywhere, for a single endless word)."""
    parts, current = [], ""
    for sentence in re.split(r"(?<=[.!?\n。！？؟])\s+", text):
        sentence = sentence.strip()
        while sentence:
            sep = " " if current else ""
            if len(current) + len(sep) + len(sentence) <= limit:
                current += sep + sentence
                break
            if len(sentence) <= limit:  # fits in a piece of its own
                parts.append(current)
                current = ""
                continue
            room = limit - len(current) - len(sep)  # a very long "sentence": fill this piece up to a space
            cut = sentence.rfind(" ", 0, room + 1) if room > 0 else -1
            if cut > 0:
                current += sep + sentence[:cut]
                sentence = sentence[cut:].lstrip()
            elif not current:
                current, sentence = sentence[:limit], sentence[limit:].lstrip()
            parts.append(current)
            current = ""
    if current:
        parts.append(current)
    return [p for p in parts if p]


def _speech(text: str, fmt: str, instructions: str | None = None) -> bytes:
    s = get_settings()
    kw = {"instructions": instructions} if instructions and s.openai_tts_model.startswith("gpt-4o") else {}
    return _client().audio.speech.create(model=s.openai_tts_model, voice=s.openai_tts_voice, input=text,
                                         response_format=fmt, **kw).content


def synthesize(text: str, sender: str | None = None, language: str | None = None) -> list[bytes]:
    """OGG/Opus clips (the format Telegram plays as voice notes), one per ~4000 characters."""
    instructions = f"Speak naturally in {language}." if (language or "").strip() else None
    return [_speech(chunk, "opus", instructions) for chunk in _chunks(spoken_text(text, sender, language))]


def plain(text: str) -> str:
    """Markdown removed, for reading aloud."""
    t = re.sub(r"```.*?```", " ", text or "", flags=re.S)
    t = re.sub(r"!?\[([^\]]*)\]\([^)]*\)", r"\1", t)  # links and images -> their text
    t = re.sub(r"`([^`]*)`", r"\1", t)
    t = re.sub(r"(\*\*|__|\*|~~)(?=\S)(.+?)(?<=\S)\1", r"\2", t)
    t = re.sub(r"^\s{0,3}(#{1,6}|>|[-*+•]|\d+[.)])\s+", "", t, flags=re.M)  # headings, quotes, list markers
    t = re.sub(r"^\s*\|?[\s:|-]+\|[\s:|-]*$", "", t, flags=re.M)  # table rules
    t = re.sub(r"^\s*\|(.*)\|\s*$", lambda m: ", ".join(c.strip() for c in m.group(1).split("|")), t, flags=re.M)
    t = t.replace("|", ", ")
    return re.sub(r"[ \t]+", " ", re.sub(r"\n{3,}", "\n\n", t)).strip()


def speak(text: str) -> bytes:
    """The assistant's answer as MP3 for the app (no disclosure line, markdown removed)."""
    t = plain(text)[:TTS_LIMIT] or "…"
    return _speech(t, "mp3", "Speak naturally and clearly, in the language of the text.")


def transcribe(audio: bytes, filename: str = "voice.ogg") -> str:
    """Speech -> text in the language spoken (detected by Whisper among all languages; never translated). Used for
    voice messages people send to the account."""
    s = get_settings()
    r = _client().audio.transcriptions.create(model=s.openai_transcribe_model, file=(filename, audio))
    return (getattr(r, "text", None) or "").strip()


# ---------------------------------------------------------------- the user's own voice: only their languages

# Whisper reports the language it heard by its English name
WHISPER_NAMES = {
    "arabic": "ar", "english": "en", "french": "fr", "persian": "fa", "farsi": "fa", "urdu": "ur", "pashto": "ps",
    "german": "de", "spanish": "es", "italian": "it", "portuguese": "pt", "dutch": "nl", "turkish": "tr",
    "russian": "ru", "swedish": "sv", "chinese": "zh", "japanese": "ja", "korean": "ko", "hindi": "hi",
    "hebrew": "he", "kurdish": "ku", "malay": "ms", "indonesian": "id", "catalan": "ca", "romanian": "ro",
}
LANGUAGE_NAMES = {"ar": "Arabic", "en": "English", "fr": "French", "fa": "Persian", "de": "German", "es": "Spanish",
                  "it": "Italian", "tr": "Turkish", "ru": "Russian", "sv": "Swedish", "pt": "Portuguese", "nl": "Dutch",
                  "zh": "Chinese", "ur": "Urdu", "he": "Hebrew"}


@dataclass
class Heard:
    text: str
    language: str | None  # ISO 639-1 code of what was heard ("ar"), when known


def _code(name: str | None) -> str | None:
    name = (name or "").strip().lower()
    return name if len(name) == 2 else WHISPER_NAMES.get(name)


def _confidence(r) -> float:
    """How sure Whisper was of a transcription: the average log-probability of its segments, weighted by length."""
    total = weight = 0.0
    for seg in getattr(r, "segments", None) or []:
        lp = getattr(seg, "avg_logprob", None)
        if lp is None:
            continue
        span = max(float(getattr(seg, "end", 0) or 0) - float(getattr(seg, "start", 0) or 0), 0.01)
        total += float(lp) * span
        weight += span
    return total / weight if weight else float("-inf")


def transcribe_request(audio: bytes, filename: str = "voice.wav") -> Heard:
    """The user's voice request -> text, in one of VOICE_LANGUAGES (e.g. Arabic, English or French), never translated.

    Whisper first detects the language itself. If it heard one of the user's languages, that transcript is used. If
    it heard another one (short clips and Arabic dialects are sometimes taken for Persian, Urdu or Spanish), the clip
    is transcribed again in each of the user's languages at once and the version Whisper is most sure of is kept.
    Models other than whisper-1 (gpt-4o-transcribe...) do not report the language: they get the languages as a hint."""
    s = get_settings()
    allowed = s.voice_language_codes()
    if not allowed:
        return Heard(transcribe(audio, filename), None)
    client, model, file = _client(), s.openai_transcribe_model, (filename, audio)
    if len(allowed) == 1:
        r = client.audio.transcriptions.create(model=model, file=file, language=allowed[0])
        return Heard((getattr(r, "text", None) or "").strip(), allowed[0])
    if model.startswith("gpt-transcribe"):  # takes the possible languages itself
        r = client.audio.transcriptions.create(model=model, file=file, extra_body={"languages": allowed})
        return Heard((getattr(r, "text", None) or "").strip(), _code(getattr(r, "language", None)))
    if not model.startswith("whisper"):  # gpt-4o-transcribe and the like: no language report, a hint instead
        names = " or ".join(LANGUAGE_NAMES.get(c, c) for c in allowed)
        r = client.audio.transcriptions.create(model=model, file=file, prompt=(
            f"The speaker speaks {names}. Write exactly what is said, in the language spoken; do not translate."))
        return Heard((getattr(r, "text", None) or "").strip(), None)

    first = client.audio.transcriptions.create(model=model, file=file, response_format="verbose_json")
    text, heard = (getattr(first, "text", None) or "").strip(), _code(getattr(first, "language", None))
    if heard in allowed or not text:
        return Heard(text, heard)
    log.info("Voice request heard as %s, not one of %s: transcribing it in each of those", heard, allowed)

    def attempt(code: str):
        try:
            return code, client.audio.transcriptions.create(model=model, file=file, language=code, response_format="verbose_json")
        except Exception:
            log.exception("transcription in %s failed", code)
            return code, None

    with ThreadPoolExecutor(max_workers=len(allowed)) as pool:
        tries = [(code, r) for code, r in pool.map(attempt, allowed) if r is not None and (getattr(r, "text", None) or "").strip()]
    if not tries:
        return Heard(text, heard)  # the first transcript is all there is
    code, best = max(tries, key=lambda t: _confidence(t[1]))
    return Heard(best.text.strip(), code)


class SpeechCache:
    """Spoken answers (MP3) kept in memory, by (user id, message id), bounded by count and by total bytes."""

    def __init__(self, max_entries: int = 64, max_bytes: int = 32 * 1024 * 1024) -> None:
        self.max_entries, self.max_bytes = max_entries, max_bytes
        self._items: "OrderedDict[tuple[str, str], bytes]" = OrderedDict()
        self._bytes = 0
        self._lock = threading.Lock()

    def get(self, user_id: str, message_id: str) -> bytes | None:
        with self._lock:
            audio = self._items.get((user_id, message_id))
            if audio is not None:
                self._items.move_to_end((user_id, message_id))
            return audio

    def put(self, user_id: str, message_id: str, audio: bytes) -> None:
        if len(audio) > self.max_bytes:
            return  # too big to keep: served, not cached
        with self._lock:
            old = self._items.pop((user_id, message_id), None)
            if old is not None:
                self._bytes -= len(old)
            self._items[(user_id, message_id)] = audio
            self._bytes += len(audio)
            while self._items and (len(self._items) > self.max_entries or self._bytes > self.max_bytes):
                _, dropped = self._items.popitem(last=False)
                self._bytes -= len(dropped)

    def forget_user(self, user_id: str) -> None:
        with self._lock:
            for key in [k for k in self._items if k[0] == user_id]:
                self._bytes -= len(self._items.pop(key))

    def clear(self) -> None:
        with self._lock:
            self._items.clear()
            self._bytes = 0

    def __len__(self) -> int:
        return len(self._items)

    @property
    def size(self) -> int:
        return self._bytes


speech_cache = SpeechCache()
