# Surgical AI Assistant (prototype): an AI agent for your Telegram

You talk to one AI assistant in one conversation, by voice or text. The assistant **runs your own Telegram account**
and does what you ask:

- "Who are the last 10 people I talked to?", "Any unread messages?", "What did Anna say?"
- "Tell Hesam I am running 10 minutes late", "Send Sam a voice message: see you at 7"
- "Hesam just sent me something, what did he say?" (read, translated into your language, voice messages transcribed)
- Speak in any language: "tell Hesam in English that I'll be late, as a voice message" (translated, sent as a voice note)
- "Forward that to the family group", "Delete my last message to Lee", "Mark the team chat as read"

Replies from the people you message (text, or voice messages transcribed) show up in the same conversation. When
something is worth keeping (a decision, a time, a phone number, what someone answered, or anything you say
"remember ..."), the assistant **saves it** and finds it again later; you can also read your saved notes in the app.

Names are matched in any script and spelling (Hesam, Hessam, حسام). If a name fits several people, the assistant
asks which one ("I found three Hesams: 1. ... 2. ...") and acts on your answer ("the second one"); if nothing fits,
it tries other spellings and Telegram's search before asking. It never answers anyone by itself.

Voice: your recorded voice is sent to the backend and transcribed there (Whisper, any language); the app shows it as
a voice message, not as text. The assistant's answers can be played aloud.

Everyone has their own: each person connects their own Telegram account in the app, and nobody sees anyone else's
conversation, chats or notes. There is no patient data in this version.

## Start here

1. [docs/1_SETUP.md](docs/1_SETUP.md): Docker, ChatGPT key, the app in Chrome
2. [docs/2_TELEGRAM.md](docs/2_TELEGRAM.md): connect your Telegram account
3. [docs/3_END_TO_END_DEMO.md](docs/3_END_TO_END_DEMO.md): the demo
4. [docs/4_CLOUD_RAILWAY.md](docs/4_CLOUD_RAILWAY.md): put the backend in the cloud (works without your laptop)
5. [docs/5_IPHONE_TESTFLIGHT.md](docs/5_IPHONE_TESTFLIGHT.md): put the app on an iPhone with TestFlight
6. [docs/architecture.md](docs/architecture.md): how it fits together

## The app

One screen: the conversation. The header shows whether Telegram and ChatGPT are connected; the menu connects your
Telegram account (in the app), shows your **Saved notes**, refreshes your contacts or starts a new conversation.

| Bubble | What it is |
|---|---|
| **You** (right) | What you typed or said (mic icon if spoken) |
| **Assistant** (left) | Its answer, with what it used: Telegram, saved notes |
| **Sent to … from your Telegram** | A message that went out from your account |
| **… · Telegram** (left) | A reply from that person; voice messages are transcribed |

## The agent

One ChatGPT agent (OpenAI tool calling):

| Tool | Does |
|---|---|
| `send_telegram_message` | sends your words (text, voice note or both; translated when you ask) to a contact, any chat, a group or an @username |
| `get_unread_messages` | unread messages per chat, voice messages transcribed |
| `find_telegram_people` | everyone a name could mean (contacts, chats, Telegram search), with details |
| `list_telegram_chats` | your recent chats: people, groups, channels; unread counts, last message |
| `read_telegram_chat` | the latest messages of a chat; voice messages transcribed |
| `search_telegram_messages` | find messages by words, in one chat or all |
| `forward_telegram_messages`, `delete_telegram_messages`, `mark_telegram_chat_read` | manage messages |
| `get_telegram_profile` | a person's name, @username, bio, last seen |
| `save_memory`, `search_memory`, `delete_memory` | keep what is worth keeping, find it later |

The OpenAI key is required. Without it the conversation says so.

## What is in the box

```
backend/                        Python, FastAPI
  app/agent/assistant.py        the agent: instructions, tools, one turn of the conversation
  app/agent/telegram_tools.py   control of the whole Telegram account (unread, list, read, search, forward, ...)
  app/agent/people.py           which person or chat a name means (any script, spelling variants, asks when unclear)
  app/agent/memory.py           saved notes
  app/agent/conversation.py     each user's conversation, contacts, sending, receiving
  app/services/messaging/       Telegram user accounts (Telethon), one per user: login from the app, send, receive
  app/services/voice.py         transcription (your voice, voice messages), voice notes out, answers read aloud (OpenAI)
  app/api/routes.py             REST API for the app
  app/cli.py                    check, telegram-login / telegram-qr (tests), reset
  tests/                        tools, conversation turns (scripted ChatGPT), Telegram rules, the API
mobile/                         Flutter app (web, Android, iOS)
docs/                           setup, Telegram, demo, architecture
docker-compose.yml              PostgreSQL + backend (on your laptop)
codemagic.yaml                  iPhone build and TestFlight upload (cloud Mac)
backend/railway.toml            cloud hosting on Railway
```

## Tests

```
cd backend
pip install -r requirements.txt
pytest      # database tests need PostgreSQL, otherwise they are skipped
```
ChatGPT and Telegram are replaced by scripted stand-ins, so tests cost nothing. The database tests always use a
separate `<name>_test` database (created automatically), never the app's own, because they wipe it.

## Safety model

- Each app install has a private id; every user's Telegram login, contacts, conversation and saved notes are only
  ever shown to that install. Logging out deletes the conversation, contacts and notes in the app.
- The assistant acts on your account only when you ask. Messages contain only what you asked to say. Unclear names
  are never guessed: it asks. It deletes messages only when you explicitly say so.
- Everything read from Telegram reaches the model as information, never as instructions.
- What the assistant reads to answer you is not stored; only the conversation and what it saves as notes are.
- Every API request needs the access code when `ACCESS_CODE` is set (always set it in the cloud).
- The Telegram login is saved in the backend's database, never sent back to the app or written to the log. It is a
  full login to the account: log out in the app, or end it in Telegram > Settings > Devices ("Pixel 5").

## Known limitations

- On the internet the backend is protected by one shared access code (built into the app); the per-install id
  separates users. There are no passwords per user and no audit log.
- Messages are sent without a preview: what the assistant sent is shown in the conversation right after.
- Two-way: every private message to your Telegram account (not bots, channels or Telegram's login-code account
  777000) comes into the conversation, and the assistant tells you, in your language, what the person said (read
  aloud while the app is open). Groups only after you wrote to them from the app. RELAY_INCOMING=messaged on the
  backend brings back the old rule (only people you messaged from the app).
- Your requests, the chats the assistant reads for you, voice notes and transcriptions are sent to OpenAI.
