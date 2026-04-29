# Booking Agent — PoC

On-device LLM proof-of-concept for a booking agent. Validates whether a 7B-class model on iPhone 15 Pro is fast and accurate enough for the three core agent subtasks (intent parsing, message composition, reply classification) in Russian.

## What this PoC measures

For each of three tasks:

- **TTFT** — time to first token (responsiveness)
- **Total time** — full generation time
- **Chars/sec** — sustained throughput
- **Output text** — for manual quality assessment

Tasks:

1. `parseIntent` — Russian booking request → JSON with venue/date/time/party_size/district
2. `composeMessage` — booking parameters → polite WhatsApp-style message in Russian
3. `classifyReply` — establishment reply → one of `confirmed | declined | needs_info | ambiguous`

## What this PoC does NOT do

No real Telegram/WhatsApp/2GIS integration, no UI polish, no booking state machine, no Android testing. The single question this answers: *does the on-device model work fast and well enough on iPhone 15 Pro to justify building the rest?*

## Stack

- **Flutter 3.41.8** (Dart 3.10.7+)
- **llamadart 0.6.10** — llama.cpp via Flutter, Metal GPU on iOS, GGUF models
- Native lib is fetched automatically on first build via Dart `native_assets` hook (no CocoaPods entry for llamadart)

## Requirements

- iPhone 15 Pro (or newer Apple Silicon device with 8 GB+ RAM)
- macOS with **Xcode 26.1+ and the matching iOS Simulator runtime installed**
  (Xcode → Settings → Components → install iOS 26.1)
- Apple Developer account (free Personal Team is fine for dev)

## Model file

Download a Qwen 2.5 7B Instruct GGUF (Q4_K_M quantization, ~4.4 GB) from Hugging Face. Recommended:

- `Qwen/Qwen2.5-7B-Instruct-GGUF` → `qwen2.5-7b-instruct-q4_k_m.gguf`

Save it somewhere accessible from your iPhone — e.g. AirDrop or iCloud Drive into the Files app.

For weaker devices or fallback comparison, also try:

- `Qwen/Qwen2.5-3B-Instruct-GGUF` (~2 GB)

## First run on iPhone

```bash
# 1. Install Dart deps
flutter pub get

# 2. Build & run on connected iPhone (USB, with Developer Mode on)
flutter run --release
```

Use `--release` because debug-mode Dart is much slower. The first build downloads the llamadart native lib (~50–200 MB) — subsequent builds are instant.

If you hit a code-signing prompt, open `ios/Runner.xcworkspace` in Xcode, select the **Runner** target → **Signing & Capabilities** → set your Team. Build once from Xcode to provision the device, then `flutter run --release` after.

## Using the app

1. Tap **«Выбрать GGUF»**, pick the downloaded `.gguf` file in the Files picker.
2. Wait for the status indicator to turn green (model load takes 5–30 s — the first time it may copy the file into the app sandbox).
3. Press a sample button to load a typical input, then tap **1. Parse / 2. Compose / 3. Classify**.
4. Read metrics + output. Run each task several times — first run includes warmup, subsequent runs are faster.

## Go / no-go thresholds for v1

| Metric | Acceptable | Stretch |
|---|---|---|
| TTFT | < 1500 ms | < 800 ms |
| chars/sec | > 30 | > 60 |
| Russian output quality | mostly fluent | natural |
| `parseIntent` JSON validity (10 runs) | 9/10 | 10/10 |
| `classifyReply` correctness (10 runs) | 9/10 | 10/10 |

If we hit "Acceptable" across the board on iPhone 15 Pro with the 7B model, the architecture is viable and we move on to v1.

If 7B is too slow or RAM-tight, fall back to Qwen 2.5 3B and re-measure.

## Project layout

```
lib/
  main.dart        — UI: model picker, input, three task buttons, metrics
  llm_service.dart — llamadart engine wrapper + timing
  prompts.dart     — three system prompts + sample inputs
ios/Runner/Runner.entitlements
                   — extended virtual addressing + increased memory limit
                     (required to load 4 GB+ models on iOS)
```

## Known limitations of this PoC

- **iOS-focused.** Android build is configured (minSdk 28) but performance untested.
- **No tool-calling grammar yet** — relies on prompt engineering for structured output. v1 will add `GenerationParams.grammar` for guaranteed JSON.
- **First-run model copy** — `file_picker` on iOS may copy the GGUF into the app sandbox on first selection (~4 GB write, takes a minute). Subsequent loads are fast.
- **Battery / thermals** not yet measured under sustained use.
