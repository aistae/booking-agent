# Booking Agent — PoC

Booking-агент с LLM-движком в облаке (Groq Cloud). Тестирует на iPhone что pipeline parse → compose → classify работает достаточно качественно для бронирования столов / комп-клубов / караоке через WhatsApp/Telegram.

## История архитектуры

| Итерация | Где живёт LLM | Размер app | Качество русского | Статус |
|---|---|---|---|---|
| v0.1 | Qwen 3.5-2B на iPhone (llamadart) | 2 GB ❌ | ниже бара (грамматические ошибки в Compose) | архив, `poc/qwen-3.5-and-batch-harness` |
| **v0.2** (current) | Groq Cloud (Llama 3.3 70B) | 50 MB | ожидаем хорошее | `poc/groq-cloud-inference` |

## Запуск

Получи API key на https://console.groq.com/ (бесплатный тариф достаточен — 30 RPM, 14400 RPD).

```bash
flutter pub get

# Profile-режим даёт настоящие тайминги Dart-кода (Debug добавляет 2-3× оверхед).
flutter run --profile --dart-define=GROQ_API_KEY=gsk_your_key_here
```

⚠️ **Никогда не коммить ключ в git и не оставляй его в IDE-конфигах которые синкаются.** `.gitignore` уже исключает типичные места хранения; ключ передаётся только через `--dart-define` в момент запуска.

## Что измеряет PoC

Три задачи агентского цикла:

1. `parseIntent` — Russian booking request → JSON (venue/date/time/party_size/district/city)
2. `composeMessage` — параметры → вежливое сообщение для WhatsApp/Telegram
3. `classifyReply` — ответ заведения → enum (`confirmed | declined | needs_info | ambiguous`)

Каждая задача — 10 тест-кейсов с разнообразием (slang, abbreviations, fuzzy phrasing, edge cases).

В UI: тап **«Прогнать N»** → батч прогоняет все кейсы, считает агрегаты (TTFT median/avg, throughput, JSON validity, expected match, CJK leaks). Тап **«Копировать»** на сводке → отчёт в буфер обмена для шеринга.

## Пороги go/no-go для v1

| Метрика | Цель |
|---|---|
| TTFT median | <500 ms (Groq должен дать) |
| `parseIntent` JSON validity | 10/10 |
| `parseIntent` expected match | 9-10/10 |
| `composeMessage` качество русского | связное, без грамматических ошибок |
| `classifyReply` корректность | 9-10/10 |
| CJK leaks | 0 |

## Стек

- **Flutter 3.41+** (Dart 3.10.7+)
- **Groq Cloud API** (OpenAI-compatible chat completions, SSE streaming)
- **Llama 3.3 70B** по умолчанию (можно подменить в `LlmService.defaultModel`)
- **HTTP**: `package:http` (без бэкенда между app и Groq — для PoC)

## Project layout

```
lib/
  main.dart        — UI: backend status, task selector, sample dropdown,
                     batch runner, copyable report
  llm_service.dart — Groq HTTP streaming client + run timing
  prompts.dart     — three system prompts + 30 task cases
ios/Runner/Info.plist
                   — minimal, NSAllowsArbitraryLoads=false (Groq is HTTPS)
android/app/src/main/AndroidManifest.xml
                   — INTERNET permission
```

## Будущая работа (v1)

- Перевести вызовы Groq на свой минимальный бэкенд (5€/мес VPS) чтобы скрыть API key и добавить per-user rate limits
- Интеграция с 2GIS Places API для поиска заведений
- Telegram-бот как канал коммуникации с заведениями
- Booking state machine: что делать на каждый ответ агента (confirmed/declined/needs_info/ambiguous)
- Реальный UX flow: пользовательский preview сообщения перед отправкой, подтверждение брони

См. также `MEMORY.md` в `~/.claude/projects/.../memory/` для контекстных решений по проекту.
