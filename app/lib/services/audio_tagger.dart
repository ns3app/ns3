import 'dart:convert';
import 'dart:ffi';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

import '../models.dart';

typedef _WriteAudioNative = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _WriteAudioDart = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _FreeNative = Void Function(Pointer<Utf8>);
typedef _FreeDart = void Function(Pointer<Utf8>);
typedef _ReadAudioNative = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _ReadAudioDart = Pointer<Utf8> Function(Pointer<Utf8>);

/// Embedded metadata read from a local audio file via the Rust `lofty` helper.
class AudioTagData {
  final String path;
  final String format;
  final String tagType;
  final int durationMs;
  final int bitrateKbps;
  final int sampleRate;
  final int bitDepth;
  final int channels;
  final String title;
  final String artist;
  final String album;
  final String albumArtist;
  final int trackNumber;
  final int trackTotal;
  final int discNumber;
  final int discTotal;
  final String releaseDate;
  final String genre;
  final String label;
  final String composer;
  final String copyright;
  final String comment;
  final String isrc;
  final String upc;
  final bool explicit;
  final String lyrics;
  final bool hasCover;
  final bool hasLyrics;
  final String coverMime;
  final String coverBase64;
  final int pictures;

  const AudioTagData({
    this.path = '',
    this.format = '',
    this.tagType = '',
    this.durationMs = 0,
    this.bitrateKbps = 0,
    this.sampleRate = 0,
    this.bitDepth = 0,
    this.channels = 0,
    this.title = '',
    this.artist = '',
    this.album = '',
    this.albumArtist = '',
    this.trackNumber = 0,
    this.trackTotal = 0,
    this.discNumber = 0,
    this.discTotal = 0,
    this.releaseDate = '',
    this.genre = '',
    this.label = '',
    this.composer = '',
    this.copyright = '',
    this.comment = '',
    this.isrc = '',
    this.upc = '',
    this.explicit = false,
    this.lyrics = '',
    this.hasCover = false,
    this.hasLyrics = false,
    this.coverMime = '',
    this.coverBase64 = '',
    this.pictures = 0,
  });

  factory AudioTagData.fromJson(Map<String, dynamic> json) {
    String text(String key) => '${json[key] ?? ''}'.trim();
    int integer(String key) => (json[key] as num?)?.toInt() ?? 0;
    return AudioTagData(
      path: text('path'),
      format: text('format'),
      tagType: text('tagType'),
      durationMs: integer('durationMs'),
      bitrateKbps: integer('bitrateKbps'),
      sampleRate: integer('sampleRate'),
      bitDepth: integer('bitDepth'),
      channels: integer('channels'),
      title: text('title'),
      artist: text('artist'),
      album: text('album'),
      albumArtist: text('albumArtist'),
      trackNumber: integer('trackNumber'),
      trackTotal: integer('trackTotal'),
      discNumber: integer('discNumber'),
      discTotal: integer('discTotal'),
      releaseDate: text('releaseDate'),
      genre: text('genre'),
      label: text('label'),
      composer: text('composer'),
      copyright: text('copyright'),
      comment: text('comment'),
      isrc: text('isrc'),
      upc: text('upc'),
      explicit: json['explicit'] == true,
      lyrics: '${json['lyrics'] ?? ''}',
      hasCover: json['hasCover'] == true,
      hasLyrics: json['hasLyrics'] == true,
      coverMime: text('coverMime'),
      coverBase64: text('coverBase64'),
      pictures: integer('pictures'),
    );
  }

  bool get isEmpty =>
      title.isEmpty &&
      artist.isEmpty &&
      album.isEmpty &&
      albumArtist.isEmpty &&
      trackNumber <= 0 &&
      discNumber <= 0 &&
      releaseDate.isEmpty &&
      genre.isEmpty &&
      label.isEmpty &&
      composer.isEmpty &&
      copyright.isEmpty &&
      comment.isEmpty &&
      isrc.isEmpty &&
      upc.isEmpty &&
      lyrics.isEmpty &&
      !explicit &&
      !hasCover;
}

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
      final message = decoded is Map ? '${decoded['error'] ?? ''}'.trim() : '';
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

  /// Reads embedded tags, cover and lyrics from [path].
  Future<AudioTagData> readTags(String path) async {
    final libraryPath = this.libraryPath;
    final envelopeText = await Isolate.run(
      () => _invokeTagRead(libraryPath, path),
    );
    dynamic decoded;
    try {
      decoded = jsonDecode(envelopeText);
    } catch (error) {
      throw Exception('Invalid native tag read response: $error');
    }
    if (decoded is! Map || decoded['ok'] != true) {
      final message = decoded is Map ? '${decoded['error'] ?? ''}'.trim() : '';
      throw Exception(message.isEmpty ? 'Native tag read failed' : message);
    }
    final data = decoded['data'];
    if (data is! Map) {
      throw Exception('Native tag read returned an invalid payload');
    }
    return AudioTagData.fromJson(Map<String, dynamic>.from(data));
  }
}

String _invokeTagRead(String libraryPath, String path) {
  DynamicLibrary library;
  _ReadAudioDart call;
  _FreeDart free;
  try {
    library = DynamicLibrary.open(libraryPath);
    call = library.lookupFunction<_ReadAudioNative, _ReadAudioDart>(
      'ns3_tag_read_audio',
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
    final argsPtr = jsonEncode({'path': path}).toNativeUtf8(allocator: arena);
    final resultPtr = call(argsPtr);
    if (resultPtr == nullptr) {
      return '{"ok":false,"error":"ns3_tag_read_audio returned null"}';
    }
    try {
      return resultPtr.toDartString();
    } finally {
      free(resultPtr);
    }
  });
}

String _invokeTagWrite(String libraryPath, String argsJson) {
  DynamicLibrary library;
  _WriteAudioDart call;
  _FreeDart free;
  try {
    library = DynamicLibrary.open(libraryPath);
    call = library.lookupFunction<_WriteAudioNative, _WriteAudioDart>(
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
