"""The user's own voice requests are transcribed only in their languages (VOICE_LANGUAGES, default Arabic, English,
French): Whisper is replaced by a fake that answers like the real API (verbose_json: text, language, segments)."""
from types import SimpleNamespace

import pytest


def verbose(text, language, logprob=-0.3):
    return SimpleNamespace(text=text, language=language,
                           segments=[SimpleNamespace(start=0.0, end=2.0, avg_logprob=logprob)])


class FakeWhisper:
    """answers: language code (or None for auto-detection) -> what Whisper returns."""

    def __init__(self, answers):
        self.answers, self.calls = answers, []
        self.audio = SimpleNamespace(transcriptions=SimpleNamespace(create=self._create))

    def _create(self, **kw):
        self.calls.append({k: v for k, v in kw.items() if k != "file"})
        return self.answers[kw.get("language")]


@pytest.fixture()
def whisper(monkeypatch):
    from app.config import get_settings
    from app.services import voice

    monkeypatch.setattr(get_settings(), "openai_transcribe_model", "whisper-1")
    monkeypatch.setattr(get_settings(), "voice_languages", "ar,en,fr")

    def use(answers):
        fake = FakeWhisper(answers)
        monkeypatch.setattr(voice, "_client", lambda: fake)
        return fake
    return use


def test_a_language_of_the_user_is_used_as_heard(whisper):
    from app.services import voice

    fake = whisper({None: verbose("Dis à Hesam que je serai en retard", "french")})
    heard = voice.transcribe_request(b"RIFF", "voice.wav")
    assert heard == voice.Heard("Dis à Hesam que je serai en retard", "fr")
    assert len(fake.calls) == 1 and fake.calls[0]["response_format"] == "verbose_json"  # one call only


def test_another_language_is_transcribed_again_in_the_users_languages_and_the_surest_kept(whisper):
    from app.services import voice

    fake = whisper({None: verbose("بگو به حسام دیر میام", "persian"),  # an Arabic dialect taken for Persian
                    "ar": verbose("قل لحسام إني سأتأخر", "arabic", logprob=-0.2),
                    "en": verbose("Tell Hesam I'm late", "english", logprob=-1.4),
                    "fr": verbose("Dis à Hesam", "french", logprob=-1.9)})
    heard = voice.transcribe_request(b"RIFF", "voice.wav")
    assert heard == voice.Heard("قل لحسام إني سأتأخر", "ar")
    assert sorted(c.get("language") or "" for c in fake.calls) == ["", "ar", "en", "fr"]


def test_silence_is_not_retried_and_failed_retries_fall_back(whisper, monkeypatch):
    from app.services import voice

    fake = whisper({None: verbose("", "persian")})
    assert voice.transcribe_request(b"RIFF") == voice.Heard("", "fa") and len(fake.calls) == 1

    class Broken(FakeWhisper):
        def _create(self, **kw):
            if kw.get("language"):
                raise RuntimeError("timeout")
            return verbose("Hola", "spanish")
    broken = Broken({})
    monkeypatch.setattr(voice, "_client", lambda: broken)
    assert voice.transcribe_request(b"RIFF") == voice.Heard("Hola", "es")  # nothing better: what was heard


def test_one_language_is_forced_and_empty_means_any(whisper, monkeypatch):
    from app.config import get_settings
    from app.services import voice

    monkeypatch.setattr(get_settings(), "voice_languages", "ar")
    fake = whisper({"ar": SimpleNamespace(text="مرحبا")})
    assert voice.transcribe_request(b"RIFF") == voice.Heard("مرحبا", "ar") and fake.calls[0]["language"] == "ar"
    monkeypatch.setattr(get_settings(), "voice_languages", "")
    monkeypatch.setattr(voice, "transcribe", lambda audio, filename="voice.ogg": "Hallo")
    assert voice.transcribe_request(b"RIFF") == voice.Heard("Hallo", None)


def test_newer_models_get_the_languages_as_a_list_or_a_hint(whisper, monkeypatch):
    from app.config import get_settings
    from app.services import voice

    fake = whisper({None: SimpleNamespace(text="Bonjour")})
    monkeypatch.setattr(get_settings(), "openai_transcribe_model", "gpt-transcribe")
    voice.transcribe_request(b"RIFF")
    assert fake.calls[-1]["extra_body"] == {"languages": ["ar", "en", "fr"]}
    monkeypatch.setattr(get_settings(), "openai_transcribe_model", "gpt-4o-mini-transcribe")
    voice.transcribe_request(b"RIFF")
    assert "Arabic or English or French" in fake.calls[-1]["prompt"]


def test_voice_languages_setting_is_parsed():
    from app.config import Settings

    assert Settings(voice_languages=" AR, en ;fr,xx1,en").voice_language_codes() == ["ar", "en", "fr"]
    assert Settings(voice_languages="").voice_language_codes() == []
