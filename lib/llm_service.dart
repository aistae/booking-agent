import 'package:llamadart/llamadart.dart';

/// Wraps llamadart engine + measures performance for the PoC.
class LlmService {
  LlamaEngine? _engine;
  bool get isLoaded => _engine != null;

  /// When true, appends `/no_think` to the user message and strips
  /// `<think>...</think>` blocks from the final output. Required for
  /// Qwen 3+ models which default to chain-of-thought reasoning.
  /// Harmless for older models (Qwen 2.5) — `/no_think` is just extra text.
  bool noThink = true;

  /// Set to false to fall back to CPU-only inference. Without the paid Apple
  /// Developer Program entitlement `extended-virtual-addressing`, Metal
  /// occasionally fails to allocate large buffers, crashing in
  /// `ggml_backend_metal_buffer_type_shared_alloc_buffer`. CPU is much
  /// slower but always works. Smaller models (e.g. Qwen 3.5-2B) usually fit
  /// the unentitled Metal budget — try GPU first, fall back to CPU if it
  /// crashes.
  static const bool _useGpu = true;

  Future<void> loadModel(String path) async {
    await dispose();
    final engine = LlamaEngine(LlamaBackend());
    await engine.loadModel(
      path,
      modelParams: ModelParams(
        contextSize: 2048,
        gpuLayers: _useGpu ? ModelParams.maxGpuLayers : 0,
      ),
    );
    _engine = engine;
  }

  Future<void> dispose() async {
    final e = _engine;
    _engine = null;
    if (e != null) await e.dispose();
  }

  /// Runs a chat completion and reports streaming + final metrics.
  /// [onChunk] is called with each accumulated text chunk as it streams.
  /// Returns RunResult with final (cleaned) text and timing.
  Future<RunResult> run({
    required String system,
    required String user,
    required void Function(String partial) onChunk,
  }) async {
    final engine = _engine;
    if (engine == null) {
      throw StateError('Model is not loaded');
    }

    final userText = noThink ? '$user\n\n/no_think' : user;

    final messages = [
      LlamaChatMessage.fromText(role: LlamaChatRole.system, text: system),
      LlamaChatMessage.fromText(role: LlamaChatRole.user, text: userText),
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

  /// Removes `<think>...</think>` blocks (Qwen 3+ chain-of-thought).
  static final _thinkRegex =
      RegExp(r'<think>[\s\S]*?</think>\s*', multiLine: true);
  String _stripThinking(String s) => s.replaceAll(_thinkRegex, '').trim();
}

class RunResult {
  /// Cleaned answer (thinking blocks stripped). Use this for validation.
  final String text;

  /// Raw model output (may include `<think>...</think>`). For debugging.
  final String rawText;

  final Duration ttft;
  final Duration total;
  final int chunkCount;
  final int chars;
  final double charsPerSec;

  /// True if the model emitted a `<think>` block despite `/no_think`.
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
