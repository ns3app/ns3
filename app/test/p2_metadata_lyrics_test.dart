import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ns3/backend.dart';
import 'package:ns3/models.dart';
import 'package:ns3/services/lyric_models.dart';
import 'package:ns3/services/lyrics_service.dart';
import 'package:ns3/services/metadata_service.dart';

typedef _CallHandler = Future<dynamic> Function(
  String extension,
  String method,
  List<dynamic> args,
);

class _FakeExtensionInfo extends ExtensionInfo {
  final bool _loaded;

  _FakeExtensionInfo({
    required Map<String, dynamic> record,
    bool loaded = true,
  })  : _loaded = loaded,
        super(record: record);

  @override
  bool get loaded => _loaded;
}

ExtensionInfo _fakeInfo(
  String name, {
  List<String> types = const ['metadata_provider', 'lyrics_provider'],
  bool skipMetadataEnrichment = false,
  bool skipBuiltInFallback = false,
  bool enabled = true,
  bool loaded = true,
}) {
  return _FakeExtensionInfo(
    loaded: loaded,
    record: {
      'name': name,
      'version': '1.0.0',
      'enabled': enabled,
      'source': 'local',
      'manifest': {
        'name': name,
        'version': '1.0.0',
        'type': types,
        if (skipMetadataEnrichment) 'skipMetadataEnrichment': true,
        if (skipBuiltInFallback) 'skipBuiltInFallback': true,
      },
    },
  );
}

class _FakeExtensionManager extends ExtensionManager {
  _FakeExtensionManager({
    required Map<String, ExtensionInfo> infos,
    List<String> metadataCandidates = const [],
    _CallHandler? onCall,
    Future<dynamic> Function(String method, List<dynamic> args)? onLegacyCall,
  })  : _infos = infos,
        _metadataCandidates = metadataCandidates,
        _onCall = onCall,
        _onLegacyCall = onLegacyCall,
        super(basePath: '/tmp/ns3-fake-extensions');

  final Map<String, ExtensionInfo> _infos;
  final List<String> _metadataCandidates;
  final _CallHandler? _onCall;
  final Future<dynamic> Function(String method, List<dynamic> args)?
      _onLegacyCall;
  final List<String> calls = [];

  BackendClient get client => BackendClient.fromManager(this);

  @override
  ExtensionInfo? extensionInfo(String name) => _infos[name];

  @override
  List<String> providerCandidatesFor(
    String capability, {
    String? source,
  }) {
    if (capability == 'metadata_provider') {
      return List<String>.of(_metadataCandidates);
    }
    return super.providerCandidatesFor(capability, source: source);
  }

  @override
  Future<dynamic> callExtension(
    String name,
    String method, [
    List<dynamic> args = const [],
  ]) {
    calls.add('$name.$method');
    final handler = _onCall;
    if (handler == null) {
      throw StateError('Unexpected extension call: $name.$method');
    }
    return handler(name, method, args);
  }

  @override
  Future<dynamic> legacyCall(
    String method, [
    List<dynamic> args = const [],
  ]) {
    calls.add('legacy.$method');
    final handler = _onLegacyCall;
    if (handler == null) {
      throw StateError('Unexpected legacy call: $method');
    }
    return handler(method, args);
  }
}

int _tempCounter = 0;

Directory _tempDir() {
  const preferred = '/data/user/0/ai.antigem/files/usr/tmp/opencode';
  final preferredDir = Directory(preferred);
  final base =
      preferredDir.existsSync() ? preferredDir.path : Directory.systemTemp.path;
  final dir = Directory(
    '$base/ns3_p2_test_${DateTime.now().microsecondsSinceEpoch}_${_tempCounter++}',
  )..createSync(recursive: true);
  addTearDown(() {
    try {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    } catch (_) {}
  });
  return dir;
}

Track _baseTrack({
  String id = 't1',
  String source = 'src',
  String name = 'Song',
  String artists = 'Artist',
  int durationMs = 240000,
  String isrc = '',
}) =>
    Track(
      id: id,
      name: name,
      artists: artists,
      durationMs: durationMs,
      source: source,
      isrc: isrc,
    );

void main() {
  group('rich Track metadata', () {
    test('normalizes snake_case and camelCase fields and round-trips JSON', () {
      final track = Track.fromJson({
        'id': 'rich-1',
        'name': 'Rich Song',
        'artists': 'Lead Artist',
        'albumName': 'Deluxe Album',
        'durationMs': 245000,
        'images': 'https://example.com/cover.jpg',
        'isrc': 'USRC17607839',
        'source': 'ns3-source',
        'albumArtist': 'Album Artist',
        'trackNumber': 3,
        'discNumber': '2',
        'totalTracks': 12,
        'totalDiscs': 2,
        'releaseDate': '2024-05-10',
        'genre': ['Pop', 'Electronic'],
        'label': 'Test Label',
        'composer': {'name': 'Test Composer'},
        'copyright': '© 2024 Test',
        'explicit': '1',
        'comment': 'Deluxe edition',
        'upc': '012345678905',
        'appleMusicId': '1440833098',
        'previewUrl': 'https://example.com/preview.m4a',
        'hiResCover': 'https://example.com/hires.jpg',
        'metadataSources': {
          'genre': 'meta-provider',
          'album_artist': 'src',
        },
      });

      expect(track.id, 'rich-1');
      expect(track.albumName, 'Deluxe Album');
      expect(track.durationMs, 245000);
      expect(track.albumArtist, 'Album Artist');
      expect(track.trackNumber, 3);
      expect(track.discNumber, 2);
      expect(track.totalTracks, 12);
      expect(track.totalDiscs, 2);
      expect(track.releaseDate, '2024-05-10');
      expect(track.genre, 'Pop, Electronic');
      expect(track.label, 'Test Label');
      expect(track.composer, 'Test Composer');
      expect(track.copyright, '© 2024 Test');
      expect(track.explicit, isTrue);
      expect(track.comment, 'Deluxe edition');
      expect(track.upc, '012345678905');
      expect(track.appleMusicId, '1440833098');
      expect(track.previewUrl, 'https://example.com/preview.m4a');
      expect(track.hiResCover, 'https://example.com/hires.jpg');
      expect(track.preferredArtworkUrl, 'https://example.com/hires.jpg');
      expect(track.hasRichMetadata, isTrue);
      expect(track.metadataSources['genre'], 'meta-provider');

      final roundTrip = Track.fromJson(track.toJson());
      expect(roundTrip.albumArtist, 'Album Artist');
      expect(roundTrip.trackNumber, 3);
      expect(roundTrip.totalDiscs, 2);
      expect(roundTrip.genre, 'Pop, Electronic');
      expect(roundTrip.explicit, isTrue);
      expect(roundTrip.appleMusicId, '1440833098');
      expect(roundTrip.metadataSources['genre'], 'meta-provider');
      expect(roundTrip.toJson(), track.toJson());
    });

    test(
        'mergeMissing keeps base fields and withMetadataFrom records provenance',
        () {
      const base = Track(
        id: 'm1',
        name: 'Song',
        artists: 'Artist',
        albumName: 'Base Album',
        images: 'https://example.com/base.jpg',
      );
      const candidate = Track(
        id: 'm1',
        name: 'Other Name',
        artists: 'Other Artist',
        albumName: 'Other Album',
        images: 'https://example.com/other.jpg',
        isrc: 'USRC17607839',
        albumArtist: 'Album Artist',
        trackNumber: 4,
        totalTracks: 10,
        releaseDate: '2020-01-01',
        genre: 'Pop',
        label: 'Label',
        composer: 'Composer',
        copyright: '©',
        explicit: true,
        upc: '123',
        appleMusicId: '42',
        hiResCover: 'https://example.com/hires.jpg',
      );

      final merged = base.withMetadataFrom(candidate, 'provider-a');
      expect(merged.name, 'Song');
      expect(merged.artists, 'Artist');
      expect(merged.albumName, 'Base Album');
      expect(merged.images, 'https://example.com/base.jpg');
      expect(merged.isrc, 'USRC17607839');
      expect(merged.albumArtist, 'Album Artist');
      expect(merged.trackNumber, 4);
      expect(merged.genre, 'Pop');
      expect(merged.explicit, isTrue);
      expect(merged.images, 'https://example.com/base.jpg');
      expect(merged.preferredArtworkUrl, 'https://example.com/hires.jpg');
      expect(merged.metadataSources['album_name'], isNull);
      expect(merged.metadataSources['images'], isNull);
      expect(merged.metadataSources['genre'], 'provider-a');
      expect(merged.metadataSources['isrc'], 'provider-a');
      expect(merged.metadataSources['track_number'], 'provider-a');
      expect(merged.metadataSources['apple_music_id'], 'provider-a');

      const second = Track(
        id: 'm1',
        name: 'Third Name',
        artists: 'Third Artist',
        genre: 'Rock',
        label: 'Other Label',
        comment: 'From B',
        releaseDate: '2021-02-02',
      );
      final mergedAgain = merged.withMetadataFrom(second, 'provider-b');
      expect(mergedAgain.genre, 'Pop');
      expect(mergedAgain.label, 'Label');
      expect(mergedAgain.metadataSources['genre'], 'provider-a');
      expect(mergedAgain.metadataSources['label'], 'provider-a');
      expect(mergedAgain.comment, 'From B');
      expect(mergedAgain.metadataSources['comment'], 'provider-b');
    });

    test('SearchResult exposes rich metadata in toTrack', () {
      final result = SearchResult.fromJson({
        'id': 'sr1',
        'name': 'Search Song',
        'artists': 'Search Artist',
        'album_name': 'Search Album',
        'cover_url': 'https://example.com/search.jpg',
        'duration_ms': 180000,
        'isrc': 'USRC00000001',
        'source': 'ns3-source',
        'album_artist': 'Search Album Artist',
        'track_number': 5,
        'total_tracks': 9,
        'disc_number': 1,
        'total_discs': 1,
        'release_date': '2023-03-03',
        'genre': 'Jazz',
        'label': 'Jazz Label',
        'composer': 'Jazz Composer',
        'copyright': '© Jazz',
        'explicit': true,
        'upc': '999',
        'apple_music_id': '777',
        'hi_res_cover': 'https://example.com/search-hires.jpg',
      });
      expect(result.releaseDate, '2023-03-03');
      expect(result.metadata.genre, 'Jazz');
      expect(result.metadata.appleMusicId, '777');

      final track = result.toTrack();
      expect(track.id, 'sr1');
      expect(track.albumArtist, 'Search Album Artist');
      expect(track.trackNumber, 5);
      expect(track.genre, 'Jazz');
      expect(track.explicit, isTrue);
      expect(track.appleMusicId, '777');
      expect(track.preferredArtworkUrl, 'https://example.com/search-hires.jpg');
      expect(track.images, 'https://example.com/search.jpg');
    });
  });

  group('MetadataService', () {
    test('merges source, cross-provider and optional MusicBrainz fields',
        () async {
      final dir = _tempDir();
      var activeCalls = true;
      final manager = _FakeExtensionManager(
        infos: {
          'src': _fakeInfo('src'),
          'meta-b': _fakeInfo('meta-b'),
        },
        metadataCandidates: const ['meta-b'],
        onCall: (name, method, args) async {
          if (!activeCalls) throw StateError('network should not be called');
          if (name == 'src' && method == 'getTrack') {
            return {
              'id': 't1',
              'name': 'Song (Remastered)',
              'artists': 'Artist',
              'duration_ms': 240000,
              'album_name': 'Source Album',
              'isrc': 'USRC12345678',
              'images': 'https://example.com/src.jpg',
              'total_tracks': 10,
            };
          }
          if (name == 'src' && method == 'enrichTrack') {
            return {
              'id': 't1',
              'album_name': 'Should Not Overwrite',
              'label': 'Source Label',
              'apple_music_id': '12345',
            };
          }
          if (name == 'meta-b' && method == 'searchTracks') {
            return {
              'tracks': [
                {
                  'id': 'b-wrong',
                  'name': 'Song (Remastered)',
                  'artists': 'Artist',
                  'duration_ms': 260000,
                  'genre': 'Wrong',
                },
                {
                  'id': 'b-good',
                  'name': 'Song (Remastered)',
                  'artists': 'Artist',
                  'duration_ms': 241000,
                  'isrc': 'USRC12345678',
                  'album_name': 'Other Album',
                  'genre': 'Pop',
                },
              ],
            };
          }
          if (name == 'meta-b' && method == 'getTrack') {
            expect(args.first, 'b-good');
            return {
              'id': 'b-good',
              'name': 'Song',
              'artists': 'Artist',
              'album_name': 'Other Album',
              'genre': 'Pop',
              'composer': 'Composer',
              'copyright': '© 2024',
              'images': 'https://example.com/other.jpg',
              'apple_music_id': '999',
              'release_date': '2024-05-10',
            };
          }
          throw StateError('Unexpected call $name.$method');
        },
      );
      final service = MetadataService.test(baseDirectory: dir.path)
        ..attach(manager.client);

      final base = _baseTrack(
        name: 'Song (Remastered)',
        isrc: 'USRC12345678',
      );
      final enriched = await service.enrich(base, forceRefresh: true);

      expect(enriched.albumName, 'Source Album');
      expect(enriched.isrc, 'USRC12345678');
      expect(enriched.images, 'https://example.com/src.jpg');
      expect(enriched.totalTracks, 10);
      expect(enriched.label, 'Source Label');
      expect(enriched.appleMusicId, '12345');
      expect(enriched.genre, 'Pop');
      expect(enriched.composer, 'Composer');
      expect(enriched.copyright, '© 2024');
      expect(enriched.releaseDate, '2024-05-10');
      expect(enriched.source, 'src');
      expect(enriched.metadataSources['album_name'], 'src');
      expect(enriched.metadataSources['isrc'], isNull);
      expect(enriched.metadataSources['apple_music_id'], 'src');
      expect(enriched.metadataSources['label'], 'src');
      expect(enriched.metadataSources['genre'], 'meta-b');
      expect(enriched.metadataSources['composer'], 'meta-b');
      expect(manager.calls, [
        'src.getTrack',
        'src.enrichTrack',
        'meta-b.searchTracks',
        'meta-b.getTrack',
      ]);

      final callsBeforeCache = manager.calls.length;
      final cached = await service.enrich(base);
      expect(cached.genre, 'Pop');
      expect(cached.label, 'Source Label');
      expect(manager.calls.length, callsBeforeCache);

      final cacheFile = File('${dir.path}/metadata_cache.json');
      await service.flush();
      expect(cacheFile.existsSync(), isTrue);
      final cacheText = await cacheFile.readAsString();
      expect(cacheText, contains('src|t1'));

      activeCalls = false;
      final reloadedManager = _FakeExtensionManager(
        infos: const {},
        metadataCandidates: const [],
      );
      final reloaded = MetadataService.test(baseDirectory: dir.path)
        ..attach(reloadedManager.client);
      final fromDisk = await reloaded.enrich(
        base.copyWith(albumName: 'Base Album'),
      );
      expect(fromDisk.albumName, 'Base Album');
      expect(fromDisk.genre, 'Pop');
      expect(fromDisk.label, 'Source Label');
      expect(reloadedManager.calls, isEmpty);

      final otherSource = await reloaded.enrich(
        _baseTrack(source: 'other'),
      );
      expect(otherSource.genre, isEmpty);
      expect(otherSource.metadataSources, isEmpty);
      expect(otherSource.source, 'other');
      expect(reloadedManager.calls, isEmpty);
    });

    test('skipMetadataEnrichment still runs source hooks but skips providers',
        () async {
      final dir = _tempDir();
      final manager = _FakeExtensionManager(
        infos: {
          'src': _fakeInfo('src', skipMetadataEnrichment: true),
          'meta-b': _fakeInfo('meta-b'),
        },
        metadataCandidates: const ['meta-b'],
        onCall: (name, method, args) async {
          if (name == 'src' && method == 'getTrack') {
            return {
              'id': 't1',
              'name': 'Song',
              'artists': 'Artist',
              'album_name': 'Own Album',
            };
          }
          if (name == 'src' && method == 'enrichTrack') {
            return {
              'id': 't1',
              'label': 'Own Label',
              'apple_music_id': '42',
            };
          }
          throw StateError('Cross-provider enrichment must be skipped');
        },
      );
      final service = MetadataService.test(baseDirectory: dir.path)
        ..attach(manager.client);

      final enriched = await service.enrich(_baseTrack());
      expect(enriched.albumName, 'Own Album');
      expect(enriched.label, 'Own Label');
      expect(enriched.appleMusicId, '42');
      expect(enriched.genre, isEmpty);
      expect(manager.calls, ['src.getTrack', 'src.enrichTrack']);
    });

    test('MusicBrainz fallback is opt-in and respects skip flags', () async {
      final dir = _tempDir();
      var lookups = 0;
      Future<Track?> lookup(Track track) async {
        lookups++;
        return Track(
          id: track.id,
          name: track.name,
          genre: 'Rock',
          releaseDate: '2020-01-01',
          label: 'MB Label',
          source: 'musicbrainz',
        );
      }

      final disabledManager = _FakeExtensionManager(
        infos: const {},
        metadataCandidates: const [],
      );
      final disabled = MetadataService.test(
        baseDirectory: '${dir.path}/disabled',
        useMusicBrainz: false,
        musicBrainzLookup: lookup,
      )..attach(disabledManager.client);
      final noMb = await disabled.enrich(_baseTrack(source: 'unknown'));
      expect(noMb.genre, isEmpty);
      expect(lookups, 0);

      final metadataService = MetadataService.test(
        baseDirectory: '${dir.path}/enabled',
        useMusicBrainz: true,
        musicBrainzLookup: lookup,
      )..attach(disabledManager.client);
      final mb = await metadataService.enrich(_baseTrack(source: 'unknown'));
      expect(mb.genre, 'Rock');
      expect(mb.releaseDate, '2020-01-01');
      expect(mb.label, 'MB Label');
      expect(mb.metadataSources['genre'], 'musicbrainz');
      expect(mb.metadataSources['label'], 'musicbrainz');
      expect(lookups, 1);

      final skipManager = _FakeExtensionManager(
        infos: {
          'src': _fakeInfo('src', skipBuiltInFallback: true),
        },
        metadataCandidates: const [],
      );
      final skipService = MetadataService.test(
        baseDirectory: '${dir.path}/skip',
        useMusicBrainz: true,
        musicBrainzLookup: lookup,
      )..attach(skipManager.client);
      final skipped = await skipService.enrich(_baseTrack());
      expect(skipped.genre, isEmpty);
      expect(lookups, 1);
    });

    test('matches cross-provider candidates by ISRC or title/artist/duration',
        () async {
      Future<Track> run(
        Track base,
        Map<String, dynamic> candidate, {
        bool customFallback = false,
      }) async {
        final dir = _tempDir();
        final calls = <String>[];
        final manager = _FakeExtensionManager(
          infos: {'meta': _fakeInfo('meta')},
          metadataCandidates: const ['meta'],
          onCall: (name, method, args) async {
            calls.add('$name.$method');
            if (method == 'searchTracks') {
              if (customFallback) {
                throw Exception('function not registered: searchTracks');
              }
              return [candidate];
            }
            if (method == 'customSearch') {
              return [candidate];
            }
            if (method == 'getTrack') {
              return {
                ...candidate,
                'genre': 'Matched',
                'label': 'Matched Label',
              };
            }
            throw StateError('Unexpected $name.$method');
          },
        );
        final service = MetadataService.test(baseDirectory: dir.path)
          ..attach(manager.client);
        final result = await service.enrich(base, forceRefresh: true);
        if (customFallback) {
          expect(calls, [
            'meta.searchTracks',
            'meta.customSearch',
            'meta.getTrack',
          ]);
        }
        return result;
      }

      final isrcMatch = await run(
        _baseTrack(
          id: 's-isrc',
          source: 'src',
          name: 'Song',
          artists: 'Artist',
          durationMs: 200000,
          isrc: 'USRC12345678',
        ),
        {
          'id': 'c-isrc',
          'name': 'Different Title',
          'artists': 'Different Artist',
          'duration_ms': 300000,
          'isrc': 'usrc12345678',
        },
      );
      expect(isrcMatch.genre, 'Matched');

      final isrcMismatch = await run(
        _baseTrack(
          id: 's-isrc-bad',
          source: 'src',
          name: 'Song',
          artists: 'Artist',
          durationMs: 200000,
          isrc: 'USRC12345678',
        ),
        {
          'id': 'c-isrc-bad',
          'name': 'Song',
          'artists': 'Artist',
          'duration_ms': 200000,
          'isrc': 'USRC99999999',
        },
      );
      expect(isrcMismatch.genre, isEmpty);

      final titleMatch = await run(
        _baseTrack(
          id: 's-title',
          source: 'src',
          name: 'Song (Remastered 2011)',
          artists: 'Artist feat. Guest',
          durationMs: 200000,
        ),
        {
          'id': 'c-title',
          'name': 'Song',
          'artists': 'Artist',
          'duration_ms': 204500,
        },
      );
      expect(titleMatch.genre, 'Matched');

      final durationMismatch = await run(
        _baseTrack(
          id: 's-duration',
          source: 'src',
          name: 'Song',
          artists: 'Artist',
          durationMs: 200000,
        ),
        {
          'id': 'c-duration',
          'name': 'Song',
          'artists': 'Artist',
          'duration_ms': 206000,
        },
      );
      expect(durationMismatch.genre, isEmpty);

      final customSearch = await run(
        _baseTrack(
          id: 's-custom',
          source: 'src',
          name: 'Song',
          artists: 'Artist',
          durationMs: 200000,
        ),
        {
          'id': 'c-custom',
          'name': 'Song',
          'artists': 'Artist',
          'duration_ms': 200000,
        },
        customFallback: true,
      );
      expect(customSearch.genre, 'Matched');
    });
  });

  group('LyricsService', () {
    test('uses source provider lyrics, writes disk cache and scopes keys',
        () async {
      final dir = _tempDir();
      final calls = <String>[];
      Future<LyricsResult> fetcher(
        String trackId, {
        String? source,
        bool allowLegacyFallback = true,
      }) async {
        calls.add('${source ?? 'null'}:$allowLegacyFallback');
        if (source == 'src') {
          return const LyricsResult(
            success: true,
            lyrics: '[00:01.00]<00:01.00>Hello <00:02.00>world',
            source: 'Source Lyrics',
          );
        }
        return const LyricsResult();
      }

      final service = LyricsService.test(
        baseDirectory: dir.path,
        extensionFetcher: fetcher,
        skipBuiltInFallback: (_) => true,
      );
      final track = _baseTrack(id: 'lyr-1');
      final result = await service.load(track);

      expect(result.isSynced, isTrue);
      expect(result.timing, LyricTiming.word);
      expect(result.lines.single.text, 'Hello world');
      expect(result.lines.single.words.length, 2);
      expect(result.lines.single.words.first.startMs, 1000);
      expect(result.lines.single.words.last.startMs, 2000);
      expect(calls, ['src:false']);
      expect(service.peekCached('lyr-1', source: 'src'), isNotNull);
      expect(service.peekCached('lyr-1', source: 'other'), isNull);

      await service.flushDisk();
      final cacheDir = Directory('${dir.path}/lyrics_cache');
      expect(cacheDir.existsSync(), isTrue);
      final cacheFiles = cacheDir.listSync().whereType<File>().toList();
      expect(cacheFiles, hasLength(1));
      final cacheText = await cacheFiles.single.readAsString();
      expect(cacheText, contains('[00:01.00]'));
      expect(cacheText, contains('<00:02.00>world'));

      final secondCalls = <String>[];
      final reloaded = LyricsService.test(
        baseDirectory: dir.path,
        extensionFetcher: (
          trackId, {
          source,
          allowLegacyFallback = true,
        }) async {
          secondCalls.add('${source ?? 'null'}:$allowLegacyFallback');
          return const LyricsResult();
        },
        skipBuiltInFallback: (_) => true,
      );
      final cached = await reloaded.load(track);
      expect(cached.isSynced, isTrue);
      expect(cached.lines.single.text, 'Hello world');
      expect(secondCalls, isEmpty);

      final otherSource = await reloaded.load(
        _baseTrack(id: 'lyr-1', source: 'other'),
      );
      expect(otherSource.hasLyrics, isFalse);
      expect(secondCalls, ['other:false', 'null:true']);
      expect(reloaded.peekCached('lyr-1', source: 'other'), isNull);
    });

    test('falls back to cross-extension legacy lookup', () async {
      final dir = _tempDir();
      final calls = <String>[];
      final service = LyricsService.test(
        baseDirectory: dir.path,
        extensionFetcher: (
          trackId, {
          source,
          allowLegacyFallback = true,
        }) async {
          calls.add('${source ?? 'null'}:$allowLegacyFallback');
          if (source == null && allowLegacyFallback) {
            return const LyricsResult(
              success: true,
              lyrics: '[00:10.00]Fallback line\n[00:12.50]Second line',
              source: 'Other Provider',
            );
          }
          return const LyricsResult();
        },
        skipBuiltInFallback: (_) => true,
      );

      final result = await service.load(_baseTrack(id: 'lyr-fallback'));
      expect(result.isSynced, isTrue);
      expect(result.source, 'Other Provider');
      expect(result.lines.first.text, 'Fallback line');
      expect(result.lines.first.startMs, 10000);
      expect(calls, ['src:false', 'null:true']);
    });

    test(
        'returns source plain lyrics without network when builtins are skipped',
        () async {
      final dir = _tempDir();
      final service = LyricsService.test(
        baseDirectory: dir.path,
        extensionFetcher: (
          trackId, {
          source,
          allowLegacyFallback = true,
        }) async {
          if (source == 'src') {
            return const LyricsResult(
              success: true,
              lyrics: 'Plain first line\nPlain second line',
              source: 'Plain Provider',
            );
          }
          return const LyricsResult();
        },
        skipBuiltInFallback: (_) => true,
      );
      final result = await service.load(_baseTrack(id: 'lyr-plain'));
      expect(result.hasLyrics, isTrue);
      expect(result.isSynced, isFalse);
      expect(result.plainText, 'Plain first line\nPlain second line');
      expect(result.source, 'Plain Provider');
    });

    test('writes .lrc sidecar with enhanced word timings', () async {
      final dir = _tempDir();
      final service = LyricsService.test(baseDirectory: dir.path);
      const lyrics = SyncedLyrics(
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
      final sidecar = await service.writeLrcSidecar(
        directory: dir.path,
        audioFileName: 'audio.flac',
        lyrics: lyrics,
      );
      expect(sidecar, isNotNull);
      expect(sidecar!.path, '${dir.path}/audio.lrc');
      final text = await sidecar.readAsString();
      expect(text, contains('[00:01.00]<00:01.00>Hello <00:01.80>world'));

      final empty = await service.writeLrcSidecar(
        directory: dir.path,
        audioFileName: 'audio.flac',
        lyrics: const SyncedLyrics(),
      );
      expect(empty, isNull);
    });
  });
}
