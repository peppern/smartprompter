# SmartPrompter

An iOS app that records you on video while an LLM-backed teleprompter listens and prompts you. Tell it what the video is about, hit record, and it shows what to say next and how you're doing.

See [docs/DESIGN.md](docs/DESIGN.md) for the experience, architecture and technology choices.

## Layout

- `server/` — Node server that holds the provider keys and the coach's prompts. The app calls it to plan the outline, for live coaching, and for the edit plan (cuts, captions, title, description) that turns a take into a finished video. In review you can tap passages of the transcript to cut or restore them, and you can run a take hands-free by saying "start recording", "stop recording" and "redo that".
- `core/` — `SmartPrompterCore` Swift package: models, the server client, delivery metrics. Runs on macOS for tests.
- `ios/` — the app: capture, on-device transcription, session logic, SwiftUI screens.

## Build and run

Needs Xcode 27 and an iPhone on iOS 27 (the camera and live transcription need a real device).

Create `.env` in the repo root (it is git-ignored):

```
OPENAI_KEY=...            # used only by the server
SP_TOKEN=...              # shared secret between app and server, e.g. `openssl rand -hex 24`
SP_SERVER_URL=http://your-mac:8788   # how the phone reaches the server
```

Start the server (Node 22.18+):

```bash
cd server && npm start
```

Generate the project with the server address and token baked in, then run it on your iPhone:

```bash
cd ios && set -a && . ../.env && set +a && xcodegen generate && open SmartPrompter.xcodeproj
```

Both values can be changed in the app's Settings. Without a reachable server the app still records and transcribes, with a basic outline you advance by tapping the prompter.

The app allows plain HTTP only to local-network addresses and `*.ts.net` (Tailscale). Anything else needs HTTPS.

## Tests

```bash
cd core && swift test
```

```bash
cd server && npm test
```
