# Step 1: Setup (about 15 minutes, once)

You will run the backend in Docker on your laptop and open the app in Chrome. In step 2 the assistant gets
access to your Telegram account, so it can read, send and manage your chats when you ask.

Commands below are for Windows PowerShell. On Mac/Linux use `cp` instead of `copy`.

## 1.1 Install the tools

1. **Docker Desktop**: https://www.docker.com/products/docker-desktop/ . Install, start it, wait until it says
   "Engine running".
2. **Flutter** (for the app): https://docs.flutter.dev/get-started/install/windows/web . Follow the "web" path;
   it needs Google Chrome. Check with `flutter doctor` (the Chrome line must be green; Android and Visual Studio
   lines can stay red).

## 1.2 Start the backend

1. Unzip `surgical-ai-assistant-v5.zip`, open PowerShell in the unzipped folder.
2. Create the settings file:
   ```
   copy backend\.env.example backend\.env
   ```
3. Start everything:
   ```
   docker compose up -d --build
   ```
   The first build takes a few minutes.
4. Open http://localhost:8000/health in the browser. You should see `"status":"ok"`.

## 1.3 Add the ChatGPT key (required)

The assistant is a ChatGPT agent: without the key it cannot answer (the app says so). The key also enables
voice notes and transcription of voice replies.

1. https://platform.openai.com/api-keys > **Create new secret key** > copy it (starts with `sk-`).
   The API is billed separately from a ChatGPT subscription: add credit under **Settings > Billing**.
2. Open `backend\.env` in Notepad and paste it after `OPENAI_API_KEY=`. Save.
3. Apply and check:
   ```
   docker compose up -d
   docker compose exec backend python -m app.cli check
   ```
   Look for `OK  gpt-4o-mini replied 'ready'` and `OK  voice notes on`. (The Telegram line says `!!` until step 2.)

## 1.4 Start the app

In a second PowerShell window:
```
cd mobile
flutter create . --platforms=web,android,ios
flutter pub get
flutter run -d chrome
```
Chrome opens the app. It connects by itself to the cloud backend built into the app (`mobile/lib/config.dart`).
To use the backend on your laptop instead: menu > **Change backend**, address `http://localhost:8000`, access code
empty (unless you set `ACCESS_CODE` in `backend\.env`), **Connect**.

You should see one screen: the conversation with the assistant. Try "Remember that my dentist is on Tuesday at 3"
and then "When is my dentist?": it saves the note and finds it again. Telegram questions work after step 2.

If the app shows a red error screen or does not build, copy the first error lines and send them to me.

## Next

Connect your Telegram account, in the app itself (phone number and login code): [2 Telegram](2_TELEGRAM.md).

## Useful commands

| What | Command |
|---|---|
| Apply changes to `backend\.env` | `docker compose up -d` |
| See the backend log (live) | `docker compose logs -f backend` |
| Test the key and the Telegram connection | `docker compose exec backend python -m app.cli check` |
| Re-read your Telegram contacts | in the app: menu > **Refresh Telegram contacts** |
| Start over (clears everyone's conversations, contacts and saved notes; logins stay) | `docker compose exec backend python -m app.cli reset`, then `docker compose restart backend` |
| Stop everything | `docker compose down` |
