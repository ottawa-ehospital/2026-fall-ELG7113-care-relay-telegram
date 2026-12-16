# Step 5: Put the app on an iPhone with TestFlight

Goal: the owner of the Apple Developer account (the professor) installs the app on his iPhone through
**TestFlight**, Apple's test-install app. No App Store review is needed for testers on the team.

```
your code -> GitHub (private) -> Codemagic (cloud Mac builds the app) -> App Store Connect -> TestFlight -> his iPhone
```

Why a cloud Mac: iPhone apps can only be built on macOS with Xcode. On Windows, Codemagic does the build for
you (free tier: 500 build minutes a month; one build takes about 15 minutes). If you have a Mac, see the end.

Time: about 1 to 2 hours the first time; later builds are one click.

---

## 0. Before you start: two things that decide whether it works

**A. Your role in the professor's team.** Open https://appstoreconnect.apple.com > **Users and Access** and find
your name. You need **Admin** (best) or **App Manager**:

| Your role | You can |
|---|---|
| Admin | everything below yourself |
| App Manager | everything except creating the API key in step 3: ask the professor to create it |
| Developer | not enough: ask the professor to change your role to App Manager (Users and Access > your name) |

**B. The backend must be in the cloud first.** The app on his iPhone cannot reach your laptop. Do
[4 Cloud backend](4_CLOUD_RAILWAY.md) first: you get an https address and an access code. Both are built into the app in
`mobile/lib/config.dart` (step 5.6), so the app connects by itself and asks nothing.

---

## 1. Register the app's id (developer.apple.com)

1. https://developer.apple.com/account > **Certificates, IDs & Profiles** > **Identifiers** > **+**.
2. **App IDs** > Continue > **App** > Continue.
3. Description: `Surgical AI Assistant`. Bundle ID: **Explicit**, `com.leprechaun.surgicalassistant`
   (this must match the app; it is set in `mobile/ios`). No capabilities needed. **Continue** > **Register**.

If Apple says the id is taken, pick another (e.g. `com.<yourname>.surgicalassistant`) and tell me: it must be
changed in the app and in `codemagic.yaml` too.

## 2. Create the app in App Store Connect

1. https://appstoreconnect.apple.com > **Apps** > **+** > **New App**.
2. Platform **iOS**, Name `Surgical AI Assistant` (must be unique on the App Store; add a word if taken),
   Primary language English, Bundle ID: pick `com.leprechaun.surgicalassistant`, SKU `surgical-ai-assistant`,
   User access: Full Access. **Create**.

## 3. Create an App Store Connect API key (lets Codemagic upload)

Admin only (otherwise the professor does this and sends you the three items below, the .p8 file privately):

1. App Store Connect > **Users and Access** > **Integrations** tab > **App Store Connect API** > **Team Keys** > **+**.
2. Name `Codemagic`, Access **App Manager** > **Generate**.
3. Note the **Issuer ID** (top of the page) and the **Key ID**; click **Download** to get the `.p8` file.
   It can be downloaded **only once**: keep it safe, never put it on GitHub.

## 4. Put the code on GitHub (private)

1. Make a free account at https://github.com, then **New repository**: name `surgical-ai-assistant`,
   **Private**, no README. Create.
2. In PowerShell, in the project folder (the one with `docker-compose.yml`):
   ```
   git init
   git add .
   git status
   ```
   Check that `backend/.env` is **not** in the list (the `.gitignore` keeps it out: it holds your OpenAI key and
   Telegram login). Then:
   ```
   git commit -m "Surgical AI Assistant"
   git branch -M main
   git remote add origin https://github.com/<your-user>/surgical-ai-assistant.git
   git push -u origin main
   ```

## 5. Set up Codemagic

1. https://codemagic.io > **Sign up with GitHub** > allow access to the `surgical-ai-assistant` repository.
2. **Add application** > GitHub > `surgical-ai-assistant` > project type **Flutter App (via codemagic.yaml)**.
3. **Team settings** (or your personal account settings) > **Integrations** > **Developer Portal** > **Connect**:
   - Name: any, e.g. `HesamAppKeyName`. It must be the same as `app_store_connect:` in `codemagic.yaml`
     (change one or the other), otherwise the build stops with "integration ... does not exist".
   - Issuer ID, Key ID, and the `.p8` file from step 3. Save.
4. Signing certificate: **codemagic.yaml settings** > **Code signing identities** > **iOS certificates** >
   **Generate certificate** > type **Apple Distribution**, your API key > give it a reference
   name > Generate. (Codemagic keeps the private key; download the .p12 too and keep it safe.)
5. Provisioning profile:
   - On developer.apple.com > **Profiles** > **+** > **App Store Connect** (under Distribution) > Continue >
     App ID `com.leprechaun.surgicalassistant` > the certificate from step 5.4 > name `Surgical AI Assistant
     App Store` > Generate.
   - Back in Codemagic > **Code signing identities** > **iOS provisioning profiles** > **Fetch profiles** >
     select it > give it a reference name > Save.

6. Backend address and access code: they are built into the app in `mobile/lib/config.dart` (`kBackendUrl`,
   `kAccessCode`). The access code there must be exactly the `ACCESS_CODE` variable on Railway. To change either,
   edit that file, push and build again. No Codemagic variables are needed.

## 6. Build and upload

Codemagic > the app > **Start new build** > branch `main`, workflow **iOS to TestFlight** > **Start**.

About 15 minutes later the build is green and uploaded. App Store Connect then processes it for another 5 to 30
minutes (you get an email "has completed processing").

If the build fails, open the red step, copy the last 30 lines of its log, and send them to me.

## 7. Check the cloud backend

Open `<your Railway address>/health` on your phone: it should show `"status":"ok","access_code_required":true`.
Telegram must be connected on the cloud backend ([4 Cloud backend](4_CLOUD_RAILWAY.md), step 7). Your laptop can be off.

## 8. Invite the professor in TestFlight

1. App Store Connect > **Apps** > Surgical AI Assistant > **TestFlight** tab.
2. The build appears under iOS builds. If it says *Missing Compliance*, click it and answer **None of the
   algorithms mentioned above** (the app already declares this, so usually nothing is asked).
3. Left side: **Internal Testing** > **+** > group name `Team` > Create. **Testers** > **+** > tick the
   professor (as account holder he is a team member) > Add. Turn on automatic distribution so new builds reach him.

Internal testers get builds right away, without Apple review. (Someone outside the team would be an
*External* tester, which needs a short Apple review of the first build.)

## 9. On the professor's iPhone

1. Install **TestFlight** from the App Store.
2. Open the invitation email from TestFlight > **View in TestFlight** > **Accept** > **Install**.
   (Or open TestFlight: the app is listed under his Apple ID.)
3. Open **Surgical AI Assistant**. It connects by itself (address and access code are built in).
4. The first time the microphone is used, iOS asks for permission: allow it.

He connects **his own** Telegram account in the app (**Connect Telegram**); messages he asks the assistant to send
go out from his account. His conversation and login are his alone: you do not see them and he does not see yours.

A TestFlight build works for 90 days. For a new version: change the code, `git push`, start a new build in
Codemagic; it reaches him automatically.

---

## With a Mac instead of Codemagic

1. Copy the project to the Mac, install Xcode and Flutter.
2. `cd mobile && flutter pub get && open ios/Runner.xcworkspace`.
3. In Xcode: Runner > **Signing & Capabilities** > tick **Automatically manage signing**, Team: the professor's
   team (sign in with your Apple ID under Xcode > Settings > Accounts).
4. Do steps 1 and 2 above, then build with your backend address built in:
   `flutter build ipa --release` (address and access code come from `mobile/lib/config.dart`)
5. Upload `build/ios/ipa/*.ipa` with Apple's **Transporter** app (Mac App Store), or Xcode > Window > Organizer >
   Distribute App > App Store Connect > Upload.
6. Continue with steps 7 to 9.
