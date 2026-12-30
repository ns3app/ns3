import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../paths.dart';

/// One entry in the in-app diagnostic log.
class LogEntry {
  final DateTime time;
  final String level;
  final String tag;
  final String message;
  final String? stack;

  const LogEntry({
    required this.time,
    required this.level,
    required this.tag,
    required this.message,
    this.stack,
  });

  bool get isError => level == 'error';
  bool get isWarn => level == 'warn';

  String format({bool compactTime = false}) {
    final t = time;
    String two(int n) => n.toString().padLeft(2, '0');
    String three(int n) => n.toString().padLeft(3, '0');
    final stamp = compactTime
        ? '${two(t.hour)}:${two(t.minute)}:${two(t.second)}.${three(t.millisecond)}'
        : '${t.year}-${two(t.month)}-${two(t.day)} '
            '${two(t.hour)}:${two(t.minute)}:${two(t.second)}.${three(t.millisecond)}';
    final buffer = StringBuffer()
      ..write('$stamp ${level.toUpperCase().padRight(5)} [$tag] $message');
    final trace = stack?.trimRight();
    if (trace != null && trace.isNotEmpty) {
      for (final line in trace.split('\n')) {
        buffer.write('\n    $line');
      }
    }
    return buffer.toString();
  }
}

/// One extension-owned diagnostic log file (`<dataRoot>/<name>/ns3.log`).
class ExtensionLogInfo {
  final String extension;
  final String path;
  final int bytes;
  final int modifiedAtMs;

  const ExtensionLogInfo({
    required this.extension,
    required this.path,
    this.bytes = 0,
    this.modifiedAtMs = 0,
  });
}

/// Persistent diagnostic logger.
///
/// Keeps a bounded in-memory ring buffer for the in-app log viewer and mirrors
/// every line to `files/logs/ns3-app.log` with automatic rotation. Also reads
/// the extension's own `ns3.log` so playback/stream errors can be diagnosed
/// without adb/logcat.
class AppLog extends ChangeNotifier {
  AppLog._();

  static final AppLog instance = AppLog._();

  static const int maxEntries = 1500;
  static const int maxFileBytes = 1024 * 1024; // 1 MiB
  static const int maxMessageChars = 4000;

  final List<LogEntry> _entries = [];
  final List<String> _pendingLines = [];
  final MethodChannel _native = const MethodChannel('com.music.ns3/paths');

  File? _file;
  String? _baseDir;
  Future<void>? _initFuture;
  bool _ready = false;
  bool _nativeBound = false;
  int _approxSize = 0;
  int _dropped = 0;
  Timer? _notifyTimer;
  Future<void> _writeTail = Future<void>.value();

  bool get ready => _ready;
  int get dropped => _dropped;
  String? get appLogPath => _file?.path;
  String? get dataRoot => _baseDir == null ? null : '$_baseDir/extension-data';
  String? get extensionLogPath =>
      _baseDir == null ? null : '$_baseDir/extension-data/ns3-stream/ns3.log';

  List<LogEntry> get entries => List.unmodifiable(_entries);

  /// Prepares the log file and binds native log messages. Safe to call more
  /// than once. Logging still works in memory if storage is unavailable.
  Future<void> init() {
    return _initFuture ??= _initInternal();
  }

  Future<void> _initInternal() async {
    _bindNativeChannel();

    try {
      final base = await filesDir();
      _baseDir = base;
      final dir = Directory('$base/logs');
      await dir.create(recursive: true);
      final file = File('${dir.path}/ns3-app.log');
      if (await file.exists()) {
        await _loadHistory(file);
        final length = await file.length();
        if (length > maxFileBytes) {
          await _rotate(file);
        } else {
          _approxSize = length;
        }
      }
      _file = file;
    } catch (error) {
      _entries.add(
        LogEntry(
          time: DateTime.now(),
          level: 'warn',
          tag: 'log',
          message: 'log file unavailable: $error',
        ),
      );
    }

    _ready = true;
    final pending = List<String>.from(_pendingLines);
    _pendingLines.clear();
    for (final line in pending) {
      _enqueueWrite(line);
    }
  }

  /// Captures Flutter framework errors and uncaught async errors.
  void installErrorHandlers() {
    final previous = FlutterError.onError;
    FlutterError.onError = (details) {
      error(
        'flutter',
        details.exceptionAsString(),
        details.exception,
        details.stack,
      );
      previous?.call(details);
    };
    ui.PlatformDispatcher.instance.onError = (err, stack) {
      error('uncaught', 'Uncaught error', err, stack);
      return true;
    };
  }

  void debug(String tag, String message) => _add('debug', tag, message, null);

  void info(String tag, String message) => _add('info', tag, message, null);

  void warn(String tag, String message, {Object? error, StackTrace? stack}) {
    _add(
      'warn',
      tag,
      _withError(message, error),
      stack ?? (error is Error ? error.stackTrace : null),
    );
  }

  void error(String tag, String message, [Object? error, StackTrace? stack]) {
    _add(
      'error',
      tag,
      _withError(message, error),
      stack ?? (error is Error ? error.stackTrace : null),
    );
  }

  /// Native-side logs forwarded from MainActivity.
  void native(String level, String message) {
    final normalized = switch (level) {
      'debug' => 'debug',
      'warn' || 'warning' => 'warn',
      'error' => 'error',
      _ => 'info',
    };
    _add(normalized, 'native', message, null);
  }

  /// App log text, preferring the on-disk copy so older sessions show up too.
  Future<String> readAppLog() async {
    final file = _file;
    if (file != null) {
      try {
        if (await file.exists()) {
          final text = await file.readAsString();
          if (text.trim().isNotEmpty) return text;
        }
      } catch (_) {}
    }
    return _entries.map((entry) => entry.format()).join('\n');
  }

  /// Discover all `<dataRoot>/<extension>/ns3.log` files on disk.
  Future<List<ExtensionLogInfo>> listExtensionLogs() async {
    final root = dataRoot;
    if (root == null) return const [];
    final dir = Directory(root);
    if (!await dir.exists()) return const [];
    final logs = <ExtensionLogInfo>[];
    try {
      await for (final entity in dir.list()) {
        if (entity is! Directory) continue;
        final name =
            entity.uri.pathSegments.where((segment) => segment.isNotEmpty).last;
        final logFile = File('${entity.path}/ns3.log');
        try {
          if (!await logFile.exists()) continue;
          final stat = await logFile.stat();
          logs.add(
            ExtensionLogInfo(
              extension: name,
              path: logFile.path,
              bytes: stat.size,
              modifiedAtMs: stat.modified.millisecondsSinceEpoch,
            ),
          );
        } catch (_) {}
      }
    } catch (_) {
      return const [];
    }
    logs.sort((a, b) => a.extension.compareTo(b.extension));
    return logs;
  }

  Future<String> _readLogTail(String path) async {
    try {
      final file = File(path);
      if (!await file.exists()) return '';
      final length = await file.length();
      const tailBytes = 256 * 1024;
      if (length > tailBytes) {
        final raf = await file.open();
        try {
          await raf.setPosition(length - tailBytes);
          final bytes = await raf.read(tailBytes);
          return '… (older lines truncated)\n'
              '${utf8.decode(bytes, allowMalformed: true)}';
        } finally {
          await raf.close();
        }
      }
      return await file.readAsString();
    } catch (error) {
      return 'Extension log read failed: $error';
    }
  }

  /// Tail of one extension's `ns3.log` (bounded to the last 256 KiB).
  Future<String> readExtensionLogFor(String extension) async {
    final root = dataRoot;
    if (root == null) return '';
    final safe = extension.trim();
    if (safe.isEmpty ||
        safe == '.' ||
        safe.contains('/') ||
        safe.contains('\\') ||
        safe.contains('..')) {
      return '';
    }
    return _readLogTail('$root/$safe/ns3.log');
  }

  /// Tail of the primary extension's `ns3.log` (prefers `ns3-stream`).
  Future<String> readExtensionLog() async {
    final logs = await listExtensionLogs();
    if (logs.isEmpty) {
      final path = extensionLogPath;
      return path == null ? '' : _readLogTail(path);
    }
    final preferred = logs.firstWhere(
      (entry) => entry.extension == 'ns3-stream',
      orElse: () => logs.first,
    );
    return readExtensionLogFor(preferred.extension);
  }

  /// Combined app + all extension log text for clipboard export.
  Future<String> exportText() async {
    final app = await readAppLog();
    final buffer = StringBuffer()
      ..writeln('==== ns3 APP LOG ====')
      ..writeln(app.trimRight());
    final logs = await listExtensionLogs();
    if (logs.isEmpty) {
      final extension = await readExtensionLog();
      if (extension.trim().isNotEmpty) {
        buffer
          ..writeln()
          ..writeln('==== EXTENSION LOG (ns3-stream) ====')
          ..writeln(extension.trimRight());
      }
      return buffer.toString();
    }
    for (final log in logs) {
      final text = await readExtensionLogFor(log.extension);
      if (text.trim().isEmpty) continue;
      buffer
        ..writeln()
        ..writeln('==== EXTENSION LOG (${log.extension}) ====')
        ..writeln(text.trimRight());
    }
    return buffer.toString();
  }

  /// Clears the in-memory entries and truncates both log files.
  Future<void> clear() {
    final op = _writeTail.then((_) => _clearInternal());
    _writeTail = op;
    return op;
  }

  Future<void> _clearInternal() async {
    _pendingLines.clear();
    _entries.clear();
    _dropped = 0;
    try {
      final file = _file;
      if (file != null) {
        if (await file.exists()) await file.writeAsString('');
        final backup = File('${file.path}.1');
        if (await backup.exists()) await backup.delete();
        _approxSize = 0;
      }
      final logs = await listExtensionLogs();
      if (logs.isEmpty) {
        final extensionPath = extensionLogPath;
        if (extensionPath != null) {
          final extensionFile = File(extensionPath);
          if (await extensionFile.exists()) {
            await extensionFile.writeAsString('');
          }
        }
      } else {
        for (final log in logs) {
          try {
            await File(log.path).writeAsString('');
          } catch (_) {}
        }
      }
    } catch (_) {}
    notifyListeners();
  }

  String _withError(String message, Object? error) {
    if (error == null) return message;
    final text = '$error';
    if (message.isEmpty) return text;
    if (message.contains(text)) return message;
    return '$message: $text';
  }

  /// Restores the most recent persisted lines so previous sessions (for
  /// example a crash or OS kill) are visible in the in-app viewer right after
  /// restarting.
  Future<void> _loadHistory(File file) async {
    try {
      final length = await file.length();
      const tailBytes = 256 * 1024;
      String text;
      if (length > tailBytes) {
        final raf = await file.open();
        try {
          await raf.setPosition(length - tailBytes);
          final bytes = await raf.read(tailBytes);
          text = utf8.decode(bytes, allowMalformed: true);
        } finally {
          await raf.close();
        }
      } else {
        text = await file.readAsString();
      }

      final pattern = RegExp(
        r'^(\d{4})-(\d{2})-(\d{2}) (\d{2}):(\d{2}):(\d{2})\.(\d{3}) '
        r'(DEBUG|INFO|WARN|ERROR)\s+\[([^\]]+)\] (.*)$',
      );
      final history = <LogEntry>[];
      _ParsedLine? current;

      void flush() {
        final line = current;
        if (line == null) return;
        history.add(line.toEntry());
        current = null;
      }

      for (final rawLine in text.split('\n')) {
        final match = pattern.firstMatch(rawLine);
        if (match != null) {
          flush();
          current = _ParsedLine(
            time: DateTime(
              int.parse(match.group(1)!),
              int.parse(match.group(2)!),
              int.parse(match.group(3)!),
              int.parse(match.group(4)!),
              int.parse(match.group(5)!),
              int.parse(match.group(6)!),
              int.parse(match.group(7)!),
            ),
            level: match.group(8)!.toLowerCase(),
            tag: match.group(9)!,
            message: match.group(10)!,
          );
        } else if (current != null && rawLine.startsWith('    ')) {
          current!.stackLines.add(rawLine.substring(4));
        }
      }
      flush();

      if (history.length > maxEntries) {
        history.removeRange(0, history.length - maxEntries);
      }
      if (history.isNotEmpty) {
        _entries.insertAll(0, history);
      }
    } catch (_) {
      // Corrupt or unreadable history is ignored; logging still works.
    }
  }

  String _sanitize(String value) {
    final text = value.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    if (text.length <= maxMessageChars) return text;
    return '${text.substring(0, maxMessageChars)}… [truncated]';
  }

  void _add(String level, String tag, String message, StackTrace? stack) {
    final trace = stack?.toString().trim();
    final entry = LogEntry(
      time: DateTime.now(),
      level: level,
      tag: tag.isEmpty ? 'app' : tag,
      message: _sanitize(message),
      stack: trace == null || trace.isEmpty ? null : _sanitize(trace),
    );
    _entries.add(entry);
    if (_entries.length > maxEntries) {
      final drop = _entries.length - maxEntries;
      _entries.removeRange(0, drop);
      _dropped += drop;
    }

    final line = '${entry.format()}\n';
    if (_ready) {
      _enqueueWrite(line);
    } else if (_pendingLines.length < 200) {
      _pendingLines.add(line);
    }
    _scheduleNotify();
  }

  void _scheduleNotify() {
    if (_notifyTimer?.isActive == true) return;
    _notifyTimer = Timer(const Duration(milliseconds: 120), () {
      _notifyTimer = null;
      notifyListeners();
    });
  }

  void _enqueueWrite(String line) {
    final file = _file;
    if (file == null) return;
    _writeTail = _writeTail.then((_) => _writeLine(file, line));
  }

  Future<void> _writeLine(File file, String line) async {
    try {
      final bytes = utf8.encode(line);
      _approxSize += bytes.length;
      if (_approxSize > maxFileBytes) {
        await _rotate(file);
      }
      await file.writeAsString(line, mode: FileMode.append, flush: true);
    } catch (_) {
      // Logging must never throw into app code.
    }
  }

  Future<void> _rotate(File file) async {
    try {
      final backup = File('${file.path}.1');
      if (await backup.exists()) await backup.delete();
      if (await file.exists()) await file.rename(backup.path);
    } catch (_) {
      try {
        await file.writeAsString('');
      } catch (_) {}
    }
    _approxSize = 0;
  }

  void _bindNativeChannel() {
    if (_nativeBound) return;
    _nativeBound = true;
    _native.setMethodCallHandler((call) async {
      if (call.method == 'nativeLog') {
        final args = call.arguments;
        if (args is Map) {
          native('${args['level'] ?? 'info'}', '${args['message'] ?? ''}');
        }
      }
      return null;
    });
  }
}

class _ParsedLine {
  final DateTime time;
  final String level;
  final String tag;
  final String message;
  final List<String> stackLines = [];

  _ParsedLine({
    required this.time,
    required this.level,
    required this.tag,
    required this.message,
  });

  LogEntry toEntry() => LogEntry(
        time: time,
        level: level,
        tag: tag,
        message: message,
        stack: stackLines.isEmpty ? null : stackLines.join('\n'),
      );
}
