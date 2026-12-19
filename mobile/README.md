# Mobile app (Flutter)

Four sections (side rail on wide screens, bottom bar on phones), a header with the patient and which services
are live or simulated, and a bar that follows the 9 demo steps.

| Tab | What it does |
|---|---|
| **Monitor** | 7 simulated devices with status and readings, vital tiles that turn red past limits, 30-minute charts (BP with MAP, heart rate, SpO2, insufflation pressure), Live Data Analysis findings, animated simulated camera with quick observations, demo controls (start event, lower insufflation, reset). |
| **Patient** | Avatar, demographics, allergies, problems, medications, and the medical records (expandable) that the RAG agent searches. |
| **Assistant** | Microphone or text box with the demo examples, and the AI Agent Workflow panel: each agent's status, input and output, skipped steps, shared state, and answers for the surgeon. Earlier runs via the history icon. |
| **Consultation** | Conversation with the specialist through your Telegram account. AI drafts as yellow cards (Approve and send, with an optional voice note; Edit; Reject). Voice replies show their transcript. Searchable picker of your Telegram contacts. Under each reply: how the agents classified every item. Side column: questions routed to you, consultation memory, summary. Menu: refresh Telegram contacts, simulate a reply for rehearsal. |

The app polls the backend once a second, so agent steps and Telegram replies appear without refreshing.

## Run it

See [docs/1_SETUP.md](../docs/1_SETUP.md), section 1.4. Short version:
```
flutter create . --platforms=web,android,ios
flutter pub get
flutter run -d chrome
```

On a phone or emulator instead of Chrome, after `flutter create`:
- Android: copy the permissions and `android:usesCleartextTraffic="true"` from
  `platform_additions/AndroidManifest.additions.xml` into `android/app/src/main/AndroidManifest.xml`.
- iOS: add the keys from `platform_additions/Info.plist.additions` to `ios/Runner/Info.plist`.
- Backend address: `http://10.0.2.2:8000` on the Android emulator, your laptop's Wi-Fi address on a real phone.

## Checked

`dart analyze lib` reports no issues against Flutter stable (Dart 3.13) and the real sources of every package
(fl_chart 1.3, provider, http, speech_to_text, shared_preferences, intl). Every JSON field the app reads
was checked against the running backend during a full 9-step Telegram round trip.
