# SmartPrompter

An iOS app that records you on video while an LLM-backed teleprompter listens and prompts you. Tell it what the video is about, hit record, and it shows what to say next and how you're doing.

See [docs/DESIGN.md](docs/DESIGN.md) for the experience, architecture and technology choices.

## Layout

- `core/` — `SmartPrompterCore` Swift package: models, outline planning, coach prompts, LLM client. Runs on macOS for tests.
- `ios/` — the app: capture, on-device transcription, session logic, SwiftUI screens.

## Build and run

Needs Xcode 27 and an iPhone on iOS 27 (the camera and live transcription need a real device).

```bash
cd ios && xcodegen generate && open SmartPrompter.xcodeproj
```

Select your iPhone and run. In the app, open Settings and add an API key for Anthropic, OpenRouter, OpenAI or Gemini. Without a key the app still records and transcribes, with a basic outline you advance by tapping the prompter.

## Test the core

```bash
cd core && swift test
```
