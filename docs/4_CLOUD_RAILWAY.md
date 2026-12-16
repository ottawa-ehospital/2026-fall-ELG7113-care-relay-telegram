# Step 4: Put the backend in the cloud (Railway)

So the app works from anywhere, for example on the professor's iPhone, without your laptop being on and without a
tunnel. The backend runs on Railway with its own database and a fixed **https** address.

```
iPhone / Chrome app  --https + access code-->  backend on Railway  --+-->  ChatGPT (OpenAI)
                                                                      +-->  your Telegram account
                                                                      +-->  Postgres on Railway
```

Time: about 20 minutes. Cost: Railway's Hobby plan (about $5 a month at the time of writing; see
https://railway.com/pricing). A free plan that sleeps is not enough: while asleep, Telegram replies are missed.

## Before you start

- The code is on GitHub (your private repository). Railway builds from there.
- Your OpenAI key at hand (the one in `backend\.env`).
- Make an **access code**: a long random password the app must send. In PowerShell:
  ```
  -join ((48..57) + (97..122) | Get-Random -Count 32 | ForEach-Object { [char]$_ })
  ```
  Keep it somewhere safe; you give it only to the people who should use the app (the professor).

Why the access code matters: the address will be public on the internet. Without the code, anyone who finds it
could use the assistant with your Telegram account and OpenAI key. With it, every request without the right code
is refused.

## 1. Create the project

1. https://railway.com > **Login** > with GitHub. Choose the Hobby plan when asked.
2. **New Project** > **Deploy from GitHub repo** > allow Railway to see `surgical-ai-assistant` > pick it.
3. Railway creates a service and starts a build. It will fail or wait until the next steps are done: that is fine.

## 2. Point it at the backend folder

Click the service > **Settings**:
- **Root Directory**: `/backend` (the Dockerfile and `railway.toml` are there).
- Leave the rest. `railway.toml` sets the health check and makes sure only one copy runs (one Telegram login must
  not be used by two running backends at the same time).

## 3. Add the database

In the project: **+ Create** (or **New**) > **Database** > **PostgreSQL**. Railway starts it next to the backend.

## 4. Settings (variables)

Click the backend service > **Variables** > add:

| Name | Value |
|---|---|
| `DATABASE_URL` | `${{Postgres.DATABASE_URL}}` (type it like this; Railway fills in the database address) |
| `OPENAI_API_KEY` | your key (`sk-...`) |
| `ACCESS_CODE` | the access code you made |
| `REQUESTING_SURGEON` | the surgeon's name, e.g. `Dr. Sara Lind` (signs the Telegram messages) |
| `TELEGRAM_API_ID`, `TELEGRAM_API_HASH` | optional: your values from my.telegram.org. Then nobody using the app has to enter them; they only log in (QR code or code) |

Nothing for Telegram here: you log in from the app in step 7, and the login is saved in this database.
**Deploy** (or Railway redeploys by itself after the variables change).

## 5. Give it an address

Service > **Settings** > **Networking** > **Generate Domain**. You get something like
`https://surgical-ai-assistant-production.up.railway.app`. If Railway asks for a port, leave the one it detected
(the backend listens on the port Railway gives it).

## 6. Check

Open `<your address>/health` in the browser. Expected:
```
{"status":"ok","access_code_required":true}
```
If `access_code_required` is `false`, the `ACCESS_CODE` variable is missing: add it before going further.
If the page does not load, open the service > **Deployments** > the latest > **View logs**, and send me the last lines.

## 7. Connect the app and Telegram

1. Start the app on your laptop (`flutter run -d chrome` in `mobile`). If it opens the conversation directly, use
   menu > **Change backend**.
2. Backend address: your Railway address. Access code: yours. **Connect**.
3. Tap **Connect Telegram** > **Log in with QR code** and scan it with Telegram on your phone (or log in with a
   code): see [2 Telegram](2_TELEGRAM.md), step 2.2. Everyone connects their own account; each person only sees their own conversation.
   Telegram shows a "new login" notice, possibly with the location of Railway's data centre: that is expected.
4. Ask "Who are the last 5 people I talked to?" to check ChatGPT and Telegram work.

Your laptop backend can keep running for local work; it is a separate login and database. Only the cloud one is
used by the phone.

## 8. Next: the iPhone

The Railway address and the access code are built into the app in `mobile/lib/config.dart`, so the iPhone app
connects by itself: see [5 iPhone with TestFlight](5_IPHONE_TESTFLIGHT.md). `ACCESS_CODE` on Railway must be the
same as `kAccessCode` there.

## Useful to know

| What | How |
|---|---|
| Update the backend | `git push`: Railway rebuilds and redeploys by itself |
| See the backend log | Service > Deployments > latest > View logs |
| Start over (clears everyone's conversations, contacts and notes; logins stay) | Service > the **⋮** menu > open a shell (or the Railway CLI: `railway run`), then `python -m app.cli reset` |
| Change the access code | Variables > `ACCESS_CODE`, and the same in `mobile/lib/config.dart`; then push and build the app again |
| Stop paying | Project > Settings > Delete project (log out of Telegram in the app first) |
