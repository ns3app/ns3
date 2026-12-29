import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ns3/backend.dart';
import 'package:ns3/models.dart';
import 'package:ns3/services/app_log.dart';
import 'package:ns3/services/audio_tagger.dart';
import 'package:ns3/services/backup_service.dart';
import 'package:ns3/services/downloads_manager.dart';
import 'package:ns3/services/extension_health.dart';
import 'package:ns3/services/library_dedup.dart';
import 'package:ns3/services/library_stats.dart';
import 'package:ns3/services/library_store.dart';
import 'package:ns3/services/local_library_service.dart';
import 'package:ns3/services/playlist_transfer.dart';
import 'package:ns3/services/smart_playlists.dart';

int _tempCounter = 0;

Directory _tempDir() {
  const preferred = '/data/user/0/ai.antigem/files/usr/tmp/opencode';
  final preferredDir = Directory(preferred);
  final base =
      preferredDir.existsSync() ? preferredDir.path : Directory.systemTemp.path;
  final dir = Directory(
    '$base/ns3_p3_test_${DateTime.now().microsecondsSinceEpoch}_${_tempCounter++}',
  )..createSync(recursive: true);
  addTearDown(() {
    try {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    } catch (_) {}
  });
  return dir;
}

void _useStoreDirectory(Directory dir) {
  LibraryStore.debugBaseDirectory = dir.path;
  addTearDown(() async {
    try {
      await LibraryStore.instance.clear();
    } catch (_) {}
    LibraryStore.debugBaseDirectory = null;
  });
}

Track _track(
  String id, {
  String name = 'Song',
  String artists = 'Artist',
  String albumName = '',
  int durationMs = 240000,
  String images = '',
  String isrc = '',
  String source = 'src',
  String filePath = '',
  String genre = '',
  String releaseDate = '',
  bool explicit = false,
  String albumArtist = '',
  String comment = '',
  String composer = '',
  String label = '',
}) =>
    Track(
      id: id,
      name: name,
      artists: artists,
      albumName: albumName,
      durationMs: durationMs,
      images: images,
      isrc: isrc,
      source: source,
      filePath: filePath,
      genre: genre,
      releaseDate: releaseDate,
      explicit: explicit,
      albumArtist: albumArtist,
      comment: comment,
      composer: composer,
      label: label,
    );

const String _pngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';

Map<String, dynamic> _row(
  String id, {
  String filePath = '/storage/emulated/0/Music/song.flac',
  String name = 'MediaStore Song',
  int sizeBytes = 1000,
  int dateAddedMs = 1700000000000,
  int dateModifiedMs = 1700000001000,
  String format = '',
  String mime = '',
}) =>
    {
      'id': id,
      'name': name,
      'artists': 'MediaStore Artist',
      'album_name': 'MediaStore Album',
      'duration_ms': 180000,
      'source': 'local',
      'file_path': filePath,
      'display_name': filePath.split('/').last,
      'size_bytes': sizeBytes,
      'date_added_ms': dateAddedMs,
      'date_modified_ms': dateModifiedMs,
      if (format.isNotEmpty) 'format': format,
      if (mime.isNotEmpty) 'mime_type': mime,
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /* ------------------------------ Local library --------------------------- */

  group('LocalLibraryService', () {
    test('scans rows, merges lofty tags, caches covers and persists index',
        () async {
      final dir = _tempDir();
      var nowMs = 1700000100000;
      var reads = 0;
      final progress = <String>[];
      final rows = [
        _row('local:content://1', format: 'flac'),
      ];
      final tags = AudioTagData(
        path: '/storage/emulated/0/Music/song.flac',
        format: 'flac',
        tagType: 'VorbisComments',
        durationMs: 181000,
        bitrateKbps: 900,
        sampleRate: 44100,
        bitDepth: 16,
        channels: 2,
        title: 'Tag Title',
        artist: 'Tag Artist',
        album: 'Tag Album',
        albumArtist: 'Album Artist',
        trackNumber: 2,
        trackTotal: 10,
        discNumber: 1,
        discTotal: 1,
        releaseDate: '2023-04-01',
        genre: 'Electronic',
        label: 'Test Label',
        composer: 'Composer',
        copyright: '© 2023',
        comment: 'A comment',
        isrc: 'us-rc1-76-07839',
        upc: '012345678905',
        explicit: true,
        lyrics: '[00:00]Hello',
        hasCover: true,
        hasLyrics: true,
        coverMime: 'image/png',
        coverBase64: _pngBase64,
        pictures: 1,
      );
      final service = LocalLibraryService(
        baseDirectory: () async => dir.path,
        listAudio: () async => rows,
        readTags: (path) async {
          reads++;
          expect(path, '/storage/emulated/0/Music/song.flac');
          return tags;
        },
        clock: () => DateTime.fromMillisecondsSinceEpoch(nowMs),
      );

      final result = await service.scan(
        onProgress: (done, total) => progress.add('$done/$total'),
      );
      expect(result.total, 1);
      expect(result.added, 1);
      expect(result.updated, 0);
      expect(result.removed, 0);
      expect(result.tagFailures, 0);
      expect(result.coverCount, 1);
      expect(result.scannedAtMs, nowMs);
      expect(result.summary, '1 local files • 1 new');
      expect(progress, ['1/1']);
      expect(reads, 1);
      expect(service.loaded, isTrue);
      expect(service.scannedAtMs, nowMs);

      expect(service.files, hasLength(1));
      final file = service.files.single;
      expect(file.filePath, '/storage/emulated/0/Music/song.flac');
      expect(file.format, 'flac');
      expect(file.tagType, 'VorbisComments');
      expect(file.extensionLabel, 'FLAC');
      expect(file.bitrateKbps, 900);
      expect(file.sampleRate, 44100);
      expect(file.bitDepth, 16);
      expect(file.channels, 2);
      expect(file.sizeBytes, 1000);
      expect(file.dateAddedMs, 1700000000000);
      expect(file.dateModifiedMs, 1700000001000);
      expect(file.hasCover, isTrue);
      expect(file.hasLyrics, isTrue);
      expect(file.coverMime, 'image/png');
      expect(file.tagError, '');

      final track = file.track;
      expect(track.id, 'local:content://1');
      expect(track.source, 'local');
      expect(track.name, 'Tag Title');
      expect(track.artists, 'Tag Artist');
      expect(track.albumName, 'Tag Album');
      expect(track.albumArtist, 'Album Artist');
      expect(track.durationMs, 181000);
      expect(track.trackNumber, 2);
      expect(track.totalTracks, 10);
      expect(track.discNumber, 1);
      expect(track.releaseDate, '2023-04-01');
      expect(track.genre, 'Electronic');
      expect(track.label, 'Test Label');
      expect(track.composer, 'Composer');
      expect(track.copyright, '© 2023');
      expect(track.comment, 'A comment');
      expect(track.isrc, 'US-RC1-76-07839');
      expect(track.upc, '012345678905');
      expect(track.explicit, isTrue);
      expect(track.filePath, '/storage/emulated/0/Music/song.flac');
      expect(track.images, startsWith('file://'));
      final cover = File(Uri.parse(track.images).toFilePath());
      expect(cover.existsSync(), isTrue);
      expect(cover.path, contains('${Platform.pathSeparator}local_covers'));
      expect(cover.path, endsWith('.png'));
      expect(cover.readAsBytesSync(), base64Decode(_pngBase64));

      final saved = jsonDecode(
        await File('${dir.path}${Platform.pathSeparator}local_library.json')
            .readAsString(),
      ) as Map<String, dynamic>;
      expect(saved['version'], 1);
      expect(saved['scannedAtMs'], nowMs);
      expect(saved['files'], hasLength(1));

      // Unchanged rows are reused without re-reading tags.
      nowMs += 5000;
      final second = await service.scan();
      expect(reads, 1);
      expect(second.added, 0);
      expect(second.updated, 1);
      expect(second.coverCount, 0);
      expect(second.scannedAtMs, nowMs);
      expect(service.files.single.track.images, track.images);

      // Modified rows are re-read.
      rows[0] = _row(
        'local:content://1',
        format: 'flac',
        dateModifiedMs: 1700000002000,
      );
      nowMs += 5000;
      final third = await service.scan();
      expect(reads, 2);
      expect(third.updated, 1);
      expect(third.coverCount, 1);

      // forceTags ignores the cache.
      final fourth = await service.scan(forceTags: true);
      expect(reads, 3);
      expect(fourth.added, 0);
      expect(fourth.updated, 1);

      // A new service reloads the persisted index without scanning.
      final reloaded = LocalLibraryService(
        baseDirectory: () async => dir.path,
        listAudio: () async => const [],
        readTags: (_) async => fail('should not read tags on init'),
      );
      await reloaded.init();
      expect(reloaded.files, hasLength(1));
      expect(reloaded.files.single.track.name, 'Tag Title');
      expect(reloaded.scannedAtMs, nowMs);

      // Removed rows drop out of the index.
      rows.clear();
      final removed = await reloaded.scan();
      expect(removed.removed, 1);
      expect(removed.total, 0);
      expect(reloaded.files, isEmpty);
    });

    test('falls back to MediaStore metadata when tag reads fail', () async {
      final dir = _tempDir();
      var reads = 0;
      final service = LocalLibraryService(
        baseDirectory: () async => dir.path,
        listAudio: () async => [
          _row('local:content://2', mime: 'audio/mpeg'),
          _row('local:content://3', format: 'opus'),
        ],
        readTags: (path) async {
          reads++;
          if (path.endsWith('.flac')) {
            throw Exception('corrupt audio file');
          }
          return const AudioTagData();
        },
      );
      final result = await service.scan();
      expect(result.total, 2);
      expect(result.tagFailures, 2);
      expect(reads, 2);
      final failed = service.files
          .firstWhere((entry) => entry.track.id == 'local:content://2');
      expect(failed.tagError, 'corrupt audio file');
      expect(failed.track.name, 'MediaStore Song');
      expect(failed.track.artists, 'MediaStore Artist');
      expect(failed.format, 'mp3');
      expect(failed.track.filePath, '/storage/emulated/0/Music/song.flac');
      expect(failed.track.images, '');
      expect(failed.hasCover, isFalse);

      // Skip tag reads entirely.
      reads = 0;
      final noTags = LocalLibraryService(
        baseDirectory: () async => dir.path,
        listAudio: () async => [_row('local:content://4', format: 'flac')],
        readTags: (_) async {
          reads++;
          return const AudioTagData();
        },
      );
      final plain = await noTags.scan(enrichTags: false);
      expect(reads, 0);
      expect(plain.tagFailures, 0);
      expect(noTags.files.single.format, 'flac');
      expect(noTags.files.single.track.name, 'MediaStore Song');
    });

    test('retags files through injected writer and refreshes index', () async {
      final dir = _tempDir();
      var currentTags = AudioTagData(
        title: 'Original',
        artist: 'Original Artist',
        album: 'Original Album',
        genre: 'Pop',
        isrc: 'USOLD0000001',
        format: 'flac',
        tagType: 'VorbisComments',
        durationMs: 200000,
        hasCover: true,
        coverMime: 'image/png',
        coverBase64: _pngBase64,
      );
      final service = LocalLibraryService(
        baseDirectory: () async => dir.path,
        listAudio: () async => [_row('local:content://5', format: 'flac')],
        readTags: (_) async => currentTags,
        clock: () => DateTime.fromMillisecondsSinceEpoch(1700000500000),
      );
      await service.scan();
      final original = service.files.single;
      final coverPath = Uri.parse(original.track.images).toFilePath();

      String? writtenPath;
      Track? writtenTrack;
      String? writtenCover;
      String? writtenLyrics;
      Future<AudioTagResult> fakeWriter({
        required String path,
        required Track track,
        String? coverPath,
        String? coverBase64,
        String? coverMime,
        String? lyrics,
      }) async {
        writtenPath = path;
        writtenTrack = track;
        writtenCover = coverPath;
        writtenLyrics = lyrics;
        currentTags = AudioTagData(
          title: track.name,
          artist: track.artists,
          album: track.albumName,
          albumArtist: track.albumArtist,
          genre: track.genre,
          isrc: track.isrc,
          comment: track.comment,
          releaseDate: track.releaseDate,
          label: track.label,
          composer: track.composer,
          copyright: track.copyright,
          upc: track.upc,
          explicit: track.explicit,
          lyrics: lyrics ?? '',
          format: 'flac',
          tagType: 'VorbisComments',
          durationMs: 200000,
          hasCover: true,
          hasLyrics: (lyrics ?? '').isNotEmpty,
          coverMime: 'image/png',
          coverBase64: _pngBase64,
        );
        return AudioTagResult(
          path: path,
          format: 'flac',
          tagType: 'VorbisComments',
          fields: const ['title', 'artist', 'lyrics'],
          hasCover: true,
          hasLyrics: (lyrics ?? '').isNotEmpty,
          bytes: 4321,
        );
      }

      final updatedInput = original.track.copyWith(
        name: 'Edited Title',
        artists: 'New Artist',
        albumName: 'New Album',
        genre: 'Jazz',
        isrc: 'usnew0000002',
        comment: 'Updated comment',
        explicit: true,
      );
      final saved = await service.retagFile(
        file: original,
        updatedTrack: updatedInput,
        lyrics: '[00:01]New lyrics',
        writeTags: fakeWriter,
      );
      expect(writtenPath, original.filePath);
      expect(writtenTrack?.name, 'Edited Title');
      expect(writtenCover, coverPath);
      expect(writtenLyrics, '[00:01]New lyrics');
      expect(saved.track.name, 'Edited Title');
      expect(saved.track.artists, 'New Artist');
      expect(saved.track.albumName, 'New Album');
      expect(saved.track.genre, 'Jazz');
      expect(saved.track.isrc, 'USNEW0000002');
      expect(saved.track.comment, 'Updated comment');
      expect(saved.track.explicit, isTrue);
      expect(saved.track.images, original.track.images);
      expect(saved.hasCover, isTrue);
      expect(saved.hasLyrics, isTrue);
      expect(saved.tagType, 'VorbisComments');
      expect(saved.scannedAtMs, 1700000500000);
      expect(service.files.single.track.name, 'Edited Title');

      // Writer failures surface and leave the current entry untouched.
      Future<AudioTagResult> failingWriter({
        required String path,
        required Track track,
        String? coverPath,
        String? coverBase64,
        String? coverMime,
        String? lyrics,
      }) async {
        throw Exception('EACCES: read-only file system');
      }

      await expectLater(
        service.retagFile(
          file: service.files.single,
          updatedTrack: updatedInput,
          writeTags: failingWriter,
        ),
        throwsA(
          isA<Exception>().having(
            (error) => '$error',
            'message',
            contains('EACCES'),
          ),
        ),
      );
      expect(service.files.single.track.name, 'Edited Title');

      // Files without a path fail before invoking the writer.
      await expectLater(
        service.retagFile(
          file: LocalAudioFile(
            track: _track('local:nopath', name: 'No path'),
          ),
          updatedTrack: _track('local:nopath', name: 'No path'),
          writeTags: fakeWriter,
        ),
        throwsA(
          isA<Exception>().having(
            (error) => '$error',
            'message',
            contains('no readable file path'),
          ),
        ),
      );
    });

    test('retag persists a new cover URI and falls back when re-read fails',
        () async {
      final dir = _tempDir();
      final cover = File('${dir.path}${Platform.pathSeparator}cover.jpg')
        ..writeAsBytesSync(const [0xFF, 0xD8, 0xFF, 0xE0]);
      final localFile = LocalAudioFile(
        track: _track('local:content://6', name: 'No cover', source: 'local'),
        filePath: '/storage/emulated/0/Music/six.mp3',
        format: 'mp3',
      );
      var failRead = false;
      final service = LocalLibraryService(
        baseDirectory: () async => dir.path,
        listAudio: () async => const [],
        readTags: (_) async {
          if (failRead) throw Exception('unreadable');
          return const AudioTagData(
            title: 'No cover',
            format: 'mp3',
            hasCover: true,
            coverMime: 'image/jpeg',
          );
        },
      );
      final updated = localFile.track.copyWith(name: 'With cover');
      final saved = await service.retagFile(
        file: localFile,
        updatedTrack: updated,
        coverPath: cover.path,
        writeTags: ({
          required String path,
          required Track track,
          String? coverPath,
          String? coverBase64,
          String? coverMime,
          String? lyrics,
        }) async =>
            const AudioTagResult(
          format: 'mp3',
          tagType: 'ID3v2',
          hasCover: true,
          bytes: 10,
        ),
      );
      expect(saved.track.images, Uri.file(cover.path).toString());
      expect(saved.hasCover, isTrue);
      expect(saved.format, 'mp3');
      expect(saved.tagType, 'ID3v2');
      expect(service.files, hasLength(1));

      failRead = true;
      final fallback = await service.retagFile(
        file: saved,
        updatedTrack: saved.track.copyWith(name: 'Fallback Title'),
        writeTags: ({
          required String path,
          required Track track,
          String? coverPath,
          String? coverBase64,
          String? coverMime,
          String? lyrics,
        }) async =>
            const AudioTagResult(
          format: 'mp3',
          tagType: 'ID3v2',
          hasLyrics: true,
          bytes: 10,
        ),
      );
      expect(fallback.track.name, 'Fallback Title');
      expect(fallback.hasLyrics, isTrue);
      expect(fallback.tagError, '');
      expect(fallback.track.images, Uri.file(cover.path).toString());
    });

    test('refresh, remove, export/import and JSON round-trip', () async {
      final dir = _tempDir();
      var tags = const AudioTagData(title: 'First', format: 'flac');
      var failReads = false;
      LocalLibraryService makeService(List<Map<String, dynamic>> rows) =>
          LocalLibraryService(
            baseDirectory: () async => dir.path,
            listAudio: () async => rows,
            readTags: (_) async {
              if (failReads) throw Exception('read failed');
              return tags;
            },
            clock: () => DateTime.fromMillisecondsSinceEpoch(1700000900000),
          );

      final rows = [
        _row('local:content://10', filePath: '/music/ten.flac'),
        _row('local:content://11', filePath: '/music/eleven.flac'),
      ];
      final service = makeService(rows);
      await service.scan();
      expect(service.tracks, hasLength(2));

      tags = const AudioTagData(title: 'Externally Edited', format: 'flac');
      final refreshed = await service.refreshFile('local:content://10');
      expect(refreshed?.track.name, 'Externally Edited');
      expect(service.files.first.track.name, 'Externally Edited');
      expect(await service.refreshFile('local:missing'), isNull);

      failReads = true;
      final failed = await service.refreshFile('local:content://11');
      expect(failed, isNull);
      expect(
        service.files
            .firstWhere((entry) => entry.track.id == 'local:content://11')
            .tagError,
        'read failed',
      );
      failReads = false;

      final exported = service.exportData();
      expect((exported['files'] as List), hasLength(2));

      await service.removeTracks({'local:content://10'});
      expect(service.tracks.map((track) => track.id), ['local:content://11']);

      final reloaded = makeService(const []);
      await reloaded.init();
      expect(reloaded.files, hasLength(1));
      expect(
        reloaded.files.single.track.id,
        'local:content://11',
      );

      await reloaded.importData(exported, merge: true);
      expect(
        reloaded.tracks.map((track) => track.id).toSet(),
        {'local:content://10', 'local:content://11'},
      );
      expect(
        reloaded.files
            .firstWhere((entry) => entry.track.id == 'local:content://10')
            .track
            .name,
        'Externally Edited',
      );

      final single = <String, dynamic>{
        'version': 1,
        'scannedAtMs': 123,
        'files': [
          LocalAudioFile(
            track: _track('local:content://12', name: 'Only One'),
            filePath: '/music/twelve.mp3',
            format: 'mp3',
          ).toJson(),
        ],
      };
      await reloaded.importData(single, merge: false);
      expect(reloaded.tracks.map((track) => track.id), ['local:content://12']);
      expect(reloaded.scannedAtMs, 123);

      await reloaded.clear();
      expect(reloaded.files, isEmpty);
      expect(reloaded.scannedAtMs, 0);
      final afterClear = makeService(const []);
      await afterClear.init();
      expect(afterClear.files, isEmpty);

      final rich = LocalAudioFile(
        track: _track('local:content://13', name: 'Rich'),
        filePath: '/music/thirteen.flac',
        format: 'flac',
        tagType: 'VorbisComments',
        bitrateKbps: 1000,
        sampleRate: 48000,
        bitDepth: 24,
        channels: 2,
        sizeBytes: 999,
        dateAddedMs: 11,
        dateModifiedMs: 22,
        scannedAtMs: 33,
        hasCover: true,
        hasLyrics: true,
        coverMime: 'image/png',
        tagError: 'note',
      );
      final roundTrip = LocalAudioFile.fromJson(rich.toJson());
      expect(roundTrip.track.id, 'local:content://13');
      expect(roundTrip.track.name, 'Rich');
      expect(roundTrip.filePath, '/music/thirteen.flac');
      expect(roundTrip.format, 'flac');
      expect(roundTrip.tagType, 'VorbisComments');
      expect(roundTrip.bitrateKbps, 1000);
      expect(roundTrip.sampleRate, 48000);
      expect(roundTrip.bitDepth, 24);
      expect(roundTrip.channels, 2);
      expect(roundTrip.sizeBytes, 999);
      expect(roundTrip.dateAddedMs, 11);
      expect(roundTrip.dateModifiedMs, 22);
      expect(roundTrip.scannedAtMs, 33);
      expect(roundTrip.hasCover, isTrue);
      expect(roundTrip.hasLyrics, isTrue);
      expect(roundTrip.coverMime, 'image/png');
      expect(roundTrip.tagError, 'note');
      expect(roundTrip.extensionLabel, 'FLAC');
    });
  });

  /* --------------------------------- Dedup -------------------------------- */

  group('LibraryDedupService', () {
    const dedup = LibraryDedupService();

    test('groups exact ISRC across sources case and punctuation insensitively',
        () {
      final a = _track('1',
          name: 'One', artists: 'A', isrc: 'US-RC1-76-07839', source: 's1');
      final b = _track('2',
          name: 'Different Name',
          artists: 'B',
          durationMs: 300000,
          isrc: 'usrc17607839',
          source: 's2');
      final c = _track('3', name: 'Unrelated', artists: 'C', source: 's1');
      final groups = dedup.findDuplicates([a, b, c]);
      expect(groups, hasLength(1));
      final group = groups.single;
      expect(group.reason, DuplicateMatchReason.isrc);
      expect(group.tracks.map((track) => track.id).toSet(), {'1', '2'});
      expect(group.isrc, 'US-RC1-76-07839');
      expect(group.reasonLabel, 'Matching ISRC');
    });

    test('groups by normalized title, primary artist and 5s duration', () {
      final a = _track('a',
          name: 'Hello, World!',
          artists: 'The Artist feat. Guest',
          durationMs: 200000);
      final b = _track('b',
          name: 'hello world', artists: 'The Artist', durationMs: 204000);
      final far = _track('far',
          name: 'hello world', artists: 'The Artist', durationMs: 300000);
      final groups = dedup.findDuplicates([a, b, far]);
      expect(groups, hasLength(1));
      expect(groups.single.reason, DuplicateMatchReason.metadata);
      expect(groups.single.tracks.map((track) => track.id).toSet(), {'a', 'b'});
      expect(groups.single.isrc, '');
      expect(groups.single.reasonLabel, 'Matching metadata');

      // 5 seconds is included, 5.001 seconds is not.
      final edgeGroups = dedup.findDuplicates([
        _track('x', name: 'Edge', artists: 'Artist', durationMs: 100000),
        _track('y', name: 'Edge', artists: 'Artist', durationMs: 105000),
      ]);
      expect(edgeGroups, hasLength(1));
      final overGroups = dedup.findDuplicates([
        _track('x', name: 'Edge', artists: 'Artist', durationMs: 100000),
        _track('z', name: 'Edge', artists: 'Artist', durationMs: 105001),
      ]);
      expect(overGroups, isEmpty);
    });

    test('uses album when durations are missing and skips duplicate ids', () {
      final a = _track('a',
          name: 'Song', artists: 'Artist', albumName: 'Album X', durationMs: 0);
      final b = _track('b',
          name: 'song',
          artists: 'Artist',
          albumName: 'album  x',
          durationMs: 0,
          source: 'other');
      final c = _track('c',
          name: 'Song', artists: 'Artist', albumName: 'Album Y', durationMs: 0);
      final groups = dedup.findDuplicates([a, b, c]);
      expect(groups, hasLength(1));
      expect(groups.single.tracks.map((track) => track.id).toSet(), {'a', 'b'});

      // The same source|id is one library item, not a duplicate.
      expect(
        dedup.findDuplicates([a, a.copyWith(name: 'Renamed copy')]),
        isEmpty,
      );
      expect(
        dedup.findDuplicates([
          a,
          a.copyWith(
              id: 'a', source: 'other', name: 'song', albumName: 'album x'),
        ]),
        isNotEmpty,
      );
    });

    test('unions ISRC and metadata links and recommends the richest copy', () {
      final a = _track('a',
          name: 'Same', artists: 'Artist', durationMs: 100000, isrc: 'AAA');
      final b = _track('b',
          name: 'Same',
          artists: 'Artist',
          durationMs: 101000,
          isrc: 'BBB',
          source: 's2');
      final c = _track('c',
          name: 'Other',
          artists: 'Someone',
          durationMs: 250000,
          isrc: 'AAA',
          source: 's3');
      final groups = dedup.findDuplicates([a, b, c]);
      expect(groups, hasLength(1));
      expect(groups.single.tracks.map((track) => track.id).toSet(),
          {'a', 'b', 'c'});
      expect(groups.single.reason, DuplicateMatchReason.metadata);

      final poor = _track('poor', name: 'Poor');
      final medium = _track('medium',
          name: 'Medium',
          images: 'https://example.com/cover.jpg',
          durationMs: 100000);
      final rich = _track('rich',
          name: 'Rich',
          images: 'https://example.com/rich.jpg',
          isrc: 'US1234567890',
          filePath: '/music/rich.flac',
          albumName: 'Album',
          genre: 'Rock',
          durationMs: 120000);
      final richGroup = DuplicateGroup(
        tracks: [poor, medium, rich],
        reason: DuplicateMatchReason.metadata,
      );
      expect(LibraryDedupService.recommendedKeepIndex(richGroup), 2);
      expect(normalizeDedupText('  Hello,   WORLD!! '), 'hello world');
      expect(normalizeIsrc('us-rc1 76-07839'), 'USRC17607839');
    });
  });

  /* ----------------------------- Smart playlists -------------------------- */

  group('SmartPlaylistService', () {
    const service = SmartPlaylistService.instance;
    final now = DateTime(2024, 1, 15).millisecondsSinceEpoch;
    final tracks = [
      _track('a',
          name: 'Alpha',
          artists: 'Artist One',
          albumName: 'Album A',
          genre: 'Rock',
          durationMs: 120000,
          explicit: true,
          releaseDate: '2020-01-01',
          albumArtist: 'AA',
          isrc: 'USABC1234567',
          source: 's'),
      _track('b',
          name: 'beta',
          artists: 'Artist Two',
          albumName: 'Album B',
          genre: 'Pop',
          durationMs: 240000,
          releaseDate: '2022',
          source: 's'),
      _track('c',
          name: 'Gamma',
          artists: 'Artist One feat. Guest',
          albumName: 'Album C',
          genre: 'Jazz',
          durationMs: 60000,
          comment: 'live',
          composer: 'Comp',
          label: 'Lbl',
          source: 's',
          filePath: '/music/gamma.flac'),
    ];
    final context = SmartPlaylistContext(
      likedIds: {'a', 'c'},
      downloadedIds: {'b'},
      localIds: {'c'},
      playStats: {
        'a': TrackPlayStat(
          playCount: 5,
          completedCount: 4,
          lastPlayedMs: now - 5 * 86400000,
        ),
        'b': TrackPlayStat(
          playCount: 2,
          completedCount: 2,
          skipCount: 1,
          lastPlayedMs: now - 20 * 86400000,
        ),
      },
      nowMs: now,
    );

    SmartPlaylist pl(
      List<SmartPlaylistRule> rules, {
      bool matchAll = true,
      String sortBy = 'title',
      bool descending = false,
      int limit = 100,
    }) =>
        SmartPlaylist(
          id: 'smart',
          name: 'Smart',
          rules: rules,
          matchAll: matchAll,
          sortBy: sortBy,
          descending: descending,
          limit: limit,
        );

    List<String> ids(List<SmartPlaylistRule> rules, {bool matchAll = true}) {
      final result = service.evaluate(
        pl(rules, matchAll: matchAll),
        tracks,
        context,
      );
      return result.map((track) => track.id).toList();
    }

    test('evaluates text, bool, number and day rules in both field styles', () {
      expect(
          ids([
            const SmartPlaylistRule(
              field: 'title',
              operator: 'contains',
              value: 'alp',
            )
          ]),
          ['a']);
      expect(
          ids([
            const SmartPlaylistRule(
              field: 'artist',
              operator: 'not_contains',
              value: 'one',
            )
          ]),
          ['b']);
      expect(
          ids([
            const SmartPlaylistRule(
              field: 'artist',
              operator: 'starts_with',
              value: 'artist one',
            )
          ]),
          ['a', 'c']);
      expect(
          ids([
            const SmartPlaylistRule(
              field: 'artist',
              operator: 'ends_with',
              value: 'two',
            )
          ]),
          ['b']);
      expect(
          ids([
            const SmartPlaylistRule(
              field: 'genre',
              operator: 'equals',
              value: 'pop',
            )
          ]),
          ['b']);
      expect(
          ids([
            const SmartPlaylistRule(
              field: 'album_artist',
              operator: 'equals',
              value: 'aa',
            )
          ]),
          ['a']);
      expect(
          ids([
            const SmartPlaylistRule(
              field: 'composer',
              operator: 'is_not_empty',
            )
          ]),
          ['c']);
      expect(
          ids([
            const SmartPlaylistRule(
              field: 'comment',
              operator: 'is_empty',
            )
          ]),
          ['a', 'b']);
      expect(
          ids([
            const SmartPlaylistRule(
              field: 'isrc',
              operator: 'equals',
              value: 'usabc1234567',
            )
          ]),
          ['a']);
      expect(
          ids([
            const SmartPlaylistRule(
              field: 'genre',
              operator: 'not_equals',
              value: 'rock',
            )
          ]),
          ['b', 'c']);

      expect(
          ids([
            const SmartPlaylistRule(
              field: 'liked',
              operator: 'is',
              value: 'true',
            )
          ]),
          ['a', 'c']);
      expect(
          ids([
            const SmartPlaylistRule(
              field: 'downloaded',
              operator: 'is',
              value: 'true',
            )
          ]),
          ['b']);
      expect(
          ids([
            const SmartPlaylistRule(
              field: 'local',
              operator: 'is',
              value: 'true',
            )
          ]),
          ['c']);
      expect(
          ids([
            const SmartPlaylistRule(
              field: 'explicit',
              operator: 'is',
              value: 'false',
            )
          ]),
          ['b', 'c']);
      expect(
          ids([
            const SmartPlaylistRule(
              field: 'isExplicit',
              operator: 'is',
              value: 'true',
            )
          ]),
          ['a']);
      expect(
          ids([
            const SmartPlaylistRule(
              field: 'liked',
              operator: 'is_not',
              value: 'true',
            )
          ]),
          ['b']);

      expect(
          ids([
            const SmartPlaylistRule(
              field: 'playCount',
              operator: 'gte',
              value: '2',
            )
          ]),
          ['a', 'b']);
      expect(
          ids([
            const SmartPlaylistRule(
              field: 'completedCount',
              operator: 'gt',
              value: '2',
            )
          ]),
          ['a']);
      expect(
          ids([
            const SmartPlaylistRule(
              field: 'skipCount',
              operator: 'eq',
              value: '1',
            )
          ]),
          ['b']);
      expect(
          ids([
            const SmartPlaylistRule(
              field: 'durationMinutes',
              operator: 'lte',
              value: '2',
            )
          ]),
          ['a', 'c']);
      expect(
          ids([
            const SmartPlaylistRule(
              field: 'duration_minutes',
              operator: 'lt',
              value: '2',
            )
          ]),
          ['c']);
      expect(
          ids([
            const SmartPlaylistRule(
              field: 'releaseYear',
              operator: 'gte',
              value: '2022',
            )
          ]),
          ['b']);
      expect(
          ids([
            const SmartPlaylistRule(
              field: 'release_year',
              operator: 'eq',
              value: '2020',
            )
          ]),
          ['a']);

      expect(
          ids([
            const SmartPlaylistRule(
              field: 'lastPlayedDays',
              operator: 'within',
              value: '10',
            )
          ]),
          ['a']);
      expect(
          ids([
            const SmartPlaylistRule(
              field: 'lastPlayedDays',
              operator: 'within',
              value: '30',
            )
          ]),
          ['a', 'b']);
      expect(
          ids([
            const SmartPlaylistRule(
              field: 'lastPlayedDays',
              operator: 'older_than',
              value: '30',
            )
          ]),
          ['c']);
      expect(
          ids([
            const SmartPlaylistRule(
              field: 'lastPlayedDays',
              operator: 'never',
            )
          ]),
          ['c']);
      expect(
          ids([
            const SmartPlaylistRule(
              field: 'lastPlayedDays',
              operator: 'played',
            )
          ]),
          ['a', 'b']);
      expect(
          ids([
            const SmartPlaylistRule(
              field: 'last_played_days',
              operator: 'older_than',
              value: '10',
            )
          ]),
          ['b', 'c']);
    });

    test('combines rules, sorts, limits and ignores unknown rules', () {
      expect(
        ids([
          const SmartPlaylistRule(
            field: 'genre',
            operator: 'contains',
            value: 'rock',
          ),
          const SmartPlaylistRule(
            field: 'liked',
            operator: 'is',
            value: 'true',
          ),
        ]),
        ['a'],
      );
      expect(
        ids([
          const SmartPlaylistRule(
            field: 'genre',
            operator: 'equals',
            value: 'rock',
          ),
          const SmartPlaylistRule(
            field: 'genre',
            operator: 'equals',
            value: 'jazz',
          ),
        ], matchAll: false),
        ['a', 'c'],
      );
      expect(ids([]), ['a', 'b', 'c']);
      expect(
        ids([
          const SmartPlaylistRule(
            field: 'unknown',
            operator: 'contains',
            value: 'x',
          )
        ]),
        isEmpty,
      );

      List<String> sorted(String sortBy,
          {bool descending = false, int limit = 100}) {
        final result = service.evaluate(
          pl(const [], sortBy: sortBy, descending: descending, limit: limit),
          tracks,
          context,
        );
        return result.map((track) => track.id).toList();
      }

      expect(sorted('title'), ['a', 'b', 'c']);
      expect(sorted('title', descending: true), ['c', 'b', 'a']);
      expect(sorted('artist'), ['a', 'c', 'b']);
      expect(sorted('playCount', descending: true), ['a', 'b', 'c']);
      expect(sorted('lastPlayed', descending: true), ['a', 'b', 'c']);
      expect(sorted('duration'), ['c', 'a', 'b']);
      expect(sorted('duration', descending: true), ['b', 'a', 'c']);
      expect(sorted('releaseDate', descending: true), ['b', 'a', 'c']);
      expect(sorted('play_count', descending: true), ['a', 'b', 'c']);
      expect(sorted('release_date', descending: true), ['b', 'a', 'c']);
      expect(sorted('title', limit: 2), ['a', 'b']);
      expect(sorted('title', limit: 0), ['a', 'b', 'c']);

      // Duplicate pool entries (same source|id) collapse to the first copy.
      final deduped = service.evaluate(
        pl(const []),
        [tracks[0], tracks[0].copyWith(name: 'Duplicate')],
        context,
      );
      expect(deduped, hasLength(1));
      expect(deduped.single.name, 'Alpha');
    });

    test('ships templates that evaluate sensibly and round-trip JSON', () {
      expect(SmartPlaylistService.templates, hasLength(8));
      expect(
        SmartPlaylistService.templates.map((template) => template.name).toSet(),
        {
          'Recently played',
          'Most played',
          'Never played',
          'Forgotten favourites',
          'Downloaded',
          'Local files',
          'Clean versions',
          'Short songs',
        },
      );
      List<String> evaluateTemplate(String name) {
        final template = SmartPlaylistService.templates
            .firstWhere((entry) => entry.name == name);
        final playlist = SmartPlaylist(
          id: name,
          name: name,
          rules: template.rules,
          matchAll: template.matchAll,
          sortBy: template.sortBy,
          descending: template.descending,
          limit: template.limit,
        );
        return service
            .evaluate(playlist, tracks, context)
            .map((track) => track.id)
            .toList();
      }

      expect(evaluateTemplate('Recently played'), ['a']);
      expect(evaluateTemplate('Most played'), ['a', 'b']);
      expect(evaluateTemplate('Never played'), ['c']);
      expect(evaluateTemplate('Forgotten favourites'), ['c']);
      expect(evaluateTemplate('Downloaded'), ['b']);
      expect(evaluateTemplate('Local files'), ['c']);
      expect(evaluateTemplate('Clean versions'), ['b', 'c']);
      expect(evaluateTemplate('Short songs'), ['c', 'a']);

      final playlist = SmartPlaylist(
        id: 'sp1',
        name: 'Favorites',
        rules: const [
          SmartPlaylistRule(field: 'liked', operator: 'is', value: 'true'),
          SmartPlaylistRule(field: 'playCount', operator: 'gte', value: '3'),
        ],
        matchAll: false,
        sortBy: 'playCount',
        descending: true,
        limit: 25,
        createdAtMs: 123456,
      );
      final decoded = SmartPlaylist.fromJson(playlist.toJson());
      expect(decoded.id, 'sp1');
      expect(decoded.name, 'Favorites');
      expect(decoded.rules, hasLength(2));
      expect(decoded.rules.first.field, 'liked');
      expect(decoded.matchAll, isFalse);
      expect(decoded.sortBy, 'playCount');
      expect(decoded.descending, isTrue);
      expect(decoded.limit, 25);
      expect(decoded.createdAtMs, 123456);

      final snake = SmartPlaylist.fromJson({
        'id': 'sp2',
        'name': 'Snake',
        'rules': [
          {'field': 'artist', 'op': 'contains', 'value': 'x'},
          {'field': '', 'operator': 'is', 'value': 'true'},
        ],
        'match_all': false,
        'sort_by': 'artist',
        'descending': true,
        'limit': 5000,
        'created_at_ms': 999,
      });
      expect(snake.rules, hasLength(1));
      expect(snake.rules.single.operator, 'contains');
      expect(snake.matchAll, isFalse);
      expect(snake.sortBy, 'artist');
      expect(snake.limit, 1000);
      expect(snake.createdAtMs, 999);
      expect(SmartPlaylist.fromJson(const {}).createdAtMs, 0);
    });
  });

  /* ------------------------------ Library stats --------------------------- */

  group('LibraryStats', () {
    test('computes totals, top tracks/artists, genres and listening time', () {
      final t1 = _track('1',
          name: 'One',
          artists: 'Alpha feat. Beta',
          albumName: 'X',
          durationMs: 200000,
          genre: 'Rock');
      final t2 = _track('2',
          name: 'Two', artists: 'Gamma', durationMs: 100000, genre: 'rock');
      final t3 = _track('3',
          name: 'Three', artists: 'Delta', durationMs: 300000, genre: 'Pop');
      final stats = LibraryStats.compute(
        libraryTracks: [t1, t2],
        liked: [t1, t2],
        recent: [t2, t1],
        downloaded: [t1],
        local: [t2, t3],
        playlistCount: 2,
        smartPlaylistCount: 3,
        playStats: {
          '1': const TrackPlayStat(
            playCount: 5,
            completedCount: 4,
            lastPlayedMs: 300,
          ),
          '2': const TrackPlayStat(
            playCount: 2,
            completedCount: 2,
            skipCount: 1,
            lastPlayedMs: 200,
          ),
          '3': const TrackPlayStat(
            skipCount: 2,
            lastPlayedMs: 100,
          ),
          '999': const TrackPlayStat(playCount: 3, completedCount: 1),
        },
      );
      expect(stats.libraryTrackCount, 2);
      expect(stats.likedCount, 2);
      expect(stats.localCount, 2);
      expect(stats.downloadedCount, 1);
      expect(stats.playlistCount, 2);
      expect(stats.smartPlaylistCount, 3);
      expect(stats.totalPlays, 10);
      expect(stats.completedPlays, 7);
      expect(stats.skipCount, 3);
      expect(stats.uniquePlayed, 4);
      expect(stats.listeningMs, 1000000);
      expect(stats.completionRate, closeTo(0.7, 0.0001));
      expect(stats.recent.map((track) => track.id), ['2', '1']);

      expect(stats.topTracks, hasLength(2));
      expect(stats.topTracks.first.track.id, '1');
      expect(stats.topTracks.first.stat.playCount, 5);
      expect(stats.topTracks.last.track.id, '2');

      expect(stats.topArtists, hasLength(3));
      expect(stats.topArtists.first.playCount, 5);
      final alpha =
          stats.topArtists.firstWhere((entry) => entry.artist == 'Alpha');
      final beta =
          stats.topArtists.firstWhere((entry) => entry.artist == 'Beta');
      final gamma =
          stats.topArtists.firstWhere((entry) => entry.artist == 'Gamma');
      expect(alpha.playCount, 5);
      expect(alpha.completedCount, 4);
      expect(alpha.trackCount, 1);
      expect(alpha.listeningMs, 800000);
      expect(beta.playCount, 5);
      expect(gamma.playCount, 2);
      expect(gamma.skipCount, 1);

      expect(stats.genres, hasLength(2));
      expect(stats.genres.first.genre, 'rock');
      expect(stats.genres.first.trackCount, 2);
      expect(stats.genres.last.genre, 'pop');
      expect(stats.genres.last.trackCount, 1);
    });

    test('limits recents and formats listening labels safely', () {
      final recent = [
        for (var i = 0; i < 12; i++)
          _track('r$i', name: 'Recent $i', durationMs: 0),
      ];
      final stats = LibraryStats.compute(
        libraryTracks: const [],
        liked: const [],
        recent: recent,
        playStats: const {},
        playlistCount: 0,
        smartPlaylistCount: 0,
      );
      expect(stats.recent, hasLength(10));
      expect(stats.recent.first.id, 'r0');
      expect(stats.completionRate, 0);
      expect(stats.topTracks, isEmpty);
      expect(stats.topArtists, isEmpty);
      expect(stats.genres, isEmpty);

      expect(const LibraryStats().listeningLabel, '0 min');
      expect(const LibraryStats(listeningMs: 30000).listeningLabel, '1 min');
      expect(
          const LibraryStats(listeningMs: 5 * 60000).listeningLabel, '5 min');
      expect(
          const LibraryStats(listeningMs: 90 * 60000).listeningLabel, '1.5 h');
      expect(
          const LibraryStats(listeningMs: 600 * 60000).listeningLabel, '10 h');
      expect(const LibraryStats(listeningMs: 48 * 3600000).listeningLabel,
          '2.0 days');
      expect(
        const LibraryStats(totalPlays: 2, completedPlays: 5).completionRate,
        1.0,
      );
    });
  });

  /* ----------------------------- Playlist transfer ------------------------ */

  group('PlaylistTransferService', () {
    final clock = DateTime(2026, 3, 4, 5, 6, 7);
    PlaylistTransferService serviceFor(Directory dir) =>
        PlaylistTransferService(
          baseDirectory: () async => dir.path,
          clock: () => clock,
        );

    test('round-trips JSON and matches known tracks by id, path or metadata',
        () {
      final dir = _tempDir();
      final service = serviceFor(dir);
      final known = [
        _track('abc',
            name: 'Song A',
            artists: 'Artist A',
            albumName: 'Album',
            durationMs: 240000,
            source: 'src',
            filePath: '/music/a.mp3',
            genre: 'Rock',
            isrc: 'US1234567890'),
        _track('def',
            name: 'Song B',
            artists: 'Artist B',
            durationMs: 180000,
            source: 'ns3-stream'),
      ];
      final playlist = UserPlaylist(
        id: 'pl1',
        name: 'Road Trip',
        tracks: [
          known[0].copyWith(name: 'Exported name'),
          known[1],
          _track('remote-1',
              name: 'Remote', artists: 'Someone', source: 'other'),
        ],
        createdAtMs: 42,
      );
      final jsonText = service.encodeJson(playlist);
      final decoded = jsonDecode(jsonText) as Map<String, dynamic>;
      expect(decoded['format'], 'ns3-playlist');
      expect(decoded['version'], 1);
      expect(decoded['exportedAtMs'], clock.millisecondsSinceEpoch);
      expect((decoded['playlist'] as Map)['name'], 'Road Trip');

      final imported = service.parseImport(jsonText, knownTracks: known);
      expect(imported.name, 'Road Trip');
      expect(imported.format, 'json');
      expect(imported.resolvedTracks, 2);
      expect(imported.unresolvedTracks, 1);
      expect(imported.tracks, hasLength(3));
      expect(imported.tracks[0].id, 'abc');
      expect(imported.tracks[0].name, 'Song A');
      expect(imported.tracks[0].genre, 'Rock');
      expect(imported.tracks[1].id, 'def');
      expect(imported.tracks[2].id, 'remote-1');
      expect(imported.summary,
          '3 tracks • 2 matched in library • 1 new/unresolved');

      // Matching by path, by metadata and preserving explicit unknown ids.
      final importText = jsonEncode({
        'playlist': {
          'name': 'Imported',
          'tracks': [
            {'name': 'Different name', 'file_path': '/music/a.mp3'},
            {
              'id': '',
              'name': 'song b',
              'artists': 'Artist B',
              'duration_ms': 183000,
            },
            {'id': 'unknown-1', 'name': 'Unknown', 'source': 'ext'},
            {'name': 'Brand New', 'artists': 'Nobody', 'source': ''},
            {'name': ''},
          ],
        },
      });
      final parsed = service.parseImport(importText, knownTracks: known);
      expect(parsed.name, 'Imported');
      expect(parsed.resolvedTracks, 2);
      expect(parsed.unresolvedTracks, 2);
      expect(parsed.tracks, hasLength(4));
      expect(parsed.tracks[0].id, 'abc');
      expect(parsed.tracks[1].id, 'def');
      expect(parsed.tracks[2].id, 'unknown-1');
      expect(parsed.tracks[2].source, 'ext');
      expect(parsed.tracks[3].id, startsWith('import:'));
      expect(parsed.tracks[3].source, 'import');

      // Raw list JSON uses the suggested name.
      final rawList = service.parseImport(
        jsonEncode([
          {'id': 'a', 'name': 'A', 'source': 's'},
        ]),
        suggestedName: 'From List',
      );
      expect(rawList.name, 'From List');
      expect(rawList.tracks.single.id, 'a');

      expect(
        () => service.parseImport('   '),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => service.parseImport('{bad json'),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => service.parseImport(jsonEncode({'name': 'No tracks'})),
        throwsA(isA<FormatException>()),
      );
      final emptyList = service.parseImport('[]');
      expect(emptyList.tracks, isEmpty);
      expect(emptyList.name, 'Imported playlist');
      expect(emptyList.warnings, ['No tracks found in playlist JSON']);
    });

    test('exports M3U8 with NS3TRACK metadata and imports M3U variants', () {
      final dir = _tempDir();
      final service = serviceFor(dir);
      final known = [
        _track('abc',
            name: 'Song A',
            artists: 'Artist A',
            durationMs: 245000,
            source: 'src',
            albumName: 'Album',
            genre: 'Rock',
            isrc: 'US1234567890'),
        _track('local:content://9',
            name: 'Local Track',
            artists: '',
            durationMs: 0,
            source: 'local',
            filePath: '/music/local song.flac'),
      ];
      final playlist = UserPlaylist(
        id: 'pl2',
        name: 'Mixed',
        tracks: [
          known[0],
          known[1],
          _track('remote-1', name: 'Remote', artists: 'Someone', source: 'ext'),
        ],
        createdAtMs: 1,
      );
      final m3u = service.encodeM3u(playlist);
      final lines = const LineSplitter().convert(m3u);
      expect(lines.first, '#EXTM3U');
      expect(lines[1], '#PLAYLIST:Mixed');
      expect(lines, contains('#EXTINF:245,Artist A - Song A'));
      expect(
          lines.where((line) => line.startsWith('#NS3TRACK:')), hasLength(3));
      expect(lines, contains('/music/local song.flac'));
      expect(lines, contains('ns3://ext/remote-1'));

      final imported = service.parseImport(m3u, knownTracks: known);
      expect(imported.name, 'Mixed');
      expect(imported.format, 'm3u');
      expect(imported.resolvedTracks, 2);
      expect(imported.unresolvedTracks, 1);
      expect(imported.tracks.map((track) => track.id),
          ['abc', 'local:content://9', 'remote-1']);

      // Without known tracks the embedded NS3TRACK metadata survives.
      final rich = service.parseImport(m3u);
      expect(rich.tracks.first.genre, 'Rock');
      expect(rich.tracks.first.isrc, 'US1234567890');
      expect(rich.tracks.first.albumName, 'Album');
      expect(rich.tracks[1].filePath, '/music/local song.flac');
      expect(rich.tracks[1].source, 'local');

      // Plain M3U8 with EXTINF and path resolves by metadata/path.
      final plain = service.parseImport(
        '#EXTM3U\n'
        '#EXTINF:245,Artist A - Song A\n'
        '/sdcard/Music/a.mp3\n'
        '#EXTINF:-1,Some Artist - New Song\n'
        '/sdcard/Music/new.mp3\n',
        knownTracks: known,
      );
      expect(plain.name, 'Imported playlist');
      expect(plain.tracks, hasLength(2));
      expect(plain.tracks.first.id, 'abc');
      expect(plain.tracks[1].name, 'New Song');
      expect(plain.tracks[1].artists, 'Some Artist');
      expect(plain.tracks[1].filePath, '/sdcard/Music/new.mp3');
      expect(plain.tracks[1].source, 'import');
      expect(plain.tracks[1].id, startsWith('import:'));

      // Malformed metadata lines warn but do not abort.
      final malformed = service.parseImport(
        '#EXTM3U\n'
        '#EXTINF:10,Artist - Track\n'
        '#NS3TRACK:not-valid-base64!!!\n'
        '/music/track.mp3\n',
      );
      expect(malformed.warnings,
          contains('Skipped malformed NS3TRACK metadata line'));
      expect(malformed.tracks, hasLength(1));
      expect(malformed.tracks.single.name, 'Track');

      // ns3:// locations alone restore source and id.
      final remote = service.parseImport('#EXTM3U\nns3://src/remote-1\n');
      expect(remote.tracks.single.id, 'remote-1');
      expect(remote.tracks.single.source, 'src');
    });

    test('writes JSON and M3U8 exports atomically and lists them', () async {
      final dir = _tempDir();
      final service = serviceFor(dir);
      final playlist = UserPlaylist(
        id: 'pl3',
        name: 'My: Road Trip!',
        tracks: [
          _track('1',
              name: 'One',
              artists: 'Artist',
              filePath: '/music/one.mp3',
              source: 'local'),
        ],
        createdAtMs: 1,
      );
      final results = await service.writeExports(playlist);
      expect(results, hasLength(2));
      expect(results[0].format, 'json');
      expect(results[1].format, 'm3u8');
      expect(results[0].savedPath, endsWith('.json'));
      expect(results[1].savedPath, endsWith('.m3u8'));
      for (final result in results) {
        final file = File(result.savedPath!);
        expect(file.existsSync(), isTrue);
        expect(file.parent.path, endsWith('playlists'));
        expect(file.parent.path, contains('exports'));
        expect(file.parent.parent.path, endsWith('exports'));
        expect(await file.readAsString(), result.content);
      }
      final files = await service.listExportFiles();
      expect(files.map((file) => file.path).toSet(),
          results.map((result) => result.savedPath).toSet());

      final onlyJson =
          await service.writeExports(playlist, json: true, m3u: false);
      expect(onlyJson, hasLength(1));
      expect(onlyJson.single.format, 'json');
      expect(await service.listExportFiles(), hasLength(2));
    });
  });

  /* --------------------------------- Backup ------------------------------- */

  group('BackupService', () {
    test('creates, parses, lists and restores merges and replacements',
        () async {
      final dir = _tempDir();
      _useStoreDirectory(dir);
      final store = LibraryStore.instance;
      await store.clear();

      final track1 =
          _track('t1', name: 'Track One', artists: 'Artist', genre: 'Rock');
      final track2 = _track('t2', name: 'Track Two', artists: 'Artist');
      final track3 = _track('t3', name: 'Track Three', artists: 'Artist');
      await store.toggleLike(track1);
      await store.toggleLike(track2);
      await store.addRecent(track1);
      await store.recordComplete(track1);
      final playlist = await store
          .createPlaylist('Road Trip', initialTracks: [track1, track2]);
      expect(playlist.name, 'Road Trip');
      final smart = await store.createSmartPlaylist(
        name: 'Favorites',
        rules: const [
          SmartPlaylistRule(field: 'liked', operator: 'is', value: 'true'),
        ],
        sortBy: 'playCount',
        descending: true,
      );
      await store.setAudioQuality('OPUS_HIGH');
      await store.setCacheLimitMb(1024);
      await store.setUseMusicBrainz(true);
      await store.setAmoledBlack(true);

      final local = LocalLibraryService(
        baseDirectory: () async => dir.path,
        listAudio: () async => [
          _row('local:content://backup1', filePath: '/music/backup1.flac'),
        ],
        readTags: (_) async =>
            const AudioTagData(title: 'Backup Local', format: 'flac'),
        clock: () => DateTime.fromMillisecondsSinceEpoch(1700000000000),
      );
      await local.scan();
      final backupLocalFile = local.files.single;

      final extDir = Directory(
        '${dir.path}${Platform.pathSeparator}extension-data'
        '${Platform.pathSeparator}ns3-stream',
      )..createSync(recursive: true);
      final settingsFile = File('${extDir.path}/settings.json')
        ..writeAsStringSync(jsonEncode({'region': 'IN', 'quality': 'high'}));
      File('${extDir.path}/secrets.json')
          .writeAsStringSync(jsonEncode({'apiKey': 'TOP-SECRET'}));
      File('${extDir.path}/ns3.log').writeAsStringSync('extension log line\n');

      final downloadsFile = File('${dir.path}/downloads.json')
        ..writeAsStringSync(jsonEncode({
          'version': 1,
          'entries': [
            {
              'track': {
                'id': 'dl1',
                'name': 'Offline One',
                'source': 'src',
              },
              'status': 'completed',
            },
          ],
        }));

      var now = DateTime(2026, 1, 2, 3, 4, 5);
      final service = BackupService(
        baseDirectory: () async => dir.path,
        store: store,
        localLibrary: local,
        downloadsManager: null,
        includeDefaultDownloadsManager: false,
        clock: () => now,
      );

      final summary = await service.createBackup();
      expect(summary.fileName, 'ns3-backup-20260102-030405.json');
      expect(
        summary.path,
        '${dir.path}${Platform.pathSeparator}backups'
        '${Platform.pathSeparator}ns3-backup-20260102-030405.json',
      );
      expect(File(summary.path).existsSync(), isTrue);
      expect(summary.bytes, File(summary.path).lengthSync());
      expect(summary.createdAtMs, now.millisecondsSinceEpoch);
      expect(summary.trackCount, 2);
      expect(summary.playlistCount, 1);
      expect(summary.smartPlaylistCount, 1);
      expect(summary.downloadEntries, 1);
      expect(summary.localFiles, 1);
      expect(summary.extensionSettings, ['ns3-stream']);
      expect(
        summary.summaryLabel,
        '2 liked • 1 playlists • 1 smart • 1 offline entries • 1 local files',
      );

      final backupText = await File(summary.path).readAsString();
      expect(backupText.contains('TOP-SECRET'), isFalse);
      expect(backupText.contains('extension log line'), isFalse);
      final payload = jsonDecode(backupText) as Map<String, dynamic>;
      expect(payload['format'], 'ns3-backup');
      expect(payload['version'], 1);
      expect(payload['appVersion'], '1.0.0');
      expect(payload['createdAtMs'], now.millisecondsSinceEpoch);
      expect((payload['library'] as Map)['smartPlaylists'], hasLength(1));
      expect((payload['extensionSettings'] as Map)['ns3-stream'],
          {'region': 'IN', 'quality': 'high'});
      expect(payload['localLibrary'], isNotNull);
      expect(payload['downloads'], hasLength(1));

      final parsed = service.parseBackup(backupText);
      expect(parsed.version, 1);
      expect(parsed.createdAtMs, now.millisecondsSinceEpoch);
      expect(parsed.library['smartPlaylists'], hasLength(1));
      expect(parsed.downloads, hasLength(1));
      expect(parsed.localLibrary, isNotNull);
      expect(parsed.extensionSettings.keys, ['ns3-stream']);
      expect(parsed.extensionSettings['ns3-stream'],
          {'region': 'IN', 'quality': 'high'});

      now = now.add(const Duration(seconds: 1));
      final secondText = await service.captureBackupText();
      expect(secondText, contains('"format": "ns3-backup"'));
      final backups = await service.listBackups();
      expect(backups, hasLength(2));
      expect(backups.map((info) => info.name).toSet(), {
        'ns3-backup-20260102-030405.json',
        'ns3-backup-20260102-030406.json',
      });
      expect(backups.any((info) => info.bytes > 0), isTrue);

      // Mutate state to exercise merge restore.
      await store.clear();
      await store.toggleLike(track3);
      await store.createPlaylist('Extra', initialTracks: [track2]);
      await store.createSmartPlaylist(name: 'Extra Smart');
      await store.setAudioQuality('BEST');
      await store.setUseMusicBrainz(false);
      await local.importData({
        'version': 1,
        'scannedAtMs': 1700000005000,
        'files': [
          LocalAudioFile(
            track: _track('local:content://extra', name: 'Extra Local'),
            filePath: '/music/extra.flac',
          ).toJson(),
        ],
      }, merge: true);
      settingsFile.writeAsStringSync(
        jsonEncode({'region': 'US', 'theme': 'dark'}),
      );
      downloadsFile.writeAsStringSync(jsonEncode({
        'version': 1,
        'entries': [
          {
            'track': {'id': 'extra-dl', 'name': 'Extra', 'source': 'src'},
            'status': 'completed',
          },
        ],
      }));

      final merged = await service.restoreBackup(backupText, merge: true);
      expect(merged.libraryRestored, isTrue);
      expect(merged.downloadEntries, 2);
      expect(merged.localFiles, 1);
      expect(merged.extensionSettings, ['ns3-stream']);
      expect(merged.warnings, isEmpty);
      expect(merged.summary, contains('library restored'));
      expect(store.liked.map((track) => track.id).toSet(), {'t1', 't2', 't3'});
      expect(
          store.playlists.map((pl) => pl.name).toSet(), {'Extra', 'Road Trip'});
      expect(store.smartPlaylists.map((pl) => pl.name).toSet(),
          {'Extra Smart', 'Favorites'});
      expect(store.smartPlaylistById(smart.id)?.name, 'Favorites');
      expect(store.playStats['t1']?.completedCount, 1);
      expect(store.audioQuality, 'BEST');
      expect(store.useMusicBrainz, isFalse);
      expect(local.tracks.map((track) => track.id).toSet(),
          {'local:content://backup1', 'local:content://extra'});
      expect(jsonDecode(settingsFile.readAsStringSync()), {
        'region': 'IN',
        'quality': 'high',
        'theme': 'dark',
      });
      final mergedDownloads = (jsonDecode(downloadsFile.readAsStringSync())
          as Map)['entries'] as List;
      expect(
        mergedDownloads.map((entry) => (entry as Map)['track']['id']).toSet(),
        {'dl1', 'extra-dl'},
      );

      // Replace restore overwrites library, local library, downloads, settings.
      final replaced = await service.restoreBackup(backupText, merge: false);
      expect(replaced.libraryRestored, isTrue);
      expect(replaced.downloadEntries, 1);
      expect(replaced.localFiles, 1);
      expect(replaced.extensionSettings, ['ns3-stream']);
      expect(replaced.summary, contains('1 offline entries'));
      expect(store.liked.map((track) => track.id).toSet(), {'t1', 't2'});
      expect(store.playlists.map((pl) => pl.name).toList(), ['Road Trip']);
      expect(store.smartPlaylists.map((pl) => pl.name).toList(), ['Favorites']);
      expect(store.audioQuality, 'OPUS_HIGH');
      expect(store.cacheLimitMb, 1024);
      expect(store.useMusicBrainz, isTrue);
      expect(store.amoledBlack, isTrue);
      expect(local.tracks.map((track) => track.id).toList(),
          ['local:content://backup1']);
      expect(jsonDecode(settingsFile.readAsStringSync()),
          {'region': 'IN', 'quality': 'high'});
      final replacedDownloads = (jsonDecode(downloadsFile.readAsStringSync())
          as Map)['entries'] as List;
      expect(replacedDownloads, hasLength(1));
      expect((replacedDownloads.single as Map)['track']['id'], 'dl1');
      expect(store.exportData()['liked'], hasLength(2));

      // Local index file was persisted by restore.
      final reloadedLocal = LocalLibraryService(
        baseDirectory: () async => dir.path,
        listAudio: () async => const [],
        readTags: (_) async => const AudioTagData(),
      );
      await reloadedLocal.init();
      expect(reloadedLocal.tracks.single.id, 'local:content://backup1');
      expect(backupLocalFile.track.id, 'local:content://backup1');
    });

    test('restores offline entries through DownloadsManager and pauses active',
        () async {
      final dir = _tempDir();
      _useStoreDirectory(dir);
      final store = LibraryStore.instance;
      await store.clear();
      final local = LocalLibraryService(
        baseDirectory: () async => dir.path,
        listAudio: () async => const [],
        readTags: (_) async => const AudioTagData(),
      );
      await local.init();
      final manager = DownloadsManager.test(
        baseDirectory: dir.path,
        resolver: (_, __) async => throw StateError('network must not be used'),
      );
      addTearDown(manager.dispose);
      final backup = BackupService(
        baseDirectory: () async => dir.path,
        store: store,
        localLibrary: local,
        downloadsManager: manager,
        clock: () => DateTime(2026, 4, 5, 6, 7, 8),
      );
      final completed = DownloadEntry(
        track: _track('done', name: 'Done', source: 'src'),
        status: DownloadStatus.completed,
        progress: 1,
        bytes: 100,
        totalBytes: 100,
        localFile: 'audio.flac',
      ).toJson();
      final downloading = DownloadEntry(
        track: _track('active', name: 'Active', source: 'src'),
        status: DownloadStatus.downloading,
        progress: 0.4,
        bytes: 40,
        totalBytes: 100,
        error: 'old',
      ).toJson();
      final queued = DownloadEntry(
        track: _track('queued', name: 'Queued', source: 'src'),
        status: DownloadStatus.queued,
      ).toJson();
      final text = jsonEncode({
        'format': 'ns3-backup',
        'version': 1,
        'library': <String, dynamic>{},
        'downloads': [completed, downloading, queued],
      });

      final restored = await backup.restoreBackup(text, merge: false);
      expect(restored.downloadEntries, 3);
      expect(restored.warnings, isEmpty);
      expect(completed['status'], 'completed');
      final activeKey = DownloadsManager.keyFor('active', source: 'src');
      final active = manager.entryForKey(activeKey)!;
      expect(active.status, DownloadStatus.paused);
      expect(active.progress, 0);
      expect(active.bytes, 0);
      expect(active.totalBytes, isNull);
      expect(active.error, isEmpty);
      final queuedKey = DownloadsManager.keyFor('queued', source: 'src');
      expect(manager.entryForKey(queuedKey)!.status, DownloadStatus.paused);
      expect(
        manager
            .entryForKey(DownloadsManager.keyFor('done', source: 'src'))!
            .status,
        DownloadStatus.completed,
      );
      final saved = jsonDecode(
        await File('${dir.path}/downloads.json').readAsString(),
      ) as Map<String, dynamic>;
      expect(saved['entries'], hasLength(3));

      // Merge keeps existing entries and adds only missing ones.
      final extraText = jsonEncode({
        'format': 'ns3-backup',
        'version': 1,
        'library': <String, dynamic>{},
        'downloads': [
          completed,
          DownloadEntry(
            track: _track('merged', name: 'Merged', source: 'src'),
            status: DownloadStatus.failed,
            error: 'boom',
          ).toJson(),
        ],
      });
      final merged = await backup.restoreBackup(extraText, merge: true);
      expect(merged.downloadEntries, 4);
      expect(
        manager
            .entryForKey(
              DownloadsManager.keyFor('merged', source: 'src'),
            )!
            .status,
        DownloadStatus.failed,
      );
      expect(
        await manager.restoreBackupEntries(const [], merge: false),
        0,
      );
      expect(manager.entries, isEmpty);
    });

    test('validates backups and supports optional content flags', () async {
      final dir = _tempDir();
      _useStoreDirectory(dir);
      final store = LibraryStore.instance;
      await store.clear();
      final local = LocalLibraryService(
        baseDirectory: () async => dir.path,
        listAudio: () async => const [],
        readTags: (_) async => const AudioTagData(),
      );
      await local.init();
      final service = BackupService(
        baseDirectory: () async => dir.path,
        store: store,
        localLibrary: local,
        downloadsManager: null,
        includeDefaultDownloadsManager: false,
        clock: () => DateTime(2026, 2, 3, 4, 5, 6),
      );

      final summary = await service.createBackup(
        includeDownloads: false,
        includeLocalLibrary: false,
        includeExtensionSettings: false,
        saveToFile: false,
      );
      expect(summary.path, startsWith('memory://ns3-backup-'));
      expect(summary.fileName, 'ns3-backup-20260203-040506.json');
      expect(summary.downloadEntries, 0);
      expect(summary.localFiles, 0);
      expect(summary.extensionSettings, isEmpty);
      expect(await service.listBackups(), isEmpty);

      final text = await service.captureBackupText(
        includeDownloads: false,
        includeLocalLibrary: false,
        includeExtensionSettings: false,
      );
      final payload = jsonDecode(text) as Map<String, dynamic>;
      expect(payload.containsKey('localLibrary'), isFalse);
      expect(payload.containsKey('extensionSettings'), isFalse);
      expect(payload['downloads'], isEmpty);

      expect(() => service.parseBackup('   '), throwsA(isA<FormatException>()));
      expect(
          () => service.parseBackup('{bad'), throwsA(isA<FormatException>()));
      expect(() => service.parseBackup('[]'), throwsA(isA<FormatException>()));
      expect(
        () => service.parseBackup(jsonEncode({
          'format': 'other',
          'version': 1,
          'library': {},
        })),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => service.parseBackup(jsonEncode({
          'format': 'ns3-backup',
          'version': 2,
          'library': {},
        })),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => service.parseBackup(jsonEncode({
          'format': 'ns3-backup',
          'version': 1,
          'library': 'nope',
        })),
        throwsA(isA<FormatException>()),
      );

      final unsafe = service.parseBackup(jsonEncode({
        'format': 'ns3-backup',
        'version': 1,
        'library': <String, dynamic>{},
        'extensionSettings': {
          '../evil': {'x': 1},
          'bad/name': {'x': 2},
          'ok': {'y': 3},
          'not-map': 'value',
        },
      }));
      expect(unsafe.extensionSettings.keys, ['ok']);
      expect(unsafe.extensionSettings['ok'], {'y': 3});
      expect(unsafe.downloads, isEmpty);
      expect(unsafe.localLibrary, isNull);

      final result = await service.restoreBackup(
        jsonEncode({
          'format': 'ns3-backup',
          'version': 1,
          'library': {
            'liked': [
              _track('only', name: 'Only').toJson(),
            ],
          },
        }),
        restoreDownloads: false,
        restoreLocalLibrary: false,
        restoreExtensionSettings: false,
      );
      expect(result.downloadEntries, 0);
      expect(result.localFiles, 0);
      expect(result.extensionSettings, isEmpty);
      expect(store.liked.map((track) => track.id), ['only']);
    });
  });

  /* ------------------------------- Library store -------------------------- */

  group('LibraryStore P3 data', () {
    test('manages smart playlists, track updates, removals and restore data',
        () async {
      final dir = _tempDir();
      _useStoreDirectory(dir);
      final store = LibraryStore.instance;
      await store.clear();

      final smart = await store.createSmartPlaylist(
        name: '  Favorites  ',
        rules: const [
          SmartPlaylistRule(field: 'liked', operator: 'is', value: 'true'),
        ],
        matchAll: false,
        sortBy: 'playCount',
        descending: true,
        limit: 5000,
      );
      expect(smart.id, startsWith('smart_'));
      expect(smart.name, 'Favorites');
      expect(smart.matchAll, isFalse);
      expect(smart.limit, 1000);
      expect(store.smartPlaylists, hasLength(1));
      expect(store.smartPlaylistById(smart.id)?.name, 'Favorites');
      expect(store.smartPlaylistById('missing'), isNull);

      final updated = smart.copyWith(name: 'Top', limit: 25);
      await store.updateSmartPlaylist(updated);
      expect(store.smartPlaylistById(smart.id)?.name, 'Top');
      expect(store.smartPlaylistById(smart.id)?.limit, 25);
      await store.updateSmartPlaylist(
        const SmartPlaylist(id: 'missing', name: 'Nope'),
      );
      expect(store.smartPlaylists, hasLength(1));

      final t1 = _track('t1', name: 'One', artists: 'Artist');
      final t2 = _track('t2', name: 'Two', artists: 'Artist');
      await store.toggleLike(t1);
      await store.addRecent(t1);
      final playlist =
          await store.createPlaylist('Mix', initialTracks: [t1, t2]);
      await store.recordComplete(t1);
      expect(store.playStats['t1']?.playCount, 1);
      expect(store.playStats['t1']?.completedCount, 1);

      // Merge updates only fill missing fields.
      final enriched = t1.copyWith(
        genre: 'Jazz',
        images: 'https://example.com/cover.jpg',
        isrc: 'USABC1234567',
        metadataSources: const {'genre': 'provider'},
      );
      await store.updateTrack(enriched);
      expect(store.liked.single.genre, 'Jazz');
      expect(store.recent.single.isrc, 'USABC1234567');
      final mix = store.playlistById(playlist.id)!;
      expect(mix.tracks.first.genre, 'Jazz');
      expect(mix.tracks.first.images, 'https://example.com/cover.jpg');
      expect(mix.tracks.first.metadataSources['genre'], 'provider');

      // Overwrite replaces existing values across every copy.
      final replaced = _track('t1', name: 'Renamed', artists: 'New Artist');
      await store.updateTrack(replaced, overwrite: true);
      expect(store.liked.single.name, 'Renamed');
      expect(store.liked.single.artists, 'New Artist');
      expect(store.liked.single.genre, '');
      expect(store.recent.single.name, 'Renamed');
      expect(store.playlistById(playlist.id)!.tracks.first.name, 'Renamed');
      expect(store.playlistById(playlist.id)!.tracks.last.name, 'Two');

      // Removing tracks clears references but keeps smart playlist rules.
      await store.removeTracks({'t1'});
      expect(store.liked, isEmpty);
      expect(store.recent, isEmpty);
      expect(store.playlistById(playlist.id)!.tracks.map((track) => track.id),
          ['t2']);
      expect(store.smartPlaylists, hasLength(1));
      await store.removeTracks({'missing'});
      expect(store.playlistById(playlist.id)!.tracks, hasLength(1));

      final backup = store.exportData();
      expect(backup['smartPlaylists'], hasLength(1));
      expect((backup['playStats'] as Map)['t1'], isNotNull);

      // Merge restore adds missing data without clobbering current entries.
      await store.clear();
      final t3 = _track('t3', name: 'Three');
      await store.toggleLike(t3);
      await store.restoreData(backup, merge: true);
      expect(store.liked.any((track) => track.id == 't3'), isTrue);
      expect(store.playlists.map((pl) => pl.id), [playlist.id]);
      expect(store.smartPlaylists.map((pl) => pl.id), [smart.id]);
      expect(store.playStats['t1']?.completedCount, 1);

      // Replace restore overwrites current state.
      await store.restoreData(
        {
          'liked': [t1.toJson()],
          'smartPlaylists': [updated.toJson()],
        },
        merge: false,
      );
      expect(store.liked.map((track) => track.id), ['t1']);
      expect(store.playlists, isEmpty);
      expect(store.recent, isEmpty);
      expect(store.playStats, isEmpty);
      expect(store.smartPlaylists.single.name, 'Top');

      await store.deleteSmartPlaylist(updated.id);
      expect(store.smartPlaylists, isEmpty);
      await store.deleteSmartPlaylist('missing');
    });
  });

  /* --------------------------- Extension health --------------------------- */

  group('Extension health and diagnostics', () {
    test('builds health entries for ok, degraded, disabled and failed', () {
      final healthy = _FakeInfo(
        _record('ext-healthy', enabled: true),
        loaded: true,
      );
      final degraded = _FakeInfo(
        _record(
          'ext-degraded',
          enabled: true,
          displayName: 'Degraded Ext',
          version: '2.0.0',
          trust: 'signed',
          source: 'registry',
          types: ['metadata_provider', 'lyrics_provider'],
        ),
        loaded: true,
      );
      final disabled = _FakeInfo(
        _record('ext-disabled', enabled: false),
        loaded: false,
      );
      final failedLoad = _FakeInfo(
        _record('ext-failed', enabled: true),
        loaded: false,
        loadError: 'runtime feature unsupported',
      );
      final startupFailed = _FakeInfo(
        _record('ext-startup', enabled: true),
        loaded: true,
      );
      final report = buildExtensionHealthReport(
        extensions: [
          startupFailed,
          failedLoad,
          disabled,
          degraded,
          healthy,
        ],
        startupErrors: {
          'ext-startup': 'package signature invalid',
          'ghost': 'bundled package missing',
        },
        openCircuits: const [
          ProviderCircuitInfo(
            capability: 'metadata_provider',
            provider: 'ext-degraded',
            consecutiveFailures: 3,
            remaining: Duration(seconds: 10),
          ),
          ProviderCircuitInfo(
            capability: 'lyrics_provider',
            provider: 'ext-degraded',
            consecutiveFailures: 3,
            remaining: Duration(seconds: 5),
          ),
          ProviderCircuitInfo(
            capability: 'stream_provider',
            provider: 'not-installed',
            consecutiveFailures: 3,
            remaining: Duration(seconds: 1),
          ),
        ],
        unsupportedMethodCounts: const {
          'ext-degraded': 2,
          'ext-healthy': 1,
        },
        generatedAtMs: 555,
      );
      expect(report.generatedAtMs, 555);
      expect(
        report.entries.map((entry) => entry.name).toList(),
        [
          'ext-degraded',
          'ext-disabled',
          'ext-failed',
          'ext-healthy',
          'ext-startup',
          'ghost',
        ],
      );
      expect(report.healthyCount, 1);
      expect(report.degradedCount, 1);
      expect(report.disabledCount, 1);
      expect(report.failedCount, 3);
      expect(report.hasIssues, isTrue);
      expect(report.openCircuitCount, 2);
      expect(report.issueEntries.map((entry) => entry.name).toSet(),
          {'ext-degraded', 'ext-failed', 'ext-startup', 'ghost'});
      expect(
        report.summaryLabel,
        '1 healthy • 1 degraded • 3 failed • 1 disabled',
      );

      final degradedEntry =
          report.entries.firstWhere((entry) => entry.name == 'ext-degraded');
      expect(degradedEntry.status, ExtensionHealthStatus.degraded);
      expect(degradedEntry.status.label, 'Degraded');
      expect(degradedEntry.displayName, 'Degraded Ext');
      expect(degradedEntry.version, '2.0.0');
      expect(degradedEntry.trust, 'signed');
      expect(degradedEntry.source, 'registry');
      expect(degradedEntry.providerTypes,
          ['metadata_provider', 'lyrics_provider']);
      expect(degradedEntry.openCapabilities,
          ['metadata_provider', 'lyrics_provider']);
      expect(degradedEntry.unsupportedMethodCount, 2);
      expect(
          degradedEntry.longestCircuitRemaining, const Duration(seconds: 10));
      expect(degradedEntry.hasIssues, isTrue);
      expect(degradedEntry.statusDetail,
          contains('Circuit open for metadata, lyrics'));
      expect(degradedEntry.statusDetail, contains('retry in 10s'));
      expect(degradedEntry.errorText, '');

      final healthyEntry =
          report.entries.firstWhere((entry) => entry.name == 'ext-healthy');
      expect(healthyEntry.status, ExtensionHealthStatus.healthy);
      expect(healthyEntry.status.label, 'Healthy');
      expect(healthyEntry.statusDetail, 'Loaded and responding');
      expect(healthyEntry.unsupportedMethodCount, 1);
      expect(healthyEntry.hasIssues, isFalse);

      final disabledEntry =
          report.entries.firstWhere((entry) => entry.name == 'ext-disabled');
      expect(disabledEntry.status, ExtensionHealthStatus.disabled);
      expect(disabledEntry.statusDetail, 'Disabled');
      expect(disabledEntry.hasIssues, isFalse);

      final failedEntry =
          report.entries.firstWhere((entry) => entry.name == 'ext-failed');
      expect(failedEntry.status, ExtensionHealthStatus.failed);
      expect(failedEntry.errorText, 'runtime feature unsupported');
      expect(failedEntry.statusDetail, 'runtime feature unsupported');
      expect(failedEntry.hasIssues, isTrue);

      final startupEntry =
          report.entries.firstWhere((entry) => entry.name == 'ext-startup');
      expect(startupEntry.status, ExtensionHealthStatus.failed);
      expect(startupEntry.errorText, 'package signature invalid');

      final ghost = report.entries.firstWhere((entry) => entry.name == 'ghost');
      expect(ghost.status, ExtensionHealthStatus.failed);
      expect(ghost.enabled, isFalse);
      expect(ghost.loaded, isFalse);
      expect(ghost.statusDetail, 'bundled package missing');

      expect(report.startupErrors.length, 2);
      final empty = buildExtensionHealthReport(
        extensions: const [],
        generatedAtMs: 1,
      );
      expect(empty.summaryLabel, 'No extensions installed');
      expect(empty.hasIssues, isFalse);
      expect(empty.entries, isEmpty);

      const manualDegraded = ExtensionHealthEntry(
        name: 'x',
        displayName: 'X',
        status: ExtensionHealthStatus.degraded,
      );
      expect(manualDegraded.statusDetail, 'Circuit open for provider errors');
      const manualFailed = ExtensionHealthEntry(
        name: 'y',
        displayName: 'Y',
        status: ExtensionHealthStatus.failed,
      );
      expect(manualFailed.statusDetail, 'Failed to load');
      expect(manualFailed.errorText, '');
    });

    test('tracks provider circuits, unsupported methods and resets', () async {
      var now = DateTime(2026, 1, 1, 12);
      final candidates = <String, List<String>>{
        'metadata_provider': ['p1', 'p2'],
        'lyrics_provider': ['p1'],
      };
      final calls = <String>[];
      Object? Function(String provider, String method)? handler;
      final router = ProviderRouter(
        candidatesFor: (capability, source) =>
            candidates[capability] ?? const [],
        invoke: (provider, method, args) async {
          calls.add('$provider.$method');
          return handler!(provider, method);
        },
        failureThreshold: 2,
        cooldown: const Duration(seconds: 30),
        clock: () => now,
      );

      handler = (provider, method) {
        if (provider == 'p1') throw Exception('p1 down');
        return {'id': 'ok', 'name': 'Noted'};
      };
      for (var i = 0; i < 2; i++) {
        final fallback =
            await router.call('metadata_provider', 'getTrack', args: [1]);
        expect(fallback.provider, 'p2');
        expect(fallback.attempts, ['p1', 'p2']);
      }
      expect(router.isCircuitOpen('metadata_provider', 'p1'), isTrue);
      expect(router.openCircuits(), hasLength(1));
      final circuit = router.openCircuits().single;
      expect(circuit.capability, 'metadata_provider');
      expect(circuit.provider, 'p1');
      expect(circuit.consecutiveFailures, 2);
      expect(circuit.remaining, const Duration(seconds: 30));

      // Open circuit is skipped; p2 is used directly.
      calls.clear();
      final succeeded = await router.call('metadata_provider', 'getTrack');
      expect(succeeded.provider, 'p2');
      expect(succeeded.attempts, ['p2']);
      expect(succeeded.value, isA<Map>());
      expect((succeeded.value as Map)['source'], 'p2');
      expect(calls, ['p2.getTrack']);

      // Cooldown expiry closes the circuit.
      now = now.add(const Duration(seconds: 31));
      expect(router.openCircuits(), isEmpty);
      expect(router.isCircuitOpen('metadata_provider', 'p1'), isFalse);

      // Unsupported methods are cached and skipped without opening a circuit.
      candidates['lyrics_provider'] = ['p1', 'p2'];
      handler = (provider, method) {
        if (provider == 'p1') {
          throw Exception('function not registered: fetchLyrics');
        }
        return {'lyrics': 'ok'};
      };
      calls.clear();
      final first = await router.call('lyrics_provider', 'fetchLyrics');
      expect(first.provider, 'p2');
      expect(first.attempts, ['p1', 'p2']);
      expect(router.unsupportedMethodCountFor('p1'), 1);
      expect(router.unsupportedMethodCountFor('p2'), 0);
      expect(router.openCircuits(), isEmpty);
      expect(isUnsupportedMethodError('method not found: x'), isTrue);
      expect(isUnsupportedMethodError('network timeout'), isFalse);
      calls.clear();
      await router.call('lyrics_provider', 'fetchLyrics');
      expect(calls, ['p2.fetchLyrics']);

      router.resetProvider('p1');
      expect(router.unsupportedMethodCountFor('p1'), 0);
      await router.call('lyrics_provider', 'fetchLyrics');
      expect(calls, ['p2.fetchLyrics', 'p1.fetchLyrics', 'p2.fetchLyrics']);

      // Exhausting every candidate throws with collected failures.
      expect(
        () => router.call('missing_capability', 'x'),
        throwsA(isA<Exception>()),
      );
      candidates['only_fail'] = ['p1'];
      handler = (provider, method) => {'success': false, 'error': 'nope'};
      final structured = await router.call('only_fail', 'x');
      expect(structured.value, isA<Map>());
      expect((structured.value as Map)['success'], false);

      router.resetAll();
      expect(router.openCircuits(), isEmpty);
      expect(router.unsupportedMethodCountFor('p1'), 0);
    });

    test('wires health report and resets through BackendClient and manager',
        () async {
      var now = DateTime(2026, 1, 1, 12);
      final router = ProviderRouter(
        candidatesFor: (capability, source) => const ['ext-a'],
        invoke: (provider, method, args) async {
          if (method == 'unsupported') {
            throw Exception('not a function');
          }
          throw Exception('provider down');
        },
        failureThreshold: 2,
        cooldown: const Duration(seconds: 30),
        clock: () => now,
      );
      for (var i = 0; i < 2; i++) {
        try {
          await router.call('metadata_provider', 'getTrack');
        } catch (_) {}
      }
      try {
        await router.call('lyrics_provider', 'unsupported');
      } catch (_) {}
      expect(router.openCircuits(), hasLength(1));
      expect(router.unsupportedMethodCountFor('ext-a'), 1);

      final infos = [
        _FakeInfo(_record('ext-a', enabled: true), loaded: true),
        _FakeInfo(_record('ext-b', enabled: true), loaded: true),
      ];
      final manager = _FakeHealthManager(
        infos: infos,
        router: router,
        startup: const {'ghost': 'failed at startup'},
      );
      final client = BackendClient.fromManager(manager);
      final health = client.healthReport;
      expect(health.degradedCount, 1);
      expect(health.healthyCount, 1);
      expect(health.failedCount, 1);
      expect(health.openCircuitCount, 1);
      final a = health.entries.firstWhere((entry) => entry.name == 'ext-a');
      expect(a.status, ExtensionHealthStatus.degraded);
      expect(a.openCapabilities, ['metadata_provider']);
      expect(a.unsupportedMethodCount, 1);
      final b = health.entries.firstWhere((entry) => entry.name == 'ext-b');
      expect(b.status, ExtensionHealthStatus.healthy);
      final ghost = health.entries.firstWhere((entry) => entry.name == 'ghost');
      expect(ghost.status, ExtensionHealthStatus.failed);
      expect(ghost.errorText, 'failed at startup');

      await client.retryFailedExtensions();
      expect(manager.retryCalls, 1);
      client.resetProviderHealth(provider: 'ext-a');
      client.resetProviderHealth();
      expect(manager.resetCalls, ['ext-a', null]);
      expect(client.startupErrors, {'ghost': 'failed at startup'});
      expect(client.extensions.length, 2);
      expect(client.extensionInfo('ext-a')?.name, 'ext-a');

      // Real manager resets its own provider router.
      final real = _RouterManager();
      for (var i = 0; i < 3; i++) {
        try {
          await real.providerRouter.call(
            'metadata_provider',
            'getTrack',
            source: 'ext-a',
          );
        } catch (_) {}
      }
      expect(real.providerRouter.openCircuits(), isNotEmpty);
      real.resetProviderHealth(provider: 'ext-a');
      expect(real.providerRouter.openCircuits(), isEmpty);
      for (var i = 0; i < 3; i++) {
        try {
          await real.providerRouter.call(
            'metadata_provider',
            'getTrack',
            source: 'ext-a',
          );
        } catch (_) {}
      }
      expect(real.providerRouter.openCircuits(), isNotEmpty);
      await real.retryFailedExtensions();
      expect(real.providerRouter.openCircuits(), isEmpty);
      expect(real.extensions, isEmpty);
    });

    test('AppLog discovers, reads, exports and clears extension logs',
        () async {
      final dir = _tempDir();
      const channel = MethodChannel('com.music.ns3/paths');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'filesDir') return dir.path;
        return null;
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      final logsDir = Directory('${dir.path}/logs')
        ..createSync(recursive: true);
      File('${logsDir.path}/ns3-app.log').writeAsStringSync(
        '2026-01-01 10:00:00.123 INFO  [preexisting] hello-file\n',
      );
      Directory('${dir.path}/extension-data').createSync(recursive: true);
      for (final entry in {
        'ns3-stream': 'stream line\nsecond stream line\n',
        'ns3-amazon-music': 'amazon line\n',
      }.entries) {
        final folder = Directory('${dir.path}/extension-data/${entry.key}')
          ..createSync(recursive: true);
        File('${folder.path}/ns3.log').writeAsStringSync(entry.value);
      }
      final big = Directory('${dir.path}/extension-data/ns3-big')
        ..createSync(recursive: true);
      File('${big.path}/ns3.log').writeAsStringSync('${'A' * 300000}END');

      final log = AppLog.instance;
      await log.init();
      expect(log.ready, isTrue);
      expect(log.dataRoot, '${dir.path}/extension-data');
      expect(log.extensionLogPath,
          '${dir.path}/extension-data/ns3-stream/ns3.log');

      final appText = await log.readAppLog();
      expect(appText, contains('hello-file'));
      final discovered = await log.listExtensionLogs();
      expect(
        discovered.map((entry) => entry.extension).toList(),
        ['ns3-amazon-music', 'ns3-big', 'ns3-stream'],
      );
      final streamInfo =
          discovered.firstWhere((entry) => entry.extension == 'ns3-stream');
      expect(streamInfo.path, endsWith('ns3-stream/ns3.log'));
      expect(streamInfo.bytes, 'stream line\nsecond stream line\n'.length);
      expect(streamInfo.modifiedAtMs, greaterThan(0));

      expect(await log.readExtensionLogFor('ns3-stream'),
          'stream line\nsecond stream line\n');
      expect(await log.readExtensionLogFor('missing'), '');
      expect(await log.readExtensionLogFor('../escape'), '');
      expect(await log.readExtensionLog(), 'stream line\nsecond stream line\n');
      final bigText = await log.readExtensionLogFor('ns3-big');
      expect(bigText, startsWith('… (older lines truncated)'));
      expect(bigText, endsWith('END'));
      expect(bigText.length, lessThan(300000));

      final exported = await log.exportText();
      expect(exported, contains('==== ns3 APP LOG ===='));
      expect(exported, contains('hello-file'));
      expect(exported, contains('==== EXTENSION LOG (ns3-stream) ===='));
      expect(exported, contains('stream line'));
      expect(exported, contains('==== EXTENSION LOG (ns3-amazon-music) ===='));
      expect(exported, contains('amazon line'));

      // Fallback to the first sorted log when ns3-stream is gone.
      File('${dir.path}/extension-data/ns3-stream/ns3.log').deleteSync();
      expect(await log.readExtensionLog(), 'amazon line\n');
      final afterDelete = await log.listExtensionLogs();
      expect(afterDelete.map((entry) => entry.extension),
          ['ns3-amazon-music', 'ns3-big']);

      log.info('p3', 'in-memory entry');
      log.native('warning', 'native message');
      expect(log.entries.last.level, 'warn');
      expect(log.entries.last.tag, 'native');
      expect(log.entries.last.message, 'native message');

      await log.clear();
      expect(log.entries, isEmpty);
      expect(await log.readAppLog(), '');
      expect(await log.readExtensionLogFor('ns3-amazon-music'), '');
      expect(await log.readExtensionLogFor('ns3-big'), '');
      expect((await log.listExtensionLogs()).every((entry) => entry.bytes == 0),
          isTrue);

      final formatted = LogEntry(
        time: DateTime(2026, 1, 2, 3, 4, 5, 6, 7),
        level: 'error',
        tag: 'tag',
        message: 'message',
        stack: 'line one\nline two',
      ).format(compactTime: true);
      expect(formatted, contains('03:04:05.006 ERROR [tag] message'));
      expect(formatted, contains('\n    line one'));
      expect(formatted, contains('\n    line two'));
      expect(
          LogEntry(
            time: DateTime(2026),
            level: 'info',
            tag: 't',
            message: 'm',
          ).isError,
          isFalse);
      expect(
          LogEntry(
            time: DateTime(2026),
            level: 'warn',
            tag: 't',
            message: 'm',
          ).isWarn,
          isTrue);
    });
  });
}

Map<String, dynamic> _record(
  String name, {
  bool enabled = true,
  String displayName = '',
  String version = '1.0.0',
  String trust = 'unverified',
  String source = 'local',
  List<String> types = const ['metadata_provider'],
}) =>
    {
      'name': name,
      if (displayName.isNotEmpty) 'displayName': displayName,
      'version': version,
      'enabled': enabled,
      'trust': trust,
      'source': source,
      'manifest': {
        'name': name,
        'version': version,
        'type': types,
      },
    };

class _FakeInfo extends ExtensionInfo {
  final bool _loaded;

  const _FakeInfo(
    Map<String, dynamic> record, {
    bool loaded = true,
    String? loadError,
  })  : _loaded = loaded,
        super(record: record, loadError: loadError);

  @override
  bool get loaded => _loaded;
}

class _FakeHealthManager extends ExtensionManager {
  _FakeHealthManager({
    required List<ExtensionInfo> infos,
    required ProviderRouter router,
    required Map<String, String> startup,
  })  : _infos = infos,
        _router = router,
        _startup = startup,
        super(basePath: '/tmp/ns3-p3-fake');

  final List<ExtensionInfo> _infos;
  final ProviderRouter _router;
  final Map<String, String> _startup;
  int retryCalls = 0;
  final List<String?> resetCalls = [];

  @override
  List<ExtensionInfo> get extensions => _infos;

  @override
  ProviderRouter get providerRouter => _router;

  @override
  Map<String, String> get startupErrors => _startup;

  @override
  ExtensionInfo? extensionInfo(String name) {
    for (final info in _infos) {
      if (info.name == name) return info;
    }
    return null;
  }

  @override
  Future<void> retryFailedExtensions() async {
    retryCalls++;
  }

  @override
  void resetProviderHealth({String? provider}) {
    resetCalls.add(provider);
  }
}

class _RouterManager extends ExtensionManager {
  _RouterManager() : super(basePath: '/tmp/ns3-p3-router');

  @override
  List<String> providerCandidatesFor(String capability, {String? source}) =>
      const ['ext-a'];

  @override
  ExtensionInfo? extensionInfo(String name) =>
      name == 'ext-a' ? _FakeInfo(_record('ext-a'), loaded: true) : null;

  @override
  Future<dynamic> callExtension(
    String name,
    String method, [
    List<dynamic> args = const [],
  ]) async {
    throw Exception('provider down');
  }
}
