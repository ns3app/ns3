import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ns3/models.dart';
import 'package:ns3/services/audio_tagger.dart';
import 'package:ns3/services/download_enrichment.dart';
import 'package:ns3/services/downloads_manager.dart';
import 'package:ns3/services/lyric_models.dart';
import 'package:ns3/services/lyrics_service.dart';

int _tempCounter = 0;

Directory _tempDir() {
  const preferred = '/data/user/0/ai.antigem/files/usr/tmp/opencode';
  final preferredDir = Directory(preferred);
  final base =
      preferredDir.existsSync() ? preferredDir.path : Directory.systemTemp.path;
  final dir = Directory(
    '$base/ns3_p2_dl_${DateTime.now().microsecondsSinceEpoch}_${_tempCounter++}',
  )..createSync(recursive: true);
  addTearDown(() {
    try {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    } catch (_) {}
  });
  return dir;
}

Track _track(String id, {String source = '', String name = 'Song'}) => Track(
      id: id,
      name: name,
      artists: 'Artist',
      durationMs: 240000,
      source: source,
    );

const _pngBytes = <int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, //
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
];

SyncedLyrics _wordLyrics() => const SyncedLyrics(
      isSynced: true,
      timing: LyricTiming.word,
      lines: [
        LyricLine(
          startMs: 1000,
          endMs: 3000,
          text: 'Hello world',
          words: [
            LyricWord(text: 'Hello', startMs: 1000, endMs: 1800),
            LyricWord(text: 'world', startMs: 1800, endMs: 3000),
          ],
        ),
      ],
    );

Future<void> _waitStatus(
  DownloadsManager manager,
  String key,
  DownloadStatus status,
) async {
  final deadline = DateTime.now().add(const Duration(seconds: 8));
  while (DateTime.now().isBefore(deadline)) {
    final entry = manager.entryForKey(key);
    if (entry?.status == status) return;
    await Future<void>.delayed(const Duration(milliseconds: 15));
  }
  final entry = manager.entryForKey(key);
  fail(
    'Timed out waiting for $status on $key '
    '(status=${entry?.status}, error=${entry?.error})',
  );
}

void main() {
  group('CoverArtwork', () {
    test('sniffs image types from magic bytes and falls back to MIME', () {
      final png = CoverArtwork.fromBytes(_pngBytes);
      expect(png!.mimeType, 'image/png');
      expect(png.extension, 'png');

      final jpeg = CoverArtwork.fromBytes([0xFF, 0xD8, 0xFF, 0xE0]);
      expect(jpeg!.mimeType, 'image/jpeg');
      expect(jpeg.extension, 'jpg');

      final gif = CoverArtwork.fromBytes('GIF89a'.codeUnits);
      expect(gif!.mimeType, 'image/gif');
      expect(gif.extension, 'gif');

      final bmp = CoverArtwork.fromBytes([0x42, 0x4D, 0x00, 0x00]);
      expect(bmp!.mimeType, 'image/bmp');
      expect(bmp.extension, 'bmp');

      final tiff = CoverArtwork.fromBytes([0x49, 0x49, 0x2A, 0x00]);
      expect(tiff!.mimeType, 'image/tiff');
      expect(tiff.extension, 'tif');

      // Magic bytes win over a conflicting content type.
      final sniffed = CoverArtwork.fromBytes(_pngBytes, mimeType: 'image/jpeg');
      expect(sniffed!.mimeType, 'image/png');

      final fallback = CoverArtwork.fromBytes(
        const [1, 2, 3, 4],
        mimeType: 'image/jpg',
      );
      expect(fallback!.mimeType, 'image/jpeg');
      expect(fallback.extension, 'jpg');

      expect(CoverArtwork.fromBytes(const []), isNull);
      expect(CoverArtwork.fromBytes(const [1, 2, 3, 4]), isNull);
      expect(
        CoverArtwork.fromBytes(const [1, 2, 3, 4], mimeType: 'image/webp'),
        isNull,
      );
    });

    test('fetches cover over HTTP with identity encoding and sniffs bytes',
        () async {
      String? encoding;
      String? agent;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((request) async {
        encoding = request.headers.value(HttpHeaders.acceptEncodingHeader);
        agent = request.headers.value(HttpHeaders.userAgentHeader);
        if (request.uri.path == '/missing') {
          request.response.statusCode = HttpStatus.notFound;
          await request.response.close();
          return;
        }
        request.response.headers.set(
          HttpHeaders.contentTypeHeader,
          'application/octet-stream',
        );
        request.response.add(_pngBytes);
        await request.response.close();
      });

      final track = Track(
        id: 'cover-1',
        name: 'Song',
        images: 'http://127.0.0.1:${server.port}/cover',
      );
      final artwork = await fetchTrackCoverArtwork(track);
      expect(artwork, isNotNull);
      expect(artwork!.mimeType, 'image/png');
      expect(artwork.bytes, _pngBytes);
      expect(encoding, 'identity');
      expect(agent, contains('ns3/'));

      final missing = await fetchTrackCoverArtwork(
        Track(
          id: 'cover-2',
          name: 'Song',
          images: 'http://127.0.0.1:${server.port}/missing',
        ),
      );
      expect(missing, isNull);

      expect(
        await fetchTrackCoverArtwork(
          const Track(id: 'cover-3', name: 'Song', images: 'file:///tmp/a.png'),
        ),
        isNull,
      );
    });
  });

  group('DownloadEnrichmentPipeline', () {
    test('enriches metadata, writes cover + sidecar and embeds tags', () async {
      final dir = _tempDir();
      final audio = File('${dir.path}/audio.flac');
      await audio.writeAsBytes([1, 2, 3, 4, 5]);
      String? capturedPath;
      String? capturedCoverPath;
      String? capturedCoverMime;
      String? capturedLyrics;
      Track? capturedTrack;

      final pipeline = DownloadEnrichmentPipeline(
        enrichTrack: (track) async => track.copyWith(
          albumName: 'Enriched Album',
          genre: 'Pop',
          isrc: 'USRC12345678',
        ),
        fetchLyrics: (_) async => _wordLyrics(),
        fetchCover: (_) async => CoverArtwork(
          bytes: Uint8List.fromList(_pngBytes),
          mimeType: 'image/png',
          extension: 'png',
        ),
        writeTags: ({
          required String path,
          required Track track,
          String? coverPath,
          String? coverBase64,
          String? coverMime,
          String? lyrics,
        }) async {
          capturedPath = path;
          capturedTrack = track;
          capturedCoverPath = coverPath;
          capturedCoverMime = coverMime;
          capturedLyrics = lyrics;
          return const AudioTagResult(
            format: 'flac',
            tagType: 'VorbisComments',
            fields: ['title', 'cover', 'lyrics'],
            hasCover: true,
            hasLyrics: true,
            bytes: 1234,
            warnings: ['explicit unsupported'],
          );
        },
        writeLyricsSidecar:
            LyricsService.test(baseDirectory: dir.path).writeLrcSidecar,
      );

      final result = await pipeline.process(
        DownloadPostProcessInput(
          track: _track('dl-1', name: 'Song'),
          directory: dir.path,
          audioFileName: 'audio.flac',
          isHls: false,
          format: 'flac',
        ),
      );

      expect(result.track.albumName, 'Enriched Album');
      expect(result.track.genre, 'Pop');
      expect(result.embeddedTags, isTrue);
      expect(result.embeddedCover, isTrue);
      expect(result.embeddedLyrics, isTrue);
      expect(result.coverFile, 'cover.png');
      expect(result.lyricsFile, 'audio.lrc');
      expect(result.tagError, 'explicit unsupported');

      final coverFile = File('${dir.path}/cover.png');
      expect(coverFile.existsSync(), isTrue);
      expect(await coverFile.readAsBytes(), _pngBytes);
      final sidecar = File('${dir.path}/audio.lrc');
      expect(sidecar.existsSync(), isTrue);
      final lrc = await sidecar.readAsString();
      expect(lrc, contains('[00:01.00]<00:01.00>Hello <00:01.80>world'));

      expect(capturedPath, audio.path);
      expect(capturedTrack?.albumName, 'Enriched Album');
      expect(capturedCoverPath, coverFile.path);
      expect(capturedCoverMime, 'image/png');
      expect(capturedLyrics, contains('<00:01.80>world'));
    });

    test('HLS downloads skip embedded tagging but keep sidecar and cover',
        () async {
      final dir = _tempDir();
      var tagCalls = 0;
      final pipeline = DownloadEnrichmentPipeline(
        enrichTrack: (track) async => track.copyWith(albumName: 'HLS Album'),
        fetchLyrics: (_) async => _wordLyrics(),
        fetchCover: (_) async => CoverArtwork(
          bytes: Uint8List.fromList(_pngBytes),
          mimeType: 'image/png',
          extension: 'png',
        ),
        writeTags: ({
          required String path,
          required Track track,
          String? coverPath,
          String? coverBase64,
          String? coverMime,
          String? lyrics,
        }) async {
          tagCalls++;
          throw StateError('HLS must not be tagged');
        },
        writeLyricsSidecar:
            LyricsService.test(baseDirectory: dir.path).writeLrcSidecar,
      );

      final result = await pipeline.process(
        DownloadPostProcessInput(
          track: _track('hls-1'),
          directory: dir.path,
          audioFileName: 'audio.m4a',
          isHls: true,
          format: 'm4a',
        ),
      );

      expect(tagCalls, 0);
      expect(result.track.albumName, 'HLS Album');
      expect(result.embeddedTags, isFalse);
      expect(result.embeddedCover, isFalse);
      expect(result.embeddedLyrics, isFalse);
      expect(result.coverFile, 'cover.png');
      expect(result.lyricsFile, 'audio.lrc');
      expect(File('${dir.path}/cover.png').existsSync(), isTrue);
      expect(File('${dir.path}/audio.lrc').existsSync(), isTrue);
      expect(result.tagError, isEmpty);
    });

    test('isolates failures and preserves the original track', () async {
      final dir = _tempDir();
      final pipeline = DownloadEnrichmentPipeline(
        enrichTrack: (_) async => throw StateError('provider offline'),
        fetchLyrics: (_) async => _wordLyrics(),
        fetchCover: (_) async => throw StateError('cover offline'),
        writeTags: ({
          required String path,
          required Track track,
          String? coverPath,
          String? coverBase64,
          String? coverMime,
          String? lyrics,
        }) async =>
            throw Exception('tagging failed'),
        writeLyricsSidecar: ({
          required String directory,
          required String audioFileName,
          required SyncedLyrics lyrics,
        }) async =>
            throw Exception('sidecar failed'),
      );

      final base = _track('fail-1', name: 'Original');
      final result = await pipeline.process(
        DownloadPostProcessInput(
          track: base,
          directory: dir.path,
          audioFileName: 'audio.mp3',
          isHls: false,
          format: 'mp3',
        ),
      );

      expect(result.track.id, base.id);
      expect(result.track.albumName, isEmpty);
      expect(result.embeddedTags, isFalse);
      expect(result.embeddedCover, isFalse);
      expect(result.embeddedLyrics, isFalse);
      expect(result.coverFile, isEmpty);
      expect(result.lyricsFile, isEmpty);
      expect(result.tagError, contains('sidecar failed'));
      expect(result.tagError, contains('tagging failed'));
    });

    test('stops early when cancelled', () async {
      final dir = _tempDir();
      var cancelled = false;
      var lyricsCalls = 0;
      var coverCalls = 0;
      var tagCalls = 0;
      final pipeline = DownloadEnrichmentPipeline(
        enrichTrack: (track) async {
          cancelled = true;
          return track.copyWith(albumName: 'Partial');
        },
        fetchLyrics: (_) async {
          lyricsCalls++;
          return _wordLyrics();
        },
        fetchCover: (_) async {
          coverCalls++;
          return null;
        },
        writeTags: ({
          required String path,
          required Track track,
          String? coverPath,
          String? coverBase64,
          String? coverMime,
          String? lyrics,
        }) async {
          tagCalls++;
          return const AudioTagResult();
        },
      );

      final result = await pipeline.process(
        DownloadPostProcessInput(
          track: _track('cancel-1'),
          directory: dir.path,
          audioFileName: 'audio.mp3',
          isHls: false,
          format: 'mp3',
          isCancelled: () => cancelled,
        ),
      );

      expect(lyricsCalls, 0);
      expect(coverCalls, 0);
      expect(tagCalls, 0);
      expect(result.embeddedTags, isFalse);
      expect(result.coverFile, isEmpty);
      expect(result.lyricsFile, isEmpty);
      expect(result.track.albumName, 'Partial');
    });
  });

  group('AudioTagResult', () {
    test('parses native result payload', () {
      final result = AudioTagResult.fromJson({
        'path': '/audio.flac',
        'format': 'flac',
        'tagType': 'VorbisComments',
        'fields': ['title', '', 'lyrics'],
        'hasCover': true,
        'hasLyrics': false,
        'bytes': 4096,
        'warnings': ['minor'],
      });
      expect(result.path, '/audio.flac');
      expect(result.format, 'flac');
      expect(result.tagType, 'VorbisComments');
      expect(result.fields, ['title', 'lyrics']);
      expect(result.hasCover, isTrue);
      expect(result.hasLyrics, isFalse);
      expect(result.bytes, 4096);
      expect(result.warnings, ['minor']);
    });
  });

  group('DownloadsManager post-processing', () {
    test('persists enriched track, tag flags and full directory accounting',
        () async {
      final dir = _tempDir();
      final payload = List<int>.generate(16 * 1024, (i) => i % 251);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((request) async {
        request.response.contentLength = payload.length;
        request.response.add(payload);
        await request.response.close();
      });

      final inputs = <DownloadPostProcessInput>[];
      final manager = DownloadsManager.test(
        baseDirectory: dir.path,
        resolver: (track, quality) async => StreamInfo(
          url: 'http://127.0.0.1:${server.port}/audio.flac',
          format: 'flac',
          mimeType: 'audio/flac',
          quality: quality,
          title: 'Song',
          artist: 'Artist',
        ),
        postProcessor: (input) async {
          inputs.add(input);
          await File('${input.directory}/cover.jpg').writeAsBytes([9, 8, 7]);
          await File('${input.directory}/audio.lrc')
              .writeAsString('[00:01.00]Hello');
          return DownloadPostProcessResult(
            track: input.track.copyWith(
              albumName: 'Post Album',
              genre: 'Jazz',
              isrc: 'USRC99999999',
              appleMusicId: '42',
            ),
            embeddedTags: true,
            embeddedCover: true,
            embeddedLyrics: true,
            tagError: '',
            coverFile: 'cover.jpg',
            lyricsFile: 'audio.lrc',
          );
        },
      );
      addTearDown(manager.dispose);
      await manager.init();

      final track = _track('post-1', source: 'src', name: 'Song');
      expect(await manager.downloadTrack(track, quality: 'LOSSLESS'), isTrue);
      final key = DownloadsManager.keyFor(track.id, source: track.source);
      await _waitStatus(manager, key, DownloadStatus.completed);

      expect(inputs, hasLength(1));
      expect(inputs.single.isHls, isFalse);
      expect(inputs.single.format, 'flac');
      expect(inputs.single.audioFileName, endsWith('.flac'));
      expect(inputs.single.track.source, 'src');

      final entry = manager.entryForKey(key)!;
      expect(entry.track.albumName, 'Post Album');
      expect(entry.track.genre, 'Jazz');
      expect(entry.track.isrc, 'USRC99999999');
      expect(entry.track.appleMusicId, '42');
      expect(entry.tagged, isTrue);
      expect(entry.embeddedCover, isTrue);
      expect(entry.embeddedLyrics, isTrue);
      expect(entry.coverFile, 'cover.jpg');
      expect(entry.lyricsFile, 'audio.lrc');
      expect(entry.tagError, isEmpty);

      final lrcLength = utf8.encode('[00:01.00]Hello').length;
      expect(entry.bytes, payload.length + 3 + lrcLength);
      expect(entry.totalBytes, entry.bytes);

      final manifestFile = File('${dir.path}/downloads.json');
      expect(manifestFile.existsSync(), isTrue);
      Map<String, dynamic> decoded = const {};
      Map rawEntry = const {};
      final manifestDeadline = DateTime.now().add(const Duration(seconds: 2));
      while (DateTime.now().isBefore(manifestDeadline)) {
        try {
          decoded = jsonDecode(await manifestFile.readAsString())
              as Map<String, dynamic>;
          final entries = decoded['entries'];
          if (entries is List && entries.isNotEmpty) {
            rawEntry = entries.first as Map;
            if (rawEntry['tagged'] == true) break;
          }
        } catch (_) {}
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(rawEntry['tagged'], isTrue);
      expect(rawEntry['embeddedCover'], isTrue);
      expect(rawEntry['embeddedLyrics'], isTrue);
      expect(rawEntry['coverFile'], 'cover.jpg');
      expect(rawEntry['lyricsFile'], 'audio.lrc');
      expect((rawEntry['track'] as Map)['album_name'], 'Post Album');

      final reloaded = DownloadsManager.test(
        baseDirectory: dir.path,
        resolver: (_, __) async => throw StateError('network must not be used'),
      );
      addTearDown(reloaded.dispose);
      await reloaded.init();
      final restored = reloaded.entryForKey(key)!;
      expect(restored.track.albumName, 'Post Album');
      expect(restored.track.genre, 'Jazz');
      expect(restored.tagged, isTrue);
      expect(restored.embeddedCover, isTrue);
      expect(restored.embeddedLyrics, isTrue);
      expect(restored.coverFile, 'cover.jpg');
      expect(restored.lyricsFile, 'audio.lrc');
      expect(restored.bytes, entry.bytes);
    });

    test('post-processor exception never fails the download', () async {
      final dir = _tempDir();
      final payload = List<int>.generate(2048, (i) => i % 200);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((request) async {
        request.response.contentLength = payload.length;
        request.response.add(payload);
        await request.response.close();
      });

      final manager = DownloadsManager.test(
        baseDirectory: dir.path,
        resolver: (track, quality) async => StreamInfo(
          url: 'http://127.0.0.1:${server.port}/audio.mp3',
          format: 'mp3',
          mimeType: 'audio/mpeg',
        ),
        postProcessor: (_) async => throw Exception('tagging boom'),
      );
      addTearDown(manager.dispose);

      final track = _track('post-fail');
      await manager.downloadTrack(track);
      final key = DownloadsManager.keyFor(track.id);
      await _waitStatus(manager, key, DownloadStatus.completed);

      final entry = manager.entryForKey(key)!;
      expect(entry.status, DownloadStatus.completed);
      expect(entry.tagged, isFalse);
      expect(entry.embeddedCover, isFalse);
      expect(entry.embeddedLyrics, isFalse);
      expect(entry.tagError, contains('tagging boom'));
      expect(entry.bytes, payload.length);
      expect(manager.isDownloadedSync(track.id), isTrue);
    });

    test('default test-mode manager skips post-processing', () async {
      final dir = _tempDir();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((request) async {
        request.response.contentLength = 4;
        request.response.add([1, 2, 3, 4]);
        await request.response.close();
      });

      final manager = DownloadsManager.test(
        baseDirectory: dir.path,
        resolver: (track, quality) async => StreamInfo(
          url: 'http://127.0.0.1:${server.port}/audio.mp3',
          format: 'mp3',
          mimeType: 'audio/mpeg',
        ),
      );
      addTearDown(manager.dispose);

      final track = _track('default-noop');
      await manager.downloadTrack(track);
      final key = DownloadsManager.keyFor(track.id);
      await _waitStatus(manager, key, DownloadStatus.completed);

      final entry = manager.entryForKey(key)!;
      expect(entry.tagged, isFalse);
      expect(entry.embeddedCover, isFalse);
      expect(entry.embeddedLyrics, isFalse);
      expect(entry.tagError, isEmpty);
      expect(entry.coverFile, isEmpty);
      expect(entry.lyricsFile, isEmpty);
      final files = Directory('${dir.path}/downloads')
          .listSync(recursive: true)
          .whereType<File>()
          .map((f) => f.uri.pathSegments.last)
          .toList();
      expect(files, ['audio.mp3']);
    });
  });
}
