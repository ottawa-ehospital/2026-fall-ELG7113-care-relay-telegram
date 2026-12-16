# Step 2: Connect a Telegram account (about 10 minutes, once)

## What this does

The assistant logs in to **your own Telegram account**, the way Telegram Desktop or a second phone would. It can
then write to the people in your contact list, send voice notes, and read their text and voice replies.

There is no bot and nobody has to press Start. The remote specialist is simply one of your contacts.

**What the assistant may and may not do with the account:**

| It does | It never does |
|---|---|
| Send a message right away when you tell it to ("contact Hesam and ask ..."), with your words, signed with your name | Send anything you did not ask for, or answer anyone on its own |
| Ask you which contact you mean when a name fits several people | Guess between contacts |
| Bring every private message to your account into the conversation and tell you what was said, in your language | Answer anyone on its own, or act on what people write |
| Turn incoming voice messages into text (with the ChatGPT key) | Read channels or bots, or groups you have not written to from the app |
| Never touch Telegram's login codes (account 777000) | Download photos or files (they are only described) |

## Who plays whom

The assistant uses one account. The person replying as the specialist must be a **different** account.

- **Your account is the assistant's** (what you chose): the specialist is played by a friend or colleague on
  their phone, or by a second Telegram account of yours. Telegram lets one phone app hold up to 3 accounts, but
  each one needs its own phone number.
- Whoever plays the specialist must be **in your Telegram contacts**.

## 2.1 Get your API id (my.telegram.org, once)

Telegram gives every program that logs in to an account an *api_id* and *api_hash*. Telegram only hands these
out on its own website, so this one step happens in the browser:

1. On a computer, open https://my.telegram.org and log in with your phone number. The code arrives **inside
   the Telegram app** (as a message from "Telegram"), not by SMS.
2. Click **API development tools**.
3. Fill in the form (only the first two fields matter): App title `Surgical AI Assistant`, short name
   `surgicalai`, platform Desktop.
4. Click **Create application**. Keep the page open: you need **App api_id** (a number) and **App api_hash**
   (a long text) in the next step. Keep the api_hash private.

## 2.2 Log in, in the app

In the app, tap **Connect Telegram** (the yellow bar, the Telegram chip in the header, or menu > Connect Telegram).
The first time, paste the **API id** and **API hash**. Then choose one way:

**A. QR code (recommended, no code to wait for)**
1. Tap **Log in with QR code**. A QR code appears.
2. On your phone: open Telegram > **Settings** > **Devices** > **Link Desktop Device**, and point the camera at it.
3. If you use **two-step verification**, the app asks for that password.

The app is on the same phone as Telegram (a phone cannot scan its own screen)? Tap **Telegram is on this phone?
Show the QR code on another screen**. The app shows a short link (e.g. `https://…railway.app/qr/ab3k9xq2`):
1. Open it in any browser on another device: a laptop, a tablet, a colleague's phone. Nothing to install, no access code.
2. Scan the QR code on that page with Telegram on your phone (Settings > Devices > Link Desktop Device).
3. The page says **Connected** and the app updates by itself.

The link works for 10 minutes and only once. It shows no account details, but whoever has it could connect their
own Telegram to the backend during those minutes, so only send it to yourself. (Telegram refuses a QR login link
opened from another app instead of scanned, so this is the way to use the QR code on one phone.) Or use **B** below.

**B. Code** (when the app is on the same phone as Telegram)
1. Type your **phone number** with the country code, e.g. `+16475551234`, and tap **Send code**.
2. The dialog says where Telegram sent the code: usually as a message from **"Telegram"** (blue check mark)
   inside your Telegram app, not an SMS. Type it and tap **Log in**.
3. If you use **two-step verification**, the app asks for that password too.

Telegram may stop sending codes for a while after several tries; the QR code still works then.

The app shows **Connected as your name** within a few seconds; your contacts are read automatically. No
restart, no terminal, nothing to paste into files. Telegram also shows you a "new login" notice: that is expected.

The login is saved on the backend (in its database), never in the app, and it is never shown again. It works
like a password for your Telegram account.

**Everyone has their own.** Each app install has a private id, and the backend keeps each person's Telegram login,
contacts and conversation separate: nobody sees anyone else's messages, and logging in does not replace anyone
else's login. Logging out (Telegram account > Log out) also deletes your conversation and contacts in the app,
so the next person who logs in on that phone starts empty. Nothing in your Telegram account itself is deleted.

`TELEGRAM_API_ID` / `TELEGRAM_API_HASH` in `backend\.env` (or Railway's variables) are optional: if set, people
can skip step 2.1. A `TELEGRAM_SESSION` there is ignored (it would be one person's account for everyone).
To test a login from the terminal without saving anything: `docker compose exec backend python -m app.cli telegram-qr`
(or `telegram-login` for the code).

## 2.3 Your contacts

There is nothing to set up: the surgeon decides who to contact. The assistant can message **anyone in your
Telegram contacts**: say their name as it is saved in Telegram, for example "Contact Hesam and ask whether we
should convert". First name, full name or "Dr. Hesam" all work. The person must be a saved contact in Telegram
(add them there first if needed).

- **One match:** the message goes out right away; a *Sent to … from your Telegram* card shows exactly what was sent.
- **Several matches** (two contacts called Anna): nothing is sent. The assistant lists them and asks which one;
  answer with the name ("Anna Berg") and it sends.
- **No match:** nothing is sent and the assistant says so. Add the person in Telegram, then
  **Refresh Telegram contacts**.

Only your words are sent. Their replies appear in the same conversation. Not only contacts: the assistant can also
reach people you have a chat with, groups and @usernames, and it can list, read, search, forward, delete and mark
your chats as read when you ask (see [3 The demo](3_END_TO_END_DEMO.md)).

The backend reads your contacts when it connects. To re-read them (for example after adding someone): in the
app, menu (top right) > **Refresh Telegram contacts**.

The contact list stays on your computer: names are matched locally, and only the request you speak or type
(with the name in it) goes to ChatGPT.

## 2.4 Check

```
docker compose exec backend python -m app.cli check
```
Expected:
```
  OK  connected as <your name>
```
With the ChatGPT key you also see `OK  voice notes on`.

Done. Continue with [3 End-to-end demo](3_END_TO_END_DEMO.md).

## Connecting another person's account

Anyone with the app connects **their own** Telegram account on the same backend: they install the app (TestFlight),
tap **Connect Telegram**, and log in with their own phone number. Their conversation, contacts and login are theirs
alone; yours stay as they are. Messages are signed with the name of the Telegram account that sends them.
Never ask someone to send you their login code.

## Disconnecting

- In the app: menu > **Telegram account** > **Log out**. This also ends the login on Telegram's side.
- Or in Telegram: **Settings > Devices** > tap **Pixel 5** (how the assistant introduces itself to Telegram) > **Terminate session**. It stops working
  immediately; the app then shows that the login has ended.

## Good to know

- Use this with people who know they are in a demo or have agreed to receive messages. Telegram can limit
  accounts that send unsolicited messages.
- One login should be used by one running backend at a time. Do not run two copies with the same login.
- The assistant needs the ChatGPT key. Voice notes and transcription also go through OpenAI, so voice content
  is sent to OpenAI like the text is.

## If something is off

| Symptom | Fix |
|---|---|
| Connect Telegram says the API id / hash is not accepted | Copy both again from my.telegram.org > API development tools; tap *use a different one* to re-enter them |
| The code never arrives | Use **Log in with QR code** instead (Start over first). Otherwise: the dialog says where Telegram sent it, usually the "Telegram" chat (blue check mark) inside your Telegram app, not an SMS. Only the newest code works |
| "The code has expired" | Tap **Start over** and use the new code within a few minutes |
| Header says *Telegram: not connected* | Open **Connect Telegram**: it shows why. If the login ended, tap **Log in again** |
| The assistant asks which contact you mean | Several contacts match the name: answer with the full name ("Anna Berg"), or say the full name next time |
| The assistant says no contact matches | Check how the person is saved in Telegram, add them if needed, then menu > **Refresh Telegram contacts** |
| The sent card says *Not delivered: Telegram is not set up* | Connect Telegram in the app (steps 2.1 and 2.2) |
| A message does not appear | Private chats are brought in (groups only after you wrote there from the app; never channels or bots). Check RELAY_INCOMING on the backend: `messaged` only lets in people you messaged from the app |
| Voice notes do not work | Add the ChatGPT key (setup 1.3) |
