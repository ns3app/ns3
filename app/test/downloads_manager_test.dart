import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ns3/models.dart';
import 'package:ns3/services/downloads_manager.dart';

Track _track(String id, {String source = '', String name = 'Song'}) => Track(
      id: id,
      name: name,
      artists: 'Artist',
      durationMs: 240000,
      source: source,
    );

Future<void> _waitFor(
  DownloadsManager manager,
  String key,
  bool Function(DownloadEntry? entry) predicate, {
  Duration timeout = const Duration(seconds: 6),
  String reason = 'condition',
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    final entry = manager.entryForKey(key);
    if (predicate(entry)) return;
    await Future<void>.delayed(const Duration(milliseconds: 15));
  }
  final entry = manager.entryForKey(key);
  fail(
    'Timed out waiting for $reason on $key '
    '(status=${entry?.status}, progress=${entry?.progress}, '
    'error=${entry?.error})',
  );
}

Future<void> _waitStatus(
  DownloadsManager manager,
  String key,
  DownloadStatus status, {
  Duration timeout = const Duration(seconds: 6),
}) =>
    _waitFor(
      manager,
      key,
      (entry) => entry?.status == status,
      timeout: timeout,
      reason: 'status $status',
    );

Future<void> _waitForManifest(
  File manifestFile,
  bool Function(List<dynamic> entries) predicate, {
  Duration timeout = const Duration(seconds: 4),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    if (await manifestFile.exists()) {
      try {
        final decoded = jsonDecode(await manifestFile.readAsString()) as Map;
        final entries = decoded['entries'];
        if (entries is List && predicate(entries)) return;
      } catch (_) {}
    }
    await Future<void>.delayed(const Duration(milliseconds: 15));
  }
  fail('Timed out waiting for downloads.json to persist expected state');
}

Future<HttpServer> _bind() => HttpServer.bind(InternetAddress.loopbackIPv4, 0);

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('ns3_downloads_test_');
  });

  tearDown(() {
    try {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('progressive download persists metadata and serves local playback',
      () async {
    final payload = List<int>.generate(64 * 1024, (i) => i % 251);
    final server = await _bind();
    addTearDown(server.close);
    server.listen((request) async {
      request.response.contentLength = payload.length;
      request.response.add(payload);
      await request.response.close();
    });

    final url = 'http://127.0.0.1:${server.port}/audio.m4a';
    String? seenQuality;
    final manager = DownloadsManager.test(
      baseDirectory: tempDir.path,
      resolver: (track, quality) async {
        seenQuality = quality;
        return StreamInfo(
          url: url,
          format: 'm4a',
          mimeType: 'audio/mp4',
          quality: quality,
          title: 'Song',
          artist: 'Artist',
        );
      },
    );
    addTearDown(manager.dispose);

    final track = _track('prog-1');
    expect(await manager.downloadTrack(track, quality: 'M4A_128'), isTrue);
    final key = DownloadsManager.keyFor(track.id);

    await _waitStatus(manager, key, DownloadStatus.completed);
    final entry = manager.entryForKey(key)!;
    expect(seenQuality, 'M4A_128');
    expect(entry.quality, 'M4A_128');
    expect(entry.progress, 1);
    expect(entry.bytes, payload.length);
    expect(entry.totalBytes, payload.length);
    expect(entry.isHls, isFalse);
    expect(entry.format, 'm4a');
    expect(entry.mimeType, 'audio/mp4');
    expect(entry.localFile, 'audio.m4a');
    expect(entry.track.source, '');
    expect(manager.isDownloadedSync(track.id), isTrue);
    expect(manager.completedCount, 1);
    expect(manager.totalBytes, payload.length);
    expect(manager.summaryLabel, contains('1 song'));

    final audio = await manager.getPlayable(track.id);
    expect(audio, isNotNull);
    expect(audio!.isHls, isFalse);
    expect(audio.format, 'm4a');
    expect(audio.mimeType, 'audio/mp4');
    expect(audio.quality, 'M4A_128');
    expect(File(audio.path).existsSync(), isTrue);
    expect(await File(audio.path).readAsBytes(), payload);

    final manifestFile = File('${tempDir.path}/downloads.json');
    expect(manifestFile.existsSync(), isTrue);
    await _waitForManifest(
      manifestFile,
      (entries) =>
          entries.length == 1 &&
          (entries.first as Map)['status'] == 'completed',
    );
    final decoded = jsonDecode(await manifestFile.readAsString()) as Map;
    final entries = decoded['entries'] as List;
    expect(entries.length, 1);
    expect((entries.first as Map)['status'], 'completed');

    // A fresh manager loads the persisted entry without touching the network.
    final reloaded = DownloadsManager.test(
      baseDirectory: tempDir.path,
      resolver: (_, __) async => throw StateError('network must not be used'),
    );
    addTearDown(reloaded.dispose);
    await reloaded.init();
    expect(reloaded.completedCount, 1);
    expect(reloaded.isDownloadedSync(track.id), isTrue);
    final reloadedAudio = await reloaded.getPlayable(track.id);
    expect(reloadedAudio, isNotNull);
    expect(reloadedAudio!.path, audio.path);
  });

  test('applies provider headers and forces identity encoding', () async {
    String? auth;
    String? custom;
    String? agent;
    String? encoding;
    final server = await _bind();
    addTearDown(server.close);
    server.listen((request) async {
      auth = request.headers.value(HttpHeaders.authorizationHeader);
      custom = request.headers.value('x-provider');
      agent = request.headers.value(HttpHeaders.userAgentHeader);
      encoding = request.headers.value(HttpHeaders.acceptEncodingHeader);
      request.response.contentLength = 4;
      request.response.add([1, 2, 3, 4]);
      await request.response.close();
    });

    final manager = DownloadsManager.test(
      baseDirectory: tempDir.path,
      resolver: (track, quality) async => StreamInfo(
        url: 'http://127.0.0.1:${server.port}/song',
        format: 'mp3',
        mimeType: 'audio/mpeg',
        userAgent: 'ns3-test-agent/1.0',
        headers: {
          'Authorization': 'Bearer token-123',
          'X-Provider': 'custom',
          'Accept-Encoding': 'gzip',
        },
      ),
    );
    addTearDown(manager.dispose);

    await manager.downloadTrack(_track('headers-1'));
    await _waitStatus(
      manager,
      DownloadsManager.keyFor('headers-1'),
      DownloadStatus.completed,
    );
    expect(auth, 'Bearer token-123');
    expect(custom, 'custom');
    expect(agent, 'ns3-test-agent/1.0');
    expect(encoding, 'identity');
  });

  test('same-origin redirects preserve auth headers', () async {
    String? finalAuth;
    final server = await _bind();
    addTearDown(server.close);
    server.listen((request) async {
      if (request.uri.path == '/start') {
        request.response.statusCode = HttpStatus.found;
        request.response.headers.set(HttpHeaders.locationHeader, '/final');
        await request.response.close();
        return;
      }
      finalAuth = request.headers.value(HttpHeaders.authorizationHeader);
      request.response.contentLength = 3;
      request.response.add([7, 8, 9]);
      await request.response.close();
    });

    final manager = DownloadsManager.test(
      baseDirectory: tempDir.path,
      resolver: (track, quality) async => StreamInfo(
        url: 'http://127.0.0.1:${server.port}/start',
        format: 'mp3',
        headers: const {'Authorization': 'Bearer same-origin'},
      ),
    );
    addTearDown(manager.dispose);

    await manager.downloadTrack(_track('redir-same'));
    await _waitStatus(
      manager,
      DownloadsManager.keyFor('redir-same'),
      DownloadStatus.completed,
    );
    expect(finalAuth, 'Bearer same-origin');
  });

  test('cross-origin redirects strip auth even when returning to origin',
      () async {
    final origin = await _bind();
    final other = await _bind();
    addTearDown(origin.close);
    addTearDown(other.close);
    String? originStartAuth;
    String? otherAuth;
    String? otherCookie;
    String? otherKeep;
    String? originFinalAuth;

    origin.listen((request) async {
      if (request.uri.path == '/start') {
        originStartAuth =
            request.headers.value(HttpHeaders.authorizationHeader);
        request.response.statusCode = HttpStatus.found;
        request.response.headers.set(
          HttpHeaders.locationHeader,
          'http://127.0.0.1:${other.port}/hop',
        );
        await request.response.close();
        return;
      }
      originFinalAuth = request.headers.value(HttpHeaders.authorizationHeader);
      request.response.contentLength = 3;
      request.response.add([4, 5, 6]);
      await request.response.close();
    });
    other.listen((request) async {
      otherAuth = request.headers.value(HttpHeaders.authorizationHeader);
      otherCookie = request.headers.value(HttpHeaders.cookieHeader);
      otherKeep = request.headers.value('x-keep');
      request.response.statusCode = HttpStatus.temporaryRedirect;
      request.response.headers.set(
        HttpHeaders.locationHeader,
        'http://127.0.0.1:${origin.port}/final',
      );
      await request.response.close();
    });

    final manager = DownloadsManager.test(
      baseDirectory: tempDir.path,
      resolver: (track, quality) async => StreamInfo(
        url: 'http://127.0.0.1:${origin.port}/start',
        format: 'mp3',
        headers: const {
          'Authorization': 'Bearer secret',
          'Cookie': 'sid=abc',
          'X-Keep': 'yes',
        },
      ),
    );
    addTearDown(manager.dispose);

    await manager.downloadTrack(_track('redir-cross'));
    await _waitStatus(
      manager,
      DownloadsManager.keyFor('redir-cross'),
      DownloadStatus.completed,
    );
    expect(originStartAuth, 'Bearer secret');
    expect(otherAuth, isNull);
    expect(otherCookie, isNull);
    expect(otherKeep, 'yes');
    expect(originFinalAuth, isNull);
  });

  test('rejects too many redirects and unsupported redirect schemes', () async {
    final server = await _bind();
    addTearDown(server.close);
    server.listen((request) async {
      request.response.statusCode = HttpStatus.found;
      if (request.uri.path == '/loop') {
        request.response.headers.set(HttpHeaders.locationHeader, '/loop');
      } else {
        request.response.headers.set(
          HttpHeaders.locationHeader,
          'ftp://example.com/file.mp3',
        );
      }
      await request.response.close();
    });

    final manager = DownloadsManager.test(
      baseDirectory: tempDir.path,
      resolver: (track, quality) async => StreamInfo(
        url: track.id == 'loop'
            ? 'http://127.0.0.1:${server.port}/loop'
            : 'http://127.0.0.1:${server.port}/bad',
        format: 'mp3',
      ),
    );
    addTearDown(manager.dispose);

    await manager.downloadTrack(_track('loop'));
    await _waitStatus(
      manager,
      DownloadsManager.keyFor('loop'),
      DownloadStatus.failed,
    );
    expect(manager.entryForKey('loop')!.error, contains('Too many redirects'));

    await manager.downloadTrack(_track('bad'));
    await _waitStatus(
      manager,
      DownloadsManager.keyFor('bad'),
      DownloadStatus.failed,
    );
    expect(
      manager.entryForKey('bad')!.error,
      contains('Unsupported download URL scheme'),
    );

    final downloadsDir = Directory('${tempDir.path}/downloads');
    if (downloadsDir.existsSync()) {
      for (final entity in downloadsDir.listSync()) {
        expect(entity.path, isNot(endsWith('.part')));
      }
    }
  });

  test('HLS download selects highest variant, localises keys/map/segments',
      () async {
    final requested = <String>[];
    final server = await _bind();
    addTearDown(server.close);
    server.listen((request) async {
      final path = request.uri.path;
      requested.add(path);
      String body;
      switch (path) {
        case '/hls/master.m3u8':
          body = '#EXTM3U\n'
              '#EXT-X-STREAM-INF:BANDWIDTH=64000\n'
              'low/index.m3u8\n'
              '#EXT-X-STREAM-INF:BANDWIDTH=128000\n'
              'high/index.m3u8\n';
          break;
        case '/hls/high/index.m3u8':
          body = '#EXTM3U\n'
              '#EXT-X-VERSION:7\n'
              '#EXT-X-TARGETDURATION:4\n'
              '#EXT-X-KEY:METHOD=AES-128,URI="../keys/enc.key"\n'
              '#EXT-X-MAP:URI="init.mp4"\n'
              '#EXTINF:4.0,\n'
              'seg0.m4s\n'
              '#EXTINF:4.0,\n'
              'seg1.m4s?token=abc\n'
              '#EXTINF:4.0,\n'
              'seg0.m4s\n'
              '#EXT-X-ENDLIST\n';
          break;
        case '/hls/keys/enc.key':
          body = 'KEYBYTES';
          break;
        case '/hls/high/init.mp4':
          body = 'INITBYTES';
          break;
        case '/hls/high/seg0.m4s':
          body = 'SEGMENT-ZERO';
          break;
        case '/hls/high/seg1.m4s':
          body = 'SEGMENT-ONE';
          break;
        default:
          request.response.statusCode = HttpStatus.notFound;
          await request.response.close();
          return;
      }
      final bytes = utf8.encode(body);
      request.response.contentLength = bytes.length;
      request.response.add(bytes);
      await request.response.close();
    });

    final masterUrl = 'http://127.0.0.1:${server.port}/hls/master.m3u8';
    final manager = DownloadsManager.test(
      baseDirectory: tempDir.path,
      resolver: (track, quality) async => StreamInfo(
        url: masterUrl,
        hlsUrl: masterUrl,
        format: 'hls',
        mimeType: 'audio/mp4',
        quality: 'BEST',
      ),
    );
    addTearDown(manager.dispose);

    final track = _track('hls-1');
    await manager.downloadTrack(track);
    final key = DownloadsManager.keyFor(track.id);
    await _waitStatus(manager, key, DownloadStatus.completed);

    final entry = manager.entryForKey(key)!;
    expect(entry.isHls, isTrue);
    expect(entry.localFile, 'index.m3u8');
    expect(entry.format, 'hls');
    expect(requested, contains('/hls/master.m3u8'));
    expect(requested, contains('/hls/high/index.m3u8'));
    expect(requested, isNot(contains('/hls/low/index.m3u8')));
    expect(requested, contains('/hls/keys/enc.key'));
    expect(requested, contains('/hls/high/init.mp4'));
    expect(requested, contains('/hls/high/seg0.m4s'));
    expect(requested, contains('/hls/high/seg1.m4s'));

    final audio = await manager.getPlayable(track.id);
    expect(audio, isNotNull);
    expect(audio!.isHls, isTrue);
    final dir = Directory(audio.path).parent;
    final playlist = await File(audio.path).readAsString();
    expect(playlist, isNot(contains('http://')));
    expect(playlist, contains('#EXT-X-KEY:METHOD=AES-128,URI="aux_0000.key"'));
    expect(playlist, contains('#EXT-X-MAP:URI="aux_0001.mp4"'));
    final segmentLines = playlist
        .split('\n')
        .where(
          (line) =>
              line.isNotEmpty &&
              !line.startsWith('#') &&
              !line.startsWith('URI='),
        )
        .toList();
    expect(segmentLines, ['seg_0000.m4s', 'seg_0001.m4s', 'seg_0000.m4s']);
    expect(await File('${dir.path}/aux_0000.key').readAsString(), 'KEYBYTES');
    expect(await File('${dir.path}/aux_0001.mp4').readAsString(), 'INITBYTES');
    expect(
        await File('${dir.path}/seg_0000.m4s').readAsString(), 'SEGMENT-ZERO');
    expect(
        await File('${dir.path}/seg_0001.m4s').readAsString(), 'SEGMENT-ONE');

    // Deleting a referenced segment invalidates offline playback.
    await File('${dir.path}/seg_0000.m4s').delete();
    expect(await manager.getPlayable(track.id), isNull);
    final broken = manager.entryForKey(key)!;
    expect(broken.status, DownloadStatus.failed);
    expect(broken.error, contains('incomplete'));
    expect(manager.isDownloadedSync(track.id), isFalse);
  });

  test('rejects DRM and DASH streams with clear errors without network',
      () async {
    var requests = 0;
    final server = await _bind();
    addTearDown(server.close);
    server.listen((request) async {
      requests++;
      request.response.contentLength = 2;
      request.response.add([1, 2]);
      await request.response.close();
    });

    final manager = DownloadsManager.test(
      baseDirectory: tempDir.path,
      resolver: (track, quality) async {
        switch (track.id) {
          case 'drm-flags':
            return StreamInfo(
              url: 'http://127.0.0.1:${server.port}/audio',
              drm: true,
              drmScheme: 'widevine',
              licenseServerUrl: 'https://license.example.com/widevine',
              pssh: 'PSSH',
              format: 'mp4',
            );
          case 'drm-error':
            return const StreamInfo(
              success: false,
              url: '',
              error: 'Track is protected',
              errorType: 'drm_protected',
            );
          case 'dash':
            return StreamInfo(
              url: 'http://127.0.0.1:${server.port}/audio',
              manifestUrl: 'http://127.0.0.1:${server.port}/manifest.mpd',
              streamType: 'DASH',
              format: 'mp4',
            );
          default:
            return StreamInfo(
              url: 'http://127.0.0.1:${server.port}/audio',
              format: 'mp3',
            );
        }
      },
    );
    addTearDown(manager.dispose);

    await manager.downloadTracks([
      _track('drm-flags'),
      _track('drm-error'),
      _track('dash'),
    ]);
    for (final id in const ['drm-flags', 'drm-error', 'dash']) {
      await _waitStatus(manager, id, DownloadStatus.failed);
    }
    expect(
      manager.entryForKey('drm-flags')!.error,
      contains('DRM-protected streams cannot be downloaded'),
    );
    expect(
      manager.entryForKey('drm-error')!.error,
      contains('DRM-protected streams cannot be downloaded'),
    );
    expect(
      manager.entryForKey('dash')!.error,
      contains('DASH streams cannot be downloaded'),
    );
    expect(requests, 0);
    expect(manager.entryForKey('dash')!.error, isNot(contains('http://')));
  });

  test('pause aborts and cleans staging, resume restarts and completes',
      () async {
    var requestCount = 0;
    final server = await _bind();
    addTearDown(server.close);
    server.listen((request) async {
      final current = ++requestCount;
      if (current == 1) {
        try {
          request.response.contentLength = 20000;
          for (var i = 0; i < 20; i++) {
            request.response.add(List<int>.filled(1000, 5));
            await request.response.flush();
            await Future<void>.delayed(const Duration(milliseconds: 80));
          }
          await request.response.close();
        } catch (_) {
          // Client aborted on pause.
        }
      } else {
        final bytes = List<int>.filled(5000, 9);
        request.response.contentLength = bytes.length;
        request.response.add(bytes);
        await request.response.close();
      }
    });

    final manager = DownloadsManager.test(
      baseDirectory: tempDir.path,
      resolver: (track, quality) async => StreamInfo(
        url: 'http://127.0.0.1:${server.port}/slow',
        format: 'mp3',
      ),
    );
    addTearDown(manager.dispose);

    final track = _track('pause-1');
    final key = DownloadsManager.keyFor(track.id);
    await manager.downloadTrack(track);
    await _waitFor(
      manager,
      key,
      (entry) =>
          entry?.status == DownloadStatus.downloading &&
          (entry?.bytes ?? 0) > 0,
      reason: 'some bytes downloaded',
    );

    expect(await manager.pause(key), isTrue);
    final paused = manager.entryForKey(key)!;
    expect(paused.status, DownloadStatus.paused);
    expect(paused.isPaused, isTrue);
    final root = Directory('${tempDir.path}/downloads');
    expect(
      Directory('${root.path}/${paused.dirName}.part').existsSync(),
      isFalse,
    );

    expect(await manager.resume(key), isTrue);
    await _waitStatus(manager, key, DownloadStatus.completed);
    final done = manager.entryForKey(key)!;
    expect(done.progress, 1);
    expect(done.bytes, 5000);
    expect(requestCount, greaterThanOrEqualTo(2));
    final audio = await manager.getPlayable(track.id);
    expect(audio, isNotNull);
    expect(await File(audio!.path).length(), 5000);
  });

  test('retry, remove and clearAll handle failed and completed downloads',
      () async {
    var flakyRequests = 0;
    final server = await _bind();
    addTearDown(server.close);
    server.listen((request) async {
      if (request.uri.path == '/flaky') {
        flakyRequests++;
        if (flakyRequests == 1) {
          request.response.statusCode = HttpStatus.internalServerError;
          await request.response.close();
          return;
        }
      }
      final bytes = utf8.encode('OK:${request.uri.path}');
      request.response.contentLength = bytes.length;
      request.response.add(bytes);
      await request.response.close();
    });

    final manager = DownloadsManager.test(
      baseDirectory: tempDir.path,
      resolver: (track, quality) async {
        final path = track.id == 'flaky' ? 'flaky' : 'good';
        return StreamInfo(
          url: 'http://127.0.0.1:${server.port}/$path',
          format: 'mp3',
        );
      },
    );
    addTearDown(manager.dispose);

    final flaky = _track('flaky');
    await manager.downloadTrack(flaky);
    await _waitStatus(manager, flaky.id, DownloadStatus.failed);
    final failed = manager.entryForKey(flaky.id)!;
    expect(failed.error, contains('HTTP 500'));
    expect(
      Directory('${tempDir.path}/downloads/${failed.dirName}.part')
          .existsSync(),
      isFalse,
    );

    expect(await manager.retry(failed.key), isTrue);
    await _waitStatus(manager, flaky.id, DownloadStatus.completed);
    expect(manager.entryForKey(flaky.id)!.bytes, greaterThan(0));
    expect(flakyRequests, 2);

    final good = _track('good');
    await manager.downloadTrack(good);
    await _waitStatus(manager, good.id, DownloadStatus.completed);
    expect(manager.completedCount, 2);

    final goodEntry = manager.entryForKey(good.id)!;
    final goodDir = Directory(
      '${tempDir.path}/downloads/${goodEntry.dirName}',
    );
    expect(goodDir.existsSync(), isTrue);
    expect(await manager.removeTrack(good), isTrue);
    expect(manager.entryForKey(good.id), isNull);
    expect(goodDir.existsSync(), isFalse);
    expect(manager.completedCount, 1);

    await manager.clearAll();
    expect(manager.entries, isEmpty);
    expect(manager.totalBytes, 0);
    expect(manager.downloadedTracks, isEmpty);
    final downloadsDir = Directory('${tempDir.path}/downloads');
    expect(downloadsDir.existsSync(), isTrue);
    expect(downloadsDir.listSync(), isEmpty);
  });

  test('load repairs missing files, interrupted entries and stale staging',
      () async {
    final server = await _bind();
    addTearDown(server.close);
    server.listen((request) async {
      final bytes = utf8.encode('PERSISTED');
      request.response.contentLength = bytes.length;
      request.response.add(bytes);
      await request.response.close();
    });

    final goodTrack = _track('persist-good');
    final missingTrack = _track('persist-missing');
    final manager = DownloadsManager.test(
      baseDirectory: tempDir.path,
      resolver: (track, quality) async => StreamInfo(
        url: 'http://127.0.0.1:${server.port}/file',
        format: 'mp3',
        mimeType: 'audio/mpeg',
      ),
    );
    addTearDown(manager.dispose);
    await manager.downloadTracks([goodTrack, missingTrack]);
    await _waitStatus(manager, goodTrack.id, DownloadStatus.completed);
    await _waitStatus(manager, missingTrack.id, DownloadStatus.completed);

    final missingEntry = manager.entryForKey(missingTrack.id)!;
    final missingDir = Directory(
      '${tempDir.path}/downloads/${missingEntry.dirName}',
    );
    final missingFile = File('${missingDir.path}/${missingEntry.localFile}');
    expect(missingFile.existsSync(), isTrue);
    await missingFile.delete();

    // Inject an interrupted download entry and an abandoned staging directory.
    final manifestFile = File('${tempDir.path}/downloads.json');
    await _waitForManifest(
      manifestFile,
      (entries) =>
          entries.length == 2 &&
          entries.every((raw) => (raw as Map)['status'] == 'completed'),
    );
    final decoded = jsonDecode(await manifestFile.readAsString()) as Map;
    final entries = (decoded['entries'] as List)
        .map((raw) => Map<String, dynamic>.from(raw as Map))
        .toList();
    final interrupted = DownloadEntry(
      track: _track('interrupted'),
      status: DownloadStatus.downloading,
      progress: 0.4,
      bytes: 123,
      quality: 'BEST',
      createdAtMs: 1,
      updatedAtMs: 2,
    );
    entries.add(interrupted.toJson());
    await manifestFile.writeAsString(
      jsonEncode({'version': 1, 'entries': entries}),
      flush: true,
    );
    final stalePart = Directory('${tempDir.path}/downloads/stale.part');
    await stalePart.create(recursive: true);
    await File('${stalePart.path}/junk').writeAsString('x');

    final reloaded = DownloadsManager.test(
      baseDirectory: tempDir.path,
      resolver: (track, quality) async => StreamInfo(
        url: 'http://127.0.0.1:${server.port}/interrupted',
        format: 'mp3',
      ),
    );
    addTearDown(reloaded.dispose);
    await reloaded.init();

    expect(
        reloaded.entryForKey(goodTrack.id)?.status, DownloadStatus.completed);
    final repairedMissing = reloaded.entryForKey(missingTrack.id)!;
    expect(repairedMissing.status, DownloadStatus.failed);
    expect(repairedMissing.error, 'Downloaded file is missing');
    expect(repairedMissing.localFile, '');
    expect(repairedMissing.bytes, 0);

    final repairedInterrupted = reloaded.entryForKey(interrupted.key)!;
    expect(repairedInterrupted.status, DownloadStatus.queued);
    expect(repairedInterrupted.progress, 0);
    expect(repairedInterrupted.bytes, 0);
    expect(repairedInterrupted.error, '');
    expect(stalePart.existsSync(), isFalse);

    expect(await reloaded.pause(interrupted.key), isTrue);
    expect(await reloaded.resume(interrupted.key), isTrue);
    await _waitStatus(
      reloaded,
      interrupted.key,
      DownloadStatus.completed,
    );
    final audio = await reloaded.getPlayable('interrupted');
    expect(audio, isNotNull);
    expect(await File(audio!.path).readAsString(), 'PERSISTED');
  });

  test('batch queue dedupes, respects max concurrency and source keys',
      () async {
    final gate = Completer<StreamInfo>();
    final server = await _bind();
    addTearDown(server.close);
    server.listen((request) async {
      final bytes = utf8.encode('DATA:${request.uri.path}');
      request.response.contentLength = bytes.length;
      request.response.add(bytes);
      await request.response.close();
    });

    final manager = DownloadsManager.test(
      baseDirectory: tempDir.path,
      maxConcurrent: 1,
      resolver: (track, quality) async {
        if (track.id == 't1' && track.source.isEmpty) {
          return gate.future;
        }
        final path = 'f/${Uri.encodeComponent(track.source)}_${track.id}';
        return StreamInfo(
          url: 'http://127.0.0.1:${server.port}/$path',
          format: 'mp3',
          quality: quality,
        );
      },
    );
    addTearDown(manager.dispose);

    final a = _track('t1', name: 'A');
    final b = _track('t1', source: 'ext', name: 'B');
    final c = _track('t2', name: 'C');
    final local = _track('local:/sdcard/a.mp3', name: 'Local');

    final added = await manager.downloadTracks([a, a, b, c, local]);
    expect(added, 3);
    expect(await manager.downloadTracks([a, b, c]), 0);
    expect(await manager.downloadTrack(local), isFalse);
    expect(manager.entries.length, 3);

    await _waitFor(
      manager,
      DownloadsManager.keyFor('t1'),
      (entry) => entry?.status == DownloadStatus.downloading,
      reason: 'first track downloading',
    );
    expect(manager.entryForKey('ext|t1')!.status, DownloadStatus.queued);
    expect(manager.entryForKey('t2')!.status, DownloadStatus.queued);

    gate.complete(
      StreamInfo(
        url: 'http://127.0.0.1:${server.port}/f/_t1',
        format: 'mp3',
      ),
    );
    await _waitStatus(manager, 't1', DownloadStatus.completed);
    await _waitStatus(manager, 'ext|t1', DownloadStatus.completed);
    await _waitStatus(manager, 't2', DownloadStatus.completed);
    expect(manager.completedCount, 3);
    expect(manager.downloadedTracks.length, 3);

    final audioA = await manager.getPlayable('t1');
    final audioB = await manager.getPlayable('t1', source: 'ext');
    expect(audioA, isNotNull);
    expect(audioB, isNotNull);
    expect(audioA!.path, isNot(audioB!.path));
    expect(await File(audioA.path).readAsString(), 'DATA:/f/_t1');
    expect(await File(audioB.path).readAsString(), 'DATA:/f/ext_t1');
  });
}
