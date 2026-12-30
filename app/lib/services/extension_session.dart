import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

import 'extension_log.dart';

/* -------------------------------------------------------------------------- */
/* C signatures exported by the Rust backend (backend/src/ffi.rs)             */
/* -------------------------------------------------------------------------- */
typedef _LoadNative = Pointer<Void> Function(Pointer<Utf8>, Pointer<Utf8>);
typedef _LoadDart = Pointer<Void> Function(Pointer<Utf8>, Pointer<Utf8>);
typedef _CallNative = Pointer<Utf8> Function(
  Pointer<Void>,
  Pointer<Utf8>,
  Pointer<Utf8>,
);
typedef _CallDart = Pointer<Utf8> Function(
  Pointer<Void>,
  Pointer<Utf8>,
  Pointer<Utf8>,
);
typedef _ManifestNative = Pointer<Utf8> Function(Pointer<Void>);
typedef _ManifestDart = Pointer<Utf8> Function(Pointer<Void>);
typedef _InitializeNative = Pointer<Utf8> Function(
  Pointer<Void>,
  Pointer<Utf8>,
);
typedef _InitializeDart = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>);
typedef _SettingsNative = Pointer<Utf8> Function(Pointer<Void>);
typedef _SettingsDart = Pointer<Utf8> Function(Pointer<Void>);
typedef _FreeNative = Void Function(Pointer<Utf8>);
typedef _FreeDart = void Function(Pointer<Utf8>);
typedef _LastErrorNative = Pointer<Utf8> Function();
typedef _LastErrorDart = Pointer<Utf8> Function();

/// One loaded extension running in its own dedicated isolate.
///
/// QuickJS contexts are not thread-safe and a slow/blocked extension must not
/// stall other extensions, so every loaded extension owns one isolate that
/// wraps one native `Ns3Handle`.
class ExtensionSession {
  final String name;
  final String extensionPath;
  final String dataDir;
  final String libraryPath;
  final ExtensionLogger _log;
  final ReceivePort _receive;
  final Map<int, Completer<dynamic>> _pending = {};
  final Completer<SendPort> _ready = Completer<SendPort>();
  final ReceivePort? _errorPort;
  Isolate? _isolate;
  int _nextId = 1;
  bool _disposed = false;

  ExtensionSession._(
    this.name,
    this.extensionPath,
    this.dataDir,
    this.libraryPath,
    this._log,
    this._receive,
    this._errorPort,
  ) {
    _receive.listen(_onMessage);
  }

  static Future<ExtensionSession> spawn({
    required String name,
    required String extensionPath,
    required String dataDir,
    String libraryPath = 'libns3_core.so',
    ExtensionLogger log = noopExtensionLogger,
  }) async {
    final receive = ReceivePort();
    final errorPort = ReceivePort();
    final exitPort = ReceivePort();
    final session = ExtensionSession._(
      name,
      extensionPath,
      dataDir,
      libraryPath,
      log,
      receive,
      errorPort,
    );
    log('info', 'extension:$name', 'spawning extension isolate');
    try {
      session._isolate = await Isolate.spawn(
        _workerMain,
        _WorkerBootstrap(
          receive.sendPort,
          name,
          extensionPath,
          dataDir,
          libraryPath,
        ),
        debugName: 'ns3-$name',
        onError: errorPort.sendPort,
        onExit: exitPort.sendPort,
      );
      errorPort.listen((message) {
        log('error', 'extension:$name', 'isolate error: $message');
        final err = Exception('Extension isolate error: $message');
        if (!session._ready.isCompleted) {
          session._ready.completeError(err);
        }
      });
      exitPort.listen((_) {
        if (!session._disposed) {
          final err = StateError('Extension $name isolate exited unexpectedly');
          log('error', 'extension:$name', '$err');
          if (!session._ready.isCompleted) {
            session._ready.completeError(err);
          }
          session._disposed = true;
          session._disposeResources(err);
        }
        exitPort.close();
      });
      await session._ready.future;
      return session;
    } catch (error, stack) {
      log(
        'error',
        'extension:$name',
        'extension isolate failed to start',
        error,
        stack,
      );
      exitPort.close();
      session._disposeResources(error);
      rethrow;
    }
  }

  void _disposeResources([Object? pendingError]) {
    final failure = pendingError ?? StateError('Extension session disposed');
    for (final completer in _pending.values) {
      if (!completer.isCompleted) completer.completeError(failure);
    }
    _pending.clear();
    _isolate?.kill(priority: Isolate.immediate);
    _isolate = null;
    _errorPort?.close();
    _receive.close();
  }

  void _onMessage(dynamic message) {
    if (message is! Map) return;
    switch (message['type']) {
      case 'ready':
        if (!_ready.isCompleted) {
          _ready.complete(message['send'] as SendPort);
        }
        break;
      case 'log':
        final level = '${message['level'] ?? 'info'}';
        final tag = 'extension:$name';
        final text = '${message['message'] ?? ''}';
        _log(level, tag, text);
        break;
      case 'error':
        if (!_ready.isCompleted) {
          _ready.completeError(Exception(message['message']));
        }
        break;
      case 'result':
        final id = message['id'];
        final completer = _pending.remove(id);
        if (completer == null || completer.isCompleted) return;
        if (message['ok'] == true) {
          completer.complete(message['data']);
        } else {
          completer.completeError(Exception(message['error']));
        }
        break;
    }
  }

  Future<dynamic> call(String method, [List<dynamic> args = const []]) async {
    if (_disposed) throw StateError('Extension $name session is disposed');
    final stopwatch = Stopwatch()..start();
    final summary = _argsSummary(method, args);
    try {
      final send = await _ready.future;
      if (_disposed) throw StateError('Extension $name session is disposed');
      final id = _nextId++;
      final completer = Completer<dynamic>();
      _pending[id] = completer;
      send.send({'id': id, 'method': method, 'args': args});
      final result = await completer.future;
      _log(
        'debug',
        'backend:$name',
        '$method ok (${stopwatch.elapsedMilliseconds}ms)$summary',
      );
      return result;
    } catch (error, stack) {
      _log(
        'error',
        'backend:$name',
        '$method failed (${stopwatch.elapsedMilliseconds}ms)$summary',
        error,
        stack,
      );
      rethrow;
    }
  }

  String _argsSummary(String method, List<dynamic> args) {
    if (args.isEmpty) return '';
    // Never write credentials/access tokens or config values into persistent logs.
    if (method == '__initialize') {
      final keys = args.first is Map
          ? (args.first as Map).keys.map((k) => '$k').join(',')
          : 'config';
      return ' keys=[$keys]';
    }
    String text;
    try {
      text = jsonEncode(args);
    } catch (_) {
      text = '$args';
    }
    if (text.length > 160) {
      text = '${text.substring(0, 160)}…';
    }
    return ' args=$text';
  }

  Future<Map<String, dynamic>> manifest() async {
    final raw = await call('__manifest');
    if (raw is Map) return Map<String, dynamic>.from(raw);
    return jsonDecode('$raw') as Map<String, dynamic>;
  }

  /// Public (non-secret) extension settings.
  Future<Map<String, dynamic>> settings() async {
    final raw = await call('__settings');
    if (raw is Map) return Map<String, dynamic>.from(raw);
    return jsonDecode('$raw') as Map<String, dynamic>;
  }

  /// Merge settings overrides, validate against the manifest, and re-run
  /// the extension's `initialize()`.
  Future<dynamic> initialize(Map<String, dynamic> config) =>
      call('__initialize', [config]);

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _disposeResources();
  }
}

/* -------------------------------------------------------------------------- */
/* Worker isolate                                                             */
/* -------------------------------------------------------------------------- */

class _WorkerBootstrap {
  final SendPort main;
  final String name;
  final String extensionPath;
  final String dataDir;
  final String libraryPath;

  const _WorkerBootstrap(
    this.main,
    this.name,
    this.extensionPath,
    this.dataDir,
    this.libraryPath,
  );
}

void _workerMain(_WorkerBootstrap bootstrap) {
  final commands = ReceivePort();
  final tag = 'extension:${bootstrap.name}';
  try {
    final backend = _NativeBackend(bootstrap.libraryPath);
    backend.load(bootstrap.extensionPath, bootstrap.dataDir);
    bootstrap.main.send({'type': 'ready', 'send': commands.sendPort});

    commands.listen((message) {
      if (message is! Map) return;
      final id = message['id'];
      final method = message['method'] as String;
      try {
        final dynamic data;
        if (method == '__manifest') {
          data = backend.manifest();
        } else if (method == '__settings') {
          data = backend.settings();
        } else if (method == '__initialize') {
          final args = (message['args'] as List?) ?? const [];
          data = backend.initialize(Map<String, dynamic>.from(args[0] as Map));
        } else {
          data = backend.call(method, (message['args'] as List?) ?? const []);
        }
        bootstrap.main.send({
          'type': 'result',
          'id': id,
          'ok': true,
          'data': data,
        });
      } catch (error) {
        final messageText = error is Exception
            ? '$error'.replaceFirst(RegExp(r'^Exception:\s*'), '')
            : '$error';
        bootstrap.main.send({
          'type': 'result',
          'id': id,
          'ok': false,
          'error': messageText,
        });
      }
    });
  } catch (error, stack) {
    bootstrap.main.send({'type': 'error', 'message': '$error'});
    bootstrap.main.send({
      'type': 'log',
      'level': 'error',
      'tag': tag,
      'message': 'worker startup failed: $error\n$stack',
    });
  }
}

/// Thin dart:ffi wrapper around the Rust library.
class _NativeBackend {
  late final DynamicLibrary _library;
  late final _LoadDart _load;
  late final _CallDart _call;
  late final _ManifestDart _manifest;
  late final _InitializeDart _initialize;
  late final _SettingsDart _settings;
  late final _FreeDart _free;
  late final _LastErrorDart _lastError;
  Pointer<Void>? _handle;

  _NativeBackend(String libraryPath) {
    _library = DynamicLibrary.open(libraryPath);
    _load = _library.lookupFunction<_LoadNative, _LoadDart>('ns3_load');
    _call = _library.lookupFunction<_CallNative, _CallDart>('ns3_call');
    _manifest = _library.lookupFunction<_ManifestNative, _ManifestDart>(
      'ns3_manifest_json',
    );
    _initialize = _library.lookupFunction<_InitializeNative, _InitializeDart>(
      'ns3_initialize',
    );
    _settings = _library.lookupFunction<_SettingsNative, _SettingsDart>(
      'ns3_get_settings',
    );
    _free = _library.lookupFunction<_FreeNative, _FreeDart>('ns3_free_string');
    _lastError = _library.lookupFunction<_LastErrorNative, _LastErrorDart>(
      'ns3_last_error',
    );
  }

  void load(String extensionPath, String dataDir) {
    using((Arena arena) {
      final pathPtr = extensionPath.toNativeUtf8(allocator: arena);
      final dirPtr = dataDir.toNativeUtf8(allocator: arena);
      final handle = _load(pathPtr, dirPtr);
      if (handle == nullptr) {
        final errorPtr = _lastError();
        if (errorPtr == nullptr) {
          throw Exception('Unknown native error');
        }
        String message;
        try {
          message = errorPtr.toDartString();
        } finally {
          _free(errorPtr);
        }
        throw Exception(message);
      }
      _handle = handle;
    });
  }

  String manifest() {
    final handle = _handle;
    if (handle == null) throw StateError('Extension is not loaded');
    final pointer = _manifest(handle);
    if (pointer == nullptr) return '{}';
    try {
      return pointer.toDartString();
    } finally {
      _free(pointer);
    }
  }

  dynamic call(String method, List<dynamic> args) {
    final handle = _handle;
    if (handle == null) throw StateError('Extension is not loaded');
    return using((Arena arena) {
      final methodPtr = method.toNativeUtf8(allocator: arena);
      final argsPtr = jsonEncode(args).toNativeUtf8(allocator: arena);
      return _decodeEnvelope(_call(handle, methodPtr, argsPtr));
    });
  }

  dynamic initialize(Map<String, dynamic> config) {
    final handle = _handle;
    if (handle == null) throw StateError('Extension is not loaded');
    return using((Arena arena) {
      final configPtr = jsonEncode(config).toNativeUtf8(allocator: arena);
      return _decodeEnvelope(_initialize(handle, configPtr));
    });
  }

  Map<String, dynamic> settings() {
    final handle = _handle;
    if (handle == null) throw StateError('Extension is not loaded');
    final pointer = _settings(handle);
    if (pointer == nullptr) return {};
    final String text;
    try {
      text = pointer.toDartString();
    } finally {
      _free(pointer);
    }
    return Map<String, dynamic>.from(jsonDecode(text) as Map);
  }

  dynamic _decodeEnvelope(Pointer<Utf8> resultPtr) {
    if (resultPtr == nullptr) throw StateError('Native call returned null');
    final String text;
    try {
      text = resultPtr.toDartString();
    } finally {
      _free(resultPtr);
    }
    final envelope = jsonDecode(text) as Map<String, dynamic>;
    if (envelope['ok'] != true) {
      throw Exception(envelope['error'] ?? 'Extension call failed');
    }
    return envelope['data'];
  }
}
