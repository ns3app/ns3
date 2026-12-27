import 'dart:convert';
import 'dart:ffi';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

import '../models.dart';

typedef _WriteAudioNative = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _WriteAudioDart = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _FreeNative = Void Function(Pointer<Utf8>);
typedef _FreeDart = void Function(Pointer<Utf8>);

/// Result of writing embedded audio tags via the Rust `lofty` helper.
class AudioTagResult {
  final String path;
  final String format;
  final String tagType;
  final List<String> fields;
  final bool hasCover;
  final bool hasLyrics;
  final int bytes;
  final List<String> warnings;

  const AudioTagResult({
    this.path = '',
    this.format = '',
    this.tagType = '',
    this.fields = const [],
    this.hasCover = false,
    this.hasLyrics = false,
    this.bytes = 0,
    this.warnings = const [],
  });

  factory AudioTagResult.fromJson(Map<String, dynamic> json) {
    List<String> strings(Object? value) => value is List
        ? value
            .map((entry) => '$entry'.trim())
            .where((entry) => entry.isNotEmpty)
            .toList(growable: false)
        : const [];
    return AudioTagResult(
      path: '${json['path'] ?? ''}',
      format: '${json['format'] ?? ''}',
      tagType: '${json['tagType'] ?? ''}',
      fields: strings(json['fields']),
      hasCover: json['hasCover'] == true,
      hasLyrics: json['hasLyrics'] == true,
      bytes: (json['bytes'] as num?)?.toInt() ?? 0,
      warnings: strings(json['warnings']),
    );
  }
}

/// Signature of [AudioTagger.writeTags] used for dependency injection.
typedef AudioTagWrite = Future<AudioTagResult> Function({
  required String path,
  required Track track,
  String? coverPath,
  String? coverBase64,
  String? coverMime,
  String? lyrics,
});

/// Dart wrapper around the stateless Rust `ns3_tag_write_audio` FFI call.
///
/// Writes run in a short-lived isolate so parsing/writing large lossless files
/// never blocks the UI isolate. The Rust side stages every write in a sibling
/// temporary file and atomically renames it, so failures leave the original
/// download untouched.
class AudioTagger {
  final String libraryPath;

  const AudioTagger({this.libraryPath = 'libns3_core.so'});

  static const AudioTagger instance = AudioTagger();

  Future<AudioTagResult> writeTags({
    required String path,
    required Track track,
    String? coverPath,
    String? coverBase64,
    String? coverMime,
    String? lyrics,
  }) async {
    final args = <String, dynamic>{
      'path': path,
      'track': track.toJson(),
      if (coverPath != null && coverPath.isNotEmpty) 'coverPath': coverPath,
      if (coverBase64 != null && coverBase64.isNotEmpty)
        'coverBase64': coverBase64,
      if (coverMime != null && coverMime.isNotEmpty) 'coverMime': coverMime,
      if (lyrics != null && lyrics.trim().isNotEmpty) 'lyrics': lyrics,
    };
    final argsJson = jsonEncode(args);
    final libraryPath = this.libraryPath;
    final envelopeText = await Isolate.run(
      () => _invokeTagWrite(libraryPath, argsJson),
    );
    dynamic decoded;
    try {
      decoded = jsonDecode(envelopeText);
    } catch (error) {
      throw Exception('Invalid native tagging response: $error');
    }
    if (decoded is! Map || decoded['ok'] != true) {
      final message =
          decoded is Map ? '${decoded['error'] ?? ''}'.trim() : '';
      throw Exception(
        message.isEmpty ? 'Native audio tagging failed' : message,
      );
    }
    final data = decoded['data'];
    if (data is! Map) {
      throw Exception('Native audio tagging returned an invalid payload');
    }
    return AudioTagResult.fromJson(Map<String, dynamic>.from(data));
  }
}

String _invokeTagWrite(String libraryPath, String argsJson) {
  DynamicLibrary library;
  _WriteAudioDart call;
  _FreeDart free;
  try {
    library = DynamicLibrary.open(libraryPath);
    call =
        library.lookupFunction<_WriteAudioNative, _WriteAudioDart>(
      'ns3_tag_write_audio',
    );
    free = library.lookupFunction<_FreeNative, _FreeDart>(
      'ns3_free_string',
    );
  } catch (error) {
    return jsonEncode({
      'ok': false,
      'error': 'could not load native tagging library: $error',
    });
  }
  return using<String>((arena) {
    final argsPtr = argsJson.toNativeUtf8(allocator: arena);
    final resultPtr = call(argsPtr);
    if (resultPtr == nullptr) {
      return '{"ok":false,"error":"ns3_tag_write_audio returned null"}';
    }
    try {
      return resultPtr.toDartString();
    } finally {
      free(resultPtr);
    }
  });
}
