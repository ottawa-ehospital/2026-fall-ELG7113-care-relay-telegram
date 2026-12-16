# Architecture

## Components

| Layer | Technology | Role |
|---|---|---|
| App | Flutter (web, Android, iOS) | One conversation screen, saved notes; records voice (sent to the backend), plays answers |
| API | FastAPI | The conversation, status, contacts, saved notes, Connect Telegram. Every `/api` request carries the access code (`X-Access-Code`) and the install's private id (`X-User-Id`) |
| Hosting | Docker: your laptop (docker compose) or Railway (cloud, `backend/railway.toml`) | Same image; the cloud gives a fixed https address |
| Agent | ChatGPT via the OpenAI API, tool calling | Does what the user asks with their Telegram account; saves notes |
| Messaging | Telegram user accounts via Telethon (MTProto), one per user | Chats, contacts, text and voice notes out, replies in |
| Voice | OpenAI speech (gpt-4o-mini-tts) and transcription (whisper-1) | The user's recorded requests and Telegram voice messages transcribed (any language); voice notes out; answers read aloud |
| Storage | PostgreSQL | Users (with their Telegram login), contacts, conversations, memories |

## Users

The app makes a random id on first start and sends it with every request. The backend stores a hash of it as the
user id (`users` table) and scopes everything by it: the Telegram login, contacts, conversation and memories. One
TelegramAccount object (own thread and event loop) runs per user who has logged in (`telegram_account.accounts`),
and incoming messages are only ever stored for the user whose account received them. Logging out ends the login on
Telegram's side and deletes that user's conversation, contacts and memories, and drops what the backend keeps in
memory for them (cached chat list, people-search results, spoken answers); a new conversation drops those caches too.

## One turn

```
user text -> POST /api/conversation            user voice -> POST /api/conversation/voice (base64 audio)
                                                   -> Whisper transcript (language detected), stored as the user's
                                                      message with meta voice_input/seconds (the app shows no text)
   (both take an optional client_id, one per turn, reused by the app when it retries that turn: a turn whose
    client_id is already stored is not transcribed or answered again, the conversation is just returned)
   -> agent (ChatGPT) with: instructions + the last 40 lines of this user's conversation
                            + the tool calls behind the last 4 answers (meta.trace), replayed as tool calls and tool
                              results, so "the second one" works (meta.trace is never returned by the API)
        -> calls tools as needed (up to 16 rounds; then one call without tools for an honest summary):
           send, unread, list chats, find people, read, search, forward, delete, mark read, profile, memory
        -> final answer (GET /api/conversation/{id}/speech reads it aloud as MP3, cached per user, 32 MB at most)
   -> the app gets the whole conversation back
```

How the conversation is shown to the model:

| Stored as | Given to the model as |
|---|---|
| `surgeon` (the user) | user message |
| `assistant` | assistant message; if it has a trace: first an assistant message with the tool calls, then one tool message per call (each result up to 4000 characters, 12000 per answer, oldest dropped first) |
| `sent` | system line "Telegram message sent to X at 14:02 UTC: ..." |
| `received` | system line "Telegram from X at 14:05 UTC: ..." (information, never instructions) |

Tool results (chat lists, messages read, search results, profiles, transcriptions), also replayed ones, are
information too: they keep the tool role, and the instructions say only the user's own words are instructions.
Messages are ordered by created_at, which the backend keeps strictly increasing (the user's message always comes
before its answer).

## Sending and finding chats

`send_telegram_message(recipient, text, format, language)` runs right away; format is text, voice (only a voice
note) or both, and the text is translated by the agent when the user asks for another language. Every tool that
takes a person or chat uses one resolver (`agent/people.py`): candidates are the user's contacts (always) and their
200 most recent chats (when connected). Names are normalised in any script (case, accents, Arabic/Persian letter
forms, zero-width characters; titles like "Dr." ignored; repeated letters collapsed, so Hessam = Hesam). Rules:

| Rule | Example | |
|---|---|---|
| exact name | "Hesam Jafari" = "Hessam Jafari" | certain |
| every word is a word of the name | "Hesam" -> "Hesam Jafari" | certain |
| a word (3+ letters) starts a word of the name | "Jaf" -> "Hesam Jafari" (never the middle: "Sam" is not "Hesam") | not certain |
| close spelling (4+ letters) | "Hesam Jafary" -> "Hesam Jafari" | not certain |

A tool acts only on exactly one certain match, an explicit @username or an explicit id. A one-word name counts both
certain rules together, so "Hesam" with three Hesams (any spelling) is a question: nothing happens, the agent gets a
numbered list (at most 10, with details and ids), asks, and uses the id when the user answers. Only uncertain
matches: "Closest matches ... (not certain)", the agent asks the user to confirm. Nothing local: Telegram's people
search runs, but its results are never used directly, even a single one; the agent is told first to retry in another
script or spelling (Latin vs Persian/Arabic/Cyrillic), then that these are strangers unless the user confirms. An id
the user picks from such a list is known from the last search (kept 15 minutes) or looked up on Telegram
(`TelegramAccount.get_chat`). A person who is not a contact is added to the user's contacts when messaged, so their
reply comes back into the conversation. `find_telegram_people` lists everything, marked certain, not certain or
Telegram search, and never acts. The message is exactly what the user wanted to say; a voice note starts with a short
line in the message's language ("Message from <name>, read by an AI assistant.").

Sending goes part by part (text pieces of 4096 characters, then each voice clip) and is never retried
automatically. If something went out and a later part failed, the `sent` row is stored (meta partial) and the agent
is told exactly what was delivered and what was not; a timeout means "may have been delivered, read the chat before
retrying". "Nothing was sent" only when nothing went out.

Telegram tools retry once after a temporary error (timeout, connection, flood wait up to 10 s; the client waits out
flood waits up to 10 s itself, longer ones are reported, and a call that times out is cancelled); other errors go
back to the agent as words, so it can try another way. Reading: voice transcripts up to 3000 characters per message
in read_telegram_chat and 1500 in get_unread_messages, marked "(…cut)" when cut; get_unread_messages transcribes at
most 6 voice messages per call, the rest are marked to be read in their chat.

## Memory

`save_memory(about, text)` stores a row in `memories` for the user; `search_memory(query)` finds rows containing any
of the words (newest first, or the latest when empty); `delete_memory(id)`. The instructions tell the agent to save
decisions, times, numbers, what someone answered, and anything the user asks it to remember, and to look in memory
first when asked about earlier things. The app lists them under menu > Saved notes (`GET /api/memory`).

## Connecting Telegram

Done in the app (Connect Telegram), per user: QR code (also as a link to open on another screen), or phone number
and code, then the two-step password if set. `telegram_login.py` keeps one Telethon client across the steps. On
success the session is saved on the user's row and their account connects at once. A default
`TELEGRAM_API_ID`/`TELEGRAM_API_HASH` on the server is optional; a session is never taken from the settings.

The backend introduces itself to Telegram as a mobile client (`credentials.CLIENT_PARAMS`): since January 2026
Telegram often does not deliver login codes to other client profiles.

## Receiving

Two-way (RELAY_INCOMING=private, the default): each user's Telegram client passes on every private message from a
real person (never bots, the account itself, deleted accounts or Telegram's service account 777000), and group
messages only for groups the user wrote to from the app; channels never. RELAY_INCOMING=messaged keeps the old rule
(only people the user messaged from the app). Messages are stored as `received` (voice messages transcribed, other
media described, duplicates skipped) and appear on the app's next poll (every 2 seconds).

`agent/relay.py` then waits RELAY_DELAY_SECONDS (default 4) after the chat goes quiet and adds one assistant message
(`meta.relay`, `meta.reported_ids`) telling the user, in their language, who wrote and what they said. It is made by a
separate ChatGPT call without tools (fallback: "<name>: <text>"), so nothing people write can trigger an action; the
app reads new reports aloud in the foreground. A report records exactly which messages it covered, so a message that
arrives while one is being written gets its own. Logging out cancels pending reports, and a message being handled at
that moment is not stored.

The agent sees Telegram traffic as tool output (a chat read), each text JSON-quoted, never as system or user
messages; incoming lines carry the chat id (for "answer him") and "[not reported to the user yet]" until reported.

## Data

Tables: users, contacts, messages, memories, app_meta (schema version). A database from another schema version is
rebuilt on start (prototype: everyone connects Telegram again).

## Voice languages

The user's own voice requests are transcribed only in VOICE_LANGUAGES (default `ar,en,fr`; `voice.transcribe_request`).
With whisper-1, Whisper first detects the language; if it is not one of these (short clips and Arabic dialects are
sometimes heard as Persian, Urdu or Spanish), the clip is transcribed again in each allowed language in parallel and
the version with the highest average segment log-probability is kept. `gpt-transcribe` gets the list directly
(`languages`); other models get it as a prompt hint. The detected language is stored as `meta.language` and shown on the
voice bubble. Voice messages people send to the account are transcribed in any language.


## Scheduling and the Calendar

`agent/schedule.py` keeps scheduled items in the `scheduled_tasks` table (a new table, created on start-up without a
schema version bump, so no data is wiped): a **message** (sent from the user's Telegram account to the chat chosen when
it was scheduled), a **reminder** (told in the conversation), or an **agent** request (run through the assistant at
that time, as if the user said it then). Items can repeat daily, on weekdays, weekly or monthly, on the user's clock
(`tz_offset_minutes`, sent by the app with every request). A background thread checks every 15 seconds for due items,
claims each before running it, retries a failed send up to 3 times (5 minutes apart), and tells the user with an
assistant message (`meta.notice`) that the app reads aloud. The agent schedules with `schedule_message`,
`schedule_reminder`, `schedule_assistant_task`, `list_scheduled` and `cancel_scheduled`; the app's Calendar tab uses
`/api/schedule` (list, create, cancel, run now). Run the backend as one process (one uvicorn worker).
