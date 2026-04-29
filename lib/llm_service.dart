import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

/// Hits the Groq Cloud chat-completions API (OpenAI-compatible) and reports
/// streaming + final timing the same way the on-device service did, so the
/// rest of the app doesn't care about the backend swap.
class LlmService {
  /// API key read at compile time from --dart-define=GROQ_API_KEY=...
  /// Build with: flutter run --dart-define=GROQ_API_KEY=gsk_...
  static const String _apiKey =
      String.fromEnvironment('GROQ_API_KEY', defaultValue: '');

  /// Default model — Llama 3.3 70B Versatile is Groq's flagship for general
  /// instruction following with strong multilingual coverage including
  /// Russian. Free-tier rate limits: ~30 RPM, 14400 RPD.
  /// Override per-instance if you want to A/B against another model.
  static const String defaultModel = 'llama-3.3-70b-versatile';

  static const String _endpoint =
      'https://api.groq.com/openai/v1/chat/completions';

  String model;
  final http.Client _client = http.Client();

  /// When true, appends `/no_think` to the user message and strips
  /// `<think>...</think>` from the response. Llama 3.x models don't emit
  /// thinking blocks by default — kept for compatibility / safety net.
  bool noThink = false;

  LlmService({this.model = defaultModel});

  /// True iff a key was provided at build time.
  bool get isConfigured => _apiKey.isNotEmpty;

  /// Compatibility no-op — old Qwen path called this to load a GGUF.
  Future<void> loadModel(String _) async {}

  Future<void> dispose() async {
    _client.close();
  }

  /// Runs a chat completion against Groq with SSE streaming and reports
  /// the same RunResult shape the on-device service did. Retries up to
  /// [maxRetries] times on 429 (rate limit), respecting `retry-after` if
  /// present, otherwise falling back to the per-minute reset hint in the
  /// JSON body.
  Future<RunResult> run({
    required String system,
    required String user,
    required void Function(String partial) onChunk,
    int maxRetries = 3,
  }) async {
    if (!isConfigured) {
      throw StateError(
        'GROQ_API_KEY is not set. Run with --dart-define=GROQ_API_KEY=...',
      );
    }

    final userText = noThink ? '$user\n\n/no_think' : user;
    final body = jsonEncode({
      'model': model,
      'stream': true,
      'temperature': 0.3,
      'messages': [
        {'role': 'system', 'content': system},
        {'role': 'user', 'content': userText},
      ],
    });

    http.StreamedResponse streamed;
    final start = DateTime.now();

    var attempt = 0;
    while (true) {
      final request = http.Request('POST', Uri.parse(_endpoint))
        ..headers['Authorization'] = 'Bearer $_apiKey'
        ..headers['Content-Type'] = 'application/json'
        ..headers['Accept'] = 'text/event-stream'
        ..body = body;
      streamed = await _client.send(request);

      if (streamed.statusCode == 200) break;

      // Rate-limit handling: parse retry-after, sleep, retry up to maxRetries.
      if (streamed.statusCode == 429 && attempt < maxRetries) {
        final retryAfter = _retryAfterFrom(streamed);
        await streamed.stream.drain<void>();
        attempt++;
        await Future<void>.delayed(retryAfter);
        continue;
      }

      // Non-retryable, or retries exhausted.
      final errText = await streamed.stream.bytesToString();
      throw HttpException(
        'Groq ${streamed.statusCode}: ${errText.length > 500 ? "${errText.substring(0, 500)}…" : errText}',
      );
    }

    Duration? ttft;
    final buf = StringBuffer();
    var chunkCount = 0;

    // Parse SSE: lines that start with "data: " carry JSON; lines "data: [DONE]" end.
    final lines = streamed.stream
        .transform(utf8.decoder)
        .transform(const LineSplitter());

    await for (final line in lines) {
      if (!line.startsWith('data: ')) continue;
      final payload = line.substring(6).trim();
      if (payload.isEmpty || payload == '[DONE]') continue;

      Map<String, dynamic> json;
      try {
        json = jsonDecode(payload) as Map<String, dynamic>;
      } catch (_) {
        continue;
      }

      final choices = json['choices'] as List<dynamic>?;
      if (choices == null || choices.isEmpty) continue;
      final choice = choices.first as Map<String, dynamic>;
      final delta = choice['delta'] as Map<String, dynamic>?;
      final content = delta?['content'];
      if (content is! String || content.isEmpty) continue;

      ttft ??= DateTime.now().difference(start);
      buf.write(content);
      chunkCount++;
      onChunk(buf.toString());
    }

    final total = DateTime.now().difference(start);
    final raw = buf.toString();
    final text = _stripThinking(raw);
    final hadThinking = raw.length != text.length;
    final chars = text.length;
    final charsPerSec =
        total.inMilliseconds == 0 ? 0.0 : chars * 1000.0 / total.inMilliseconds;

    return RunResult(
      text: text,
      rawText: raw,
      ttft: ttft ?? total,
      total: total,
      chunkCount: chunkCount,
      chars: chars,
      charsPerSec: charsPerSec,
      hadThinking: hadThinking,
    );
  }

  static final _thinkRegex =
      RegExp(r'<think>[\s\S]*?</think>\s*', multiLine: true);
  String _stripThinking(String s) => s.replaceAll(_thinkRegex, '').trim();

  /// Pulls a wait duration from a 429 response. Prefers the `retry-after`
  /// header (seconds), falls back to 2 seconds.
  Duration _retryAfterFrom(http.StreamedResponse r) {
    final header = r.headers['retry-after'];
    if (header != null) {
      final s = int.tryParse(header.trim());
      if (s != null && s > 0) return Duration(seconds: s + 1);
    }
    return const Duration(seconds: 2);
  }
}

class RunResult {
  /// Cleaned answer (any thinking blocks stripped). Use this for validation.
  final String text;

  /// Raw model output. Equals [text] for Llama 3.x models.
  final String rawText;

  final Duration ttft;
  final Duration total;
  final int chunkCount;
  final int chars;
  final double charsPerSec;
  final bool hadThinking;

  RunResult({
    required this.text,
    required this.rawText,
    required this.ttft,
    required this.total,
    required this.chunkCount,
    required this.chars,
    required this.charsPerSec,
    required this.hadThinking,
  });
}

class HttpException implements Exception {
  final String message;
  HttpException(this.message);
  @override
  String toString() => 'HttpException: $message';
}
