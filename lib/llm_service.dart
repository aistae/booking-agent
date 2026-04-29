import 'package:llamadart/llamadart.dart';

/// Wraps llamadart engine + measures performance for the PoC.
class LlmService {
  LlamaEngine? _engine;
  bool get isLoaded => _engine != null;

  Future<void> loadModel(String path) async {
    await dispose();
    final engine = LlamaEngine(LlamaBackend());
    await engine.loadModel(path);
    _engine = engine;
  }

  Future<void> dispose() async {
    final e = _engine;
    _engine = null;
    if (e != null) await e.dispose();
  }

  /// Runs a chat completion and reports streaming + final metrics.
  /// [onChunk] is called with each new piece of text as it streams.
  /// Returns RunResult with final text and timing.
  Future<RunResult> run({
    required String system,
    required String user,
    required void Function(String partial) onChunk,
  }) async {
    final engine = _engine;
    if (engine == null) {
      throw StateError('Model is not loaded');
    }

    final messages = [
      LlamaChatMessage.fromText(role: LlamaChatRole.system, text: system),
      LlamaChatMessage.fromText(role: LlamaChatRole.user, text: user),
    ];

    final start = DateTime.now();
    Duration? ttft;
    final buf = StringBuffer();
    var chunkCount = 0;

    await for (final chunk in engine.create(messages)) {
      final delta = chunk.choices.first.delta.content;
      if (delta == null || delta.isEmpty) continue;
      ttft ??= DateTime.now().difference(start);
      buf.write(delta);
      chunkCount++;
      onChunk(buf.toString());
    }

    final total = DateTime.now().difference(start);
    final text = buf.toString();
    final chars = text.length;
    final charsPerSec =
        total.inMilliseconds == 0 ? 0.0 : chars * 1000.0 / total.inMilliseconds;

    return RunResult(
      text: text,
      ttft: ttft ?? total,
      total: total,
      chunkCount: chunkCount,
      chars: chars,
      charsPerSec: charsPerSec,
    );
  }
}

class RunResult {
  final String text;
  final Duration ttft;
  final Duration total;
  final int chunkCount;
  final int chars;
  final double charsPerSec;

  RunResult({
    required this.text,
    required this.ttft,
    required this.total,
    required this.chunkCount,
    required this.chars,
    required this.charsPerSec,
  });
}

