import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show Clipboard, ClipboardData, MethodChannel, PlatformException;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'llm_service.dart';
import 'prompts.dart';

void main() => runApp(const BookingAgentApp());

class BookingAgentApp extends StatelessWidget {
  const BookingAgentApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Booking Agent PoC',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
        useMaterial3: true,
      ),
      home: const HomePage(),
    );
  }
}

const _modelPathPrefKey = 'modelPath';

/// Native UIDocumentPickerViewController bridge — lets the user pick a GGUF
/// from anywhere in iOS Files (iCloud, On My iPhone, AirDrop'd locations,
/// etc.). The native side copies the picked file into the app's Documents
/// directory and returns the new path.
const _pickerChannel = MethodChannel('booking_agent/picker');

enum _Status { noModel, loadingModel, ready, generating, error }

enum Task { parse, compose, classify }

extension TaskX on Task {
  String get label => switch (this) {
        Task.parse => 'Parse',
        Task.compose => 'Compose',
        Task.classify => 'Classify',
      };
  String get system => switch (this) {
        Task.parse => parseIntentSystem,
        Task.compose => composeMessageSystem,
        Task.classify => classifyReplySystem,
      };
  List<TaskCase> get cases => switch (this) {
        Task.parse => parseCases,
        Task.compose => composeCases,
        Task.classify => classifyCases,
      };
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final _llm = LlmService();
  final _inputCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();

  _Status _status = _Status.noModel;
  String? _modelPath;
  String? _modelError;

  Task _task = Task.parse;
  int _caseIndex = 0;

  // Single-run state
  String _output = '';
  RunResult? _lastResult;

  // Batch-run state
  bool _isBatch = false;
  int _batchProgress = 0;
  List<BatchEntry> _batch = [];

  @override
  void initState() {
    super.initState();
    _syncInputFromCase();
    _restoreModelPath();
  }

  @override
  void dispose() {
    _inputCtrl.dispose();
    _scrollCtrl.dispose();
    _llm.dispose();
    super.dispose();
  }

  // ── model handling ───────────────────────────────────────────────────────

  Future<void> _restoreModelPath() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString(_modelPathPrefKey);
    if (saved != null && await File(saved).exists()) {
      setState(() => _modelPath = saved);
      await _loadModel(saved);
    }
  }

  /// Opens the native iOS UIDocumentPickerViewController, lets the user pick
  /// any GGUF file from anywhere in Files (iCloud, On My iPhone, etc.), and
  /// copies it into the app's Documents directory. Returns the new local path,
  /// or null if cancelled.
  Future<String?> _importFromFiles() async {
    try {
      final imported =
          await _pickerChannel.invokeMethod<String>('pickGGUF');
      if (imported == null) return null;
      if (!imported.toLowerCase().endsWith('.gguf')) {
        if (!mounted) return null;
        await showDialog<void>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Это не GGUF файл'),
            content: Text('Выбран файл: ${imported.split('/').last}\n\n'
                'Нужен файл с расширением .gguf'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('OK'),
              ),
            ],
          ),
        );
        return null;
      }
      return imported;
    } on PlatformException catch (e) {
      if (!mounted) return null;
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Ошибка импорта'),
          content: Text('${e.code}: ${e.message}'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('OK'),
            ),
          ],
        ),
      );
      return null;
    }
  }

  /// Lets the user pick a model. Shows GGUFs already in the app sandbox
  /// (Documents) and an "Import from Files…" option that opens the native
  /// iOS document picker.
  Future<void> _pickModel() async {
    final docs = await getApplicationDocumentsDirectory();
    List<FileSystemEntity> all;
    try {
      all = docs.listSync(recursive: true, followLinks: false);
    } catch (e) {
      all = const [];
    }
    final files = all
        .whereType<File>()
        .where((f) => f.path.toLowerCase().endsWith('.gguf'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));

    if (!mounted) return;

    if (files.isEmpty) {
      // Show what's actually in the directory — helps diagnose where the file
      // really landed when the user thinks they put it in the right place.
      final actualFiles =
          all.whereType<File>().map((f) => f.path).toList()..sort();
      final actualDirs = all
          .whereType<Directory>()
          .map((d) => '${d.path.split('/').last}/')
          .toList()
        ..sort();
      final report = StringBuffer()
        ..writeln('Сканирую: ${docs.path}')
        ..writeln('')
        ..writeln('Найдено файлов: ${actualFiles.length}, папок: ${actualDirs.length}');
      if (actualFiles.isEmpty && actualDirs.isEmpty) {
        report
          ..writeln('')
          ..writeln('Папка пустая. Возможные причины:')
          ..writeln('• Файл лежит в другой папке (не в Booking Agent под On My iPhone)')
          ..writeln('• Приложение переустановилось и sandbox UUID сменился — файл остался в старом sandbox');
      } else {
        report.writeln('');
        if (actualFiles.isNotEmpty) {
          report.writeln('Файлы:');
          for (final p in actualFiles.take(20)) {
            final name = p.split('/').last;
            report.writeln('  • $name');
          }
        }
        if (actualDirs.isNotEmpty) {
          report.writeln('Подпапки:');
          for (final d in actualDirs) {
            report.writeln('  • $d');
          }
        }
        report
          ..writeln('')
          ..writeln('Ни один файл не оканчивается на .gguf');
      }

      final shouldImport = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('GGUF-файлов нет в sandbox'),
          content: SingleChildScrollView(
            child: Text(
              report.toString(),
              style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () async {
                await Clipboard.setData(
                    ClipboardData(text: report.toString()));
                if (ctx.mounted) Navigator.pop(ctx, false);
              },
              child: const Text('Скопировать'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Закрыть'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Импорт из Files'),
            ),
          ],
        ),
      );
      if (shouldImport == true) {
        final imported = await _importFromFiles();
        if (imported != null) await _persistAndLoad(imported);
      }
      return;
    }

    const importMarker = '__import__';
    final picked = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Выбери модель'),
        children: [
          ...files.map((f) {
            final name = f.path.split('/').last;
            final sizeMb =
                (f.lengthSync() / (1024 * 1024)).toStringAsFixed(0);
            return SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, f.path),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(name,
                      style: const TextStyle(fontWeight: FontWeight.w500)),
                  Text('$sizeMb MB',
                      style: const TextStyle(
                          fontSize: 11, color: Colors.black54)),
                ],
              ),
            );
          }),
          const Divider(),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, importMarker),
            child: const Row(
              children: [
                Icon(Icons.add, size: 18),
                SizedBox(width: 8),
                Text('Импорт другой модели из Files'),
              ],
            ),
          ),
        ],
      ),
    );

    if (picked == null) return;
    if (picked == importMarker) {
      final imported = await _importFromFiles();
      if (imported != null) await _persistAndLoad(imported);
      return;
    }
    await _persistAndLoad(picked);
  }

  Future<void> _persistAndLoad(String path) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_modelPathPrefKey, path);
    if (!mounted) return;
    setState(() => _modelPath = path);
    await _loadModel(path);
  }

  Future<void> _loadModel(String path) async {
    setState(() {
      _status = _Status.loadingModel;
      _modelError = null;
    });
    try {
      await _llm.loadModel(path);
      if (!mounted) return;
      setState(() => _status = _Status.ready);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _status = _Status.error;
        _modelError = '$e';
      });
    }
  }

  // ── task / sample selection ──────────────────────────────────────────────

  void _setTask(Task t) {
    setState(() {
      _task = t;
      _caseIndex = 0;
      _syncInputFromCase();
      _output = '';
      _lastResult = null;
      _batch = [];
    });
  }

  void _setCaseIndex(int i) {
    setState(() {
      _caseIndex = i;
      _syncInputFromCase();
    });
  }

  void _syncInputFromCase() {
    final cases = _task.cases;
    if (_caseIndex < cases.length) {
      _inputCtrl.text = cases[_caseIndex].input;
    }
  }

  // ── runs ─────────────────────────────────────────────────────────────────

  Future<void> _runSingle() async {
    if (_status != _Status.ready) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _status = _Status.generating;
      _isBatch = false;
      _output = '';
      _lastResult = null;
    });
    try {
      final input = _inputCtrl.text;
      final result = await _llm.run(
        system: _task.system,
        user: input,
        onChunk: (partial) {
          if (!mounted) return;
          setState(() => _output = partial);
        },
      );
      if (!mounted) return;
      setState(() {
        _lastResult = result;
        _status = _Status.ready;
      });
      _logSingle(input: input, result: result);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _output = 'Ошибка: $e';
        _status = _Status.ready;
      });
      _log('ERROR (${_task.label}): $e');
    }
  }

  Future<void> _runBatch() async {
    if (_status != _Status.ready) return;
    FocusScope.of(context).unfocus();
    final cases = _task.cases;
    setState(() {
      _status = _Status.generating;
      _isBatch = true;
      _batch = [];
      _batchProgress = 0;
      _output = '';
      _lastResult = null;
    });
    _log(
        '\n═══════════════════════════════════════════\nBATCH: ${_task.label} · ${cases.length} cases\n═══════════════════════════════════════════');
    try {
      for (var i = 0; i < cases.length; i++) {
        if (!mounted) return;
        setState(() {
          _batchProgress = i + 1;
          _output = 'Прогон ${i + 1}/${cases.length}: ${cases[i].label}\n'
              '«${cases[i].input}»';
        });
        // Yield to the event loop so the Dart VM service can keep its
        // heartbeat with flutter-cli alive — without this, long batches
        // cause "Lost connection to device" mid-run.
        await Future<void>.delayed(const Duration(milliseconds: 50));
        final r = await _llm.run(
          system: _task.system,
          user: cases[i].input,
          onChunk: (_) {},
        );
        if (!mounted) return;
        setState(() {
          _batch = [..._batch, BatchEntry(taskCase: cases[i], result: r)];
        });
        _logBatchEntry(i + 1, cases.length, cases[i], r);
        // Second yield after each run — gives the IO/network event loop
        // time to flush logs and respond to heartbeats before the next run.
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      if (!mounted) return;
      setState(() => _status = _Status.ready);
      _logBatchSummary();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _output = 'Ошибка пакета: $e';
        _status = _Status.ready;
      });
      _log('ERROR (batch): $e');
    }
  }

  // ── logging / report ─────────────────────────────────────────────────────

  void _log(String s) {
    // debugPrint chunks long lines so iOS/Android log buffers don't truncate.
    debugPrint(s);
  }

  void _logSingle({required String input, required RunResult result}) {
    final cjk = _cjkCount(result.text);
    final json = _task == Task.parse ? _isValidJson(result.text) : null;
    _log('\n--- SINGLE: ${_task.label} ---');
    _log('input:  «$input»');
    _log('output: ${result.text}');
    if (result.hadThinking) {
      _log('raw (with thinking): ${result.rawText}');
    }
    _log('metrics: TTFT=${result.ttft.inMilliseconds}ms · '
        'total=${result.total.inMilliseconds}ms · '
        'chars=${result.chars} · '
        '${result.charsPerSec.toStringAsFixed(1)} ch/s · '
        'CJK=$cjk'
        '${json == null ? "" : " · JSON=${json ? "✓" : "✗"}"}'
        '${result.hadThinking ? " · 🧠thinking" : ""}');
  }

  void _logBatchEntry(int i, int n, TaskCase c, RunResult r) {
    final cjk = _cjkCount(r.text);
    final isParse = _task == Task.parse;
    final json = isParse ? _isValidJson(r.text) : null;
    final ok = _matchesExpected(c, r.text);
    _log('\n[$i/$n] ${c.label}');
    _log('  input:  «${c.input}»');
    _log('  output: ${r.text.replaceAll("\n", " ")}');
    _log('  ${r.ttft.inMilliseconds}ms TTFT · '
        '${r.total.inMilliseconds}ms total · '
        '${r.charsPerSec.toStringAsFixed(1)} ch/s · '
        'CJK=$cjk · '
        '${json == null ? "" : "JSON=${json ? "✓" : "✗"} · "}'
        'expected=${ok ? "✓" : "✗"}'
        '${r.hadThinking ? " · 🧠thinking" : ""}');
  }

  void _logBatchSummary() {
    if (_batch.isEmpty) return;
    final report = _buildReport();
    _log('\n$report');
  }

  String _buildReport() {
    if (_batch.isEmpty) return '';
    final n = _batch.length;
    final ttftList =
        _batch.map((e) => e.result.ttft.inMilliseconds).toList()..sort();
    final totalList =
        _batch.map((e) => e.result.total.inMilliseconds).toList()..sort();
    final ttftAvg = ttftList.reduce((a, b) => a + b) ~/ n;
    final totalAvg = totalList.reduce((a, b) => a + b) ~/ n;
    final ttftMed = ttftList[n ~/ 2];
    final ttftMin = ttftList.first;
    final ttftMax = ttftList.last;
    final chsAvg =
        _batch.map((e) => e.result.charsPerSec).reduce((a, b) => a + b) / n;
    final cjkSum =
        _batch.fold<int>(0, (s, e) => s + _cjkCount(e.result.text));
    final thinkingCount =
        _batch.where((e) => e.result.hadThinking).length;
    final isParse = _task == Task.parse;
    int passed = 0;
    int jsonValid = 0;
    for (final e in _batch) {
      if (isParse && _isValidJson(e.result.text)) jsonValid++;
      if (_matchesExpected(e.taskCase, e.result.text)) passed++;
    }

    final buf = StringBuffer();
    buf.writeln('═══════════════════════════════════════════');
    buf.writeln('SUMMARY: ${_task.label} · $n cases');
    buf.writeln('═══════════════════════════════════════════');
    buf.writeln(
        'TTFT  avg=${ttftAvg}ms  median=${ttftMed}ms  min=${ttftMin}ms  max=${ttftMax}ms');
    buf.writeln('Total avg=${totalAvg}ms');
    buf.writeln('Speed avg=${chsAvg.toStringAsFixed(1)} ch/s');
    if (isParse) buf.writeln('JSON valid:     $jsonValid/$n');
    buf.writeln('Expected match: $passed/$n');
    buf.writeln('CJK leaks:      $cjkSum');
    if (thinkingCount > 0) {
      buf.writeln('🧠 Thinking emitted in $thinkingCount/$n runs');
    }
    buf.writeln('───────────────────────────────────────────');
    for (var i = 0; i < _batch.length; i++) {
      final e = _batch[i];
      final cjk = _cjkCount(e.result.text);
      final json = isParse ? _isValidJson(e.result.text) : null;
      final ok = _matchesExpected(e.taskCase, e.result.text);
      final pass = ok && (json ?? true) && cjk == 0;
      buf.writeln(
          '${pass ? "✓" : "✗"} [${i + 1}] ${e.taskCase.label}  '
          '${e.result.ttft.inMilliseconds}ms · '
          '${e.result.charsPerSec.toStringAsFixed(0)}ch/s · '
          'CJK=$cjk'
          '${json == null ? "" : " · JSON=${json ? "✓" : "✗"}"} · '
          'exp=${ok ? "✓" : "✗"}'
          '${e.result.hadThinking ? " · 🧠" : ""}');
      buf.writeln('   in:  «${e.taskCase.input}»');
      buf.writeln('   out: ${e.result.text.replaceAll("\n", " ")}');
    }
    buf.writeln('═══════════════════════════════════════════');
    return buf.toString();
  }

  Future<void> _copyReport() async {
    final report = _buildReport();
    if (report.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: report));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Отчёт скопирован в буфер'),
        duration: Duration(seconds: 2),
      ),
    );
  }

  // ── validation helpers ───────────────────────────────────────────────────

  static final _cjkRegex = RegExp(
    r'[぀-ヿ㐀-䶿一-鿿豈-﫿ｦ-ﾟ]',
  );

  int _cjkCount(String s) => _cjkRegex.allMatches(s).length;

  /// Tolerant JSON validator: strips optional ```json ... ``` markdown fences
  /// before parsing, so the model gets credit when its JSON-inside-markdown
  /// is structurally valid.
  static final _jsonFenceRegex = RegExp(
    r'^```(?:json|JSON)?\s*([\s\S]*?)\s*```$',
  );

  bool _isValidJson(String s) {
    try {
      var trimmed = s.trim();
      final m = _jsonFenceRegex.firstMatch(trimmed);
      if (m != null) trimmed = m.group(1)!.trim();
      final v = jsonDecode(trimmed);
      return v is Map;
    } catch (_) {
      return false;
    }
  }

  bool _matchesExpected(TaskCase c, String output) {
    if (c.expected != null) {
      return output.toLowerCase().trim().contains(c.expected!.toLowerCase());
    }
    if (c.mustContain != null) {
      final lower = output.toLowerCase();
      return c.mustContain!.every((s) => lower.contains(s.toLowerCase()));
    }
    return true;
  }

  // ── UI ───────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: () => FocusScope.of(context).unfocus(),
      child: Scaffold(
        appBar: AppBar(title: const Text('Booking Agent PoC')),
        resizeToAvoidBottomInset: true,
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildModelStatus(),
                const SizedBox(height: 8),
                _buildTaskSelector(),
                const SizedBox(height: 8),
                _buildSampleSelector(),
                const SizedBox(height: 8),
                _buildInputField(),
                const SizedBox(height: 8),
                _buildRunButtons(),
                const SizedBox(height: 8),
                Expanded(child: _buildOutput()),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildModelStatus() {
    final pathLabel =
        _modelPath == null ? 'Модель не выбрана' : _modelPath!.split('/').last;
    final (label, color) = switch (_status) {
      _Status.noModel => ('нет модели', Colors.grey),
      _Status.loadingModel => ('грузится…', Colors.amber),
      _Status.ready => ('готово', Colors.green),
      _Status.generating => (
          _isBatch
              ? 'батч $_batchProgress/${_task.cases.length}…'
              : 'генерация…',
          Colors.blue,
        ),
      _Status.error => ('ошибка', Colors.red),
    };
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.circle, size: 10, color: color),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(pathLabel,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontWeight: FontWeight.w500, fontSize: 13)),
                ),
                TextButton.icon(
                  onPressed:
                      _status == _Status.generating ? null : _pickModel,
                  icon: const Icon(Icons.folder_open, size: 16),
                  label: const Text('GGUF'),
                ),
              ],
            ),
            Text('Статус: $label',
                style: TextStyle(color: color, fontSize: 11)),
            if (_modelError != null)
              Text(_modelError!,
                  style: const TextStyle(color: Colors.red, fontSize: 11)),
          ],
        ),
      ),
    );
  }

  Widget _buildTaskSelector() {
    return SegmentedButton<Task>(
      segments: Task.values
          .map((t) =>
              ButtonSegment<Task>(value: t, label: Text(t.label)))
          .toList(),
      selected: {_task},
      onSelectionChanged: (s) => _setTask(s.first),
      showSelectedIcon: false,
    );
  }

  Widget _buildSampleSelector() {
    final cases = _task.cases;
    return Row(
      children: [
        const Text('Сэмпл:', style: TextStyle(fontSize: 12)),
        const SizedBox(width: 6),
        Expanded(
          child: DropdownButton<int>(
            isExpanded: true,
            value: _caseIndex,
            items: List.generate(
              cases.length,
              (i) => DropdownMenuItem(
                value: i,
                child: Text(
                  '${i + 1}. ${cases[i].label}',
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13),
                ),
              ),
            ),
            onChanged: _status == _Status.generating
                ? null
                : (v) => v == null ? null : _setCaseIndex(v),
          ),
        ),
      ],
    );
  }

  Widget _buildInputField() {
    return TextField(
      controller: _inputCtrl,
      maxLines: 3,
      minLines: 2,
      textInputAction: TextInputAction.done,
      onTapOutside: (_) => FocusManager.instance.primaryFocus?.unfocus(),
      onSubmitted: (_) => FocusScope.of(context).unfocus(),
      decoration: const InputDecoration(
        border: OutlineInputBorder(),
        isDense: true,
        labelText: 'Вход',
      ),
    );
  }

  Widget _buildRunButtons() {
    final canRun = _status == _Status.ready;
    return Row(
      children: [
        Expanded(
          child: FilledButton.icon(
            onPressed: canRun ? _runSingle : null,
            icon: const Icon(Icons.play_arrow, size: 18),
            label: const Text('Прогнать 1'),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: FilledButton.tonalIcon(
            onPressed: canRun ? _runBatch : null,
            icon: const Icon(Icons.fast_forward, size: 18),
            label: Text('Прогнать ${_task.cases.length}'),
          ),
        ),
      ],
    );
  }

  Widget _buildOutput() {
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: _isBatch && _batch.isNotEmpty
            ? _buildBatchSummary()
            : _buildSingleOutput(),
      ),
    );
  }

  Widget _buildSingleOutput() {
    final r = _lastResult;
    final cjk = _cjkCount(_output);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (r != null) ...[
          Text(
            'TTFT ${r.ttft.inMilliseconds}ms · '
            'total ${r.total.inMilliseconds}ms · '
            'chars ${r.chars} · '
            '${r.charsPerSec.toStringAsFixed(1)} ch/s',
            style: const TextStyle(
                fontSize: 11, fontFamily: 'monospace', color: Colors.black54),
          ),
          if (cjk > 0)
            Text('⚠️ CJK leak: $cjk',
                style: const TextStyle(
                    fontSize: 11,
                    color: Colors.red,
                    fontWeight: FontWeight.w600)),
          const Divider(height: 8),
        ],
        Expanded(
          child: SingleChildScrollView(
            child: SelectableText(
              _output.isEmpty ? '(нет вывода)' : _output,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildBatchSummary() {
    final n = _batch.length;
    final ttftAvg =
        _batch.map((e) => e.result.ttft.inMilliseconds).reduce((a, b) => a + b) ~/
            n;
    final totalAvg = _batch
            .map((e) => e.result.total.inMilliseconds)
            .reduce((a, b) => a + b) ~/
        n;
    final chsAvg = _batch.map((e) => e.result.charsPerSec).reduce((a, b) => a + b) /
        n;
    final cjkSum =
        _batch.fold<int>(0, (s, e) => s + _cjkCount(e.result.text));
    int passed = 0;
    int jsonValid = 0;
    final isParse = _task == Task.parse;
    for (final e in _batch) {
      if (isParse && _isValidJson(e.result.text)) jsonValid++;
      if (_matchesExpected(e.taskCase, e.result.text)) passed++;
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'Батч $n/$n · TTFT~${ttftAvg}ms · total~${totalAvg}ms · ${chsAvg.toStringAsFixed(1)} ch/s',
                style: const TextStyle(
                    fontSize: 11,
                    fontFamily: 'monospace',
                    color: Colors.black54),
              ),
            ),
            TextButton.icon(
              onPressed: _copyReport,
              icon: const Icon(Icons.copy, size: 14),
              label: const Text('Копировать'),
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                visualDensity: VisualDensity.compact,
                textStyle: const TextStyle(fontSize: 12),
              ),
            ),
          ],
        ),
        Text(
          isParse
              ? 'Валидный JSON: $jsonValid/$n · expected match: $passed/$n · CJK leaks: $cjkSum'
              : 'Expected match: $passed/$n · CJK leaks: $cjkSum',
          style: TextStyle(
            fontSize: 11,
            fontFamily: 'monospace',
            color: cjkSum > 0 || passed < n ? Colors.red : Colors.green,
            fontWeight: FontWeight.w600,
          ),
        ),
        const Divider(height: 10),
        Expanded(
          child: ListView.separated(
            controller: _scrollCtrl,
            itemCount: _batch.length,
            separatorBuilder: (_, _) => const Divider(height: 6),
            itemBuilder: (_, i) {
              final e = _batch[i];
              final cjk = _cjkCount(e.result.text);
              final ok = _matchesExpected(e.taskCase, e.result.text);
              final json = isParse ? _isValidJson(e.result.text) : true;
              final pass = ok && json && cjk == 0;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        pass ? Icons.check_circle : Icons.cancel,
                        color: pass ? Colors.green : Colors.red,
                        size: 14,
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          '${i + 1}. ${e.taskCase.label} · '
                          '${e.result.ttft.inMilliseconds}ms · '
                          '${e.result.charsPerSec.toStringAsFixed(0)} ch/s'
                          '${cjk > 0 ? " · CJK $cjk" : ""}',
                          style: const TextStyle(
                              fontSize: 11, fontFamily: 'monospace'),
                        ),
                      ),
                    ],
                  ),
                  Padding(
                    padding: const EdgeInsets.only(left: 18, top: 2),
                    child: Text(
                      e.result.text.replaceAll('\n', ' '),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 12, fontFamily: 'monospace'),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }
}

class BatchEntry {
  final TaskCase taskCase;
  final RunResult result;
  BatchEntry({required this.taskCase, required this.result});
}
