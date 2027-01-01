import 'package:flutter_test/flutter_test.dart';
import 'package:ns3/models.dart';
import 'package:ns3/services/artwork_cache.dart';
import 'package:ns3/services/lyric_models.dart';
import 'package:ns3/services/lyrics_service.dart';
import 'package:ns3/services/ttml_parser.dart';

void main() {
  test('Track.fromJson parses extension payloads', () {
    final track = Track.fromJson({
      'id': 'abc',
      'name': 'Song',
      'artists': 'Artist',
      'album_name': 'Album',
      'duration_ms': 245000,
      'images': 'https://example.com/cover.jpg',
    });
    expect(track.id, 'abc');
    expect(track.artists, 'Artist');
    expect(track.durationLabel, '4:05');
  });

  test('formatDuration and formatTotalDuration handle hours and minutes', () {
    expect(formatDuration(const Duration(seconds: 65)), '1:05');
    expect(formatDuration(const Duration(seconds: 3661)), '1:01:01');
    expect(
      formatTotalDuration([
        const Track(id: '1', name: 'A', durationMs: 3600000),
        const Track(id: '2', name: 'B', durationMs: 720000),
      ]),
      '1h 12m',
    );
  });

  test('StreamInfo prefers the audio HLS playlist for faster startup', () {
    final info = StreamInfo.fromJson({
      'url':
          'https://rr1---sn-pqx5jxaa0a5g-cagz.googlevideo.com/videoplayback/id/x/itag/234/source/youtube/expire/1/ei/e/ip/1',
      'hls_url':
          'https://rr1---sn-pqx5jxaa0a5g-cagz.googlevideo.com/videoplayback/id/x/itag/234/source/youtube/expire/1/ei/e/ip/1',
      'hls_master_url':
          'https://manifest.googlevideo.com/api/manifest/hls_variant/expire/1/ei/e/ip/1',
      'format': 'hls',
    });
    expect(info.success, isTrue);
    expect(info.isHls, isTrue);
    expect(
      info.hlsSourceUri,
      'https://rr1---sn-pqx5jxaa0a5g-cagz.googlevideo.com/videoplayback/id/x/itag/234/source/youtube/expire/1/ei/e/ip/1',
    );
  });

  test('StreamInfo parses pre-resolved Apple HLS media playlist fields', () {
    final info = StreamInfo.fromJson({
      'url': 'https://audio.itunes.apple.com/master.m3u8',
      'manifest_url': 'https://audio.itunes.apple.com/master.m3u8',
      'hls_url': 'https://audio.itunes.apple.com/master.m3u8',
      'hls_media_url': 'https://audio.itunes.apple.com/media.m3u8',
      'hls_media_playlist': '#EXTM3U\n#EXT-X-VERSION:7\n',
      'format': 'hls',
      'drm': true,
      'license_server_url': 'https://play.itunes.apple.com/license',
      'pssh': 'AAAA',
    });
    expect(info.hlsMediaUrl, 'https://audio.itunes.apple.com/media.m3u8');
    expect(info.hlsMediaPlaylist, contains('#EXTM3U'));
    expect(info.needsDrm, isTrue);
  });

  test('StreamInfo marks explicit failure and empty URLs as unsuccessful', () {
    final failed = StreamInfo.fromJson({
      'success': false,
      'error': 'Only official songs can be played',
      'error_type': 'not_found',
    });
    expect(failed.success, isFalse);
    expect(failed.hasPlayableUri, isFalse);
    expect(failed.error, 'Only official songs can be played');

    final empty = StreamInfo.fromJson({'format': 'hls'});
    expect(empty.success, isFalse);
    expect(empty.hasPlayableUri, isFalse);
  });

  test('StreamInfo parses optional request headers and ignores blanks', () {
    final info = StreamInfo.fromJson({
      'url': 'https://cdn.example.com/audio.m4a',
      'success': true,
      'headers': {
        'Authorization': 'Bearer secret',
        'X-Device': 'ns3',
        ' Spaced ': 'ok',
        '': 'blank-key',
        'Empty': '',
      },
    });
    expect(info.headers['Authorization'], 'Bearer secret');
    expect(info.headers['X-Device'], 'ns3');
    expect(info.headers['Spaced'], 'ok');
    expect(info.headers.containsKey(''), isFalse);
    expect(info.headers.containsKey('Empty'), isFalse);
  });

  test('Collection.fromJson parses nested tracks', () {
    final collection = Collection.fromJson({
      'id': 'album1',
      'name': 'Album',
      'tracks': [
        {'id': 't1', 'name': 'One'},
        {'id': 't2', 'name': 'Two'},
      ],
    });
    expect(collection.tracks.length, 2);
    expect(collection.tracks.first.name, 'One');
  });

  test('Artist.fromJson parses top songs and albums', () {
    final artist = Artist.fromJson({
      'id': 'art1',
      'name': 'Artist',
      'top_songs': [
        {'id': 's1', 'name': 'Hit Song', 'duration_ms': 200000},
      ],
      'albums': [
        {'id': 'al1', 'name': 'Debut', 'release_date': '2025'},
      ],
    });
    expect(artist.topSongs.length, 1);
    expect(artist.topSongs.first.name, 'Hit Song');
    expect(artist.albums.length, 1);
  });

  test('UserPlaylist round-trips JSON cleanly', () {
    const playlist = UserPlaylist(
      id: 'pl1',
      name: 'Road Trip',
      createdAtMs: 12345,
      tracks: [Track(id: 't1', name: 'Song 1', artists: 'Artist 1')],
    );
    final decoded = UserPlaylist.fromJson(playlist.toJson());
    expect(decoded.id, 'pl1');
    expect(decoded.name, 'Road Trip');
    expect(decoded.tracks.length, 1);
    expect(decoded.tracks.first.name, 'Song 1');
  });

  test('originalArtworkUrl caps googleusercontent art to crisp 1080p', () {
    expect(
      originalArtworkUrl(
          'https://lh3.googleusercontent.com/abc=w120-h120-l90-rj'),
      'https://lh3.googleusercontent.com/abc=w1080-h1080-l90-rj',
    );
    expect(
      thumbnailArtworkUrl(
          'https://lh3.googleusercontent.com/abc=w544-h544-l90-rj'),
      'https://lh3.googleusercontent.com/abc=w240-h240-l90-rj',
    );
    expect(
      originalArtworkUrl('https://i.ytimg.com/vi/abc/hqdefault.jpg'),
      'https://i.ytimg.com/vi/abc/hqdefault.jpg',
    );
  });

  test('StreamInfo parses bitrate, itag, view count, and expiry', () {
    final futureSecs = (DateTime.now().millisecondsSinceEpoch ~/ 1000) + 3600;
    final info = StreamInfo.fromJson({
      'url':
          'https://manifest.googlevideo.com/api/manifest/hls_playlist/expire/$futureSecs/itag/234/index.m3u8',
      'hls_url':
          'https://manifest.googlevideo.com/api/manifest/hls_playlist/expire/$futureSecs/itag/234/index.m3u8',
      'format': 'hls',
      'mime_type': 'audio/aac (HLS)',
      'bitrate': 129530,
      'itag': 234,
      'view_count': '208002083',
      'channel_id': 'UC123',
      'client': 'ios_producer',
      'success': true,
    });
    expect(info.bitrateKbps, 130);
    expect(info.itag, 234);
    expect(info.isFresh, isTrue);
    expect(formatCount(info.viewCount), '208.0M');
  });

  test('HomeFeed and LyricsResult parse cleanly', () {
    final feed = HomeFeed.fromJson({
      'region': 'IN',
      'shelves': [
        {
          'title': 'Song mixes',
          'layout': 'list',
          'action': 'play_all',
          'items': [
            {
              'id': 't1',
              'name': 'Sadaayein',
              'artists': 'Samar Jafri',
              'subtitle': 'Samar Jafri • 31 lakh plays',
              'item_type': 'track',
            },
          ],
        },
        {
          'title': 'New releases',
          'layout': 'carousel',
          'action': 'more',
          'more_browse_id': 'FEmusic_new_releases_albums',
          'more_params': 'ggMEgALSAg%3D%3D',
          'items': [
            {
              'id': 'a1',
              'name': 'The Everafter',
              'artists': 'Darshan Raval',
              'album_type': 'ep',
              'item_type': 'album',
            },
          ],
        },
      ],
    });
    expect(feed.shelves.length, 2);
    expect(feed.shelves.first.action, 'play_all');
    expect(
      feed.shelves.first.items.first.displaySubtitle,
      'Samar Jafri • 31 lakh plays',
    );
    expect(feed.shelves.last.action, 'more');
    expect(feed.shelves.last.moreBrowseId, 'FEmusic_new_releases_albums');
    expect(feed.shelves.last.items.first.displaySubtitle, 'EP • Darshan Raval');

    final roundTrip = HomeFeed.fromJson(feed.toJson());
    expect(roundTrip.shelves.last.moreParams, 'ggMEgALSAg%3D%3D');
    expect(
      roundTrip.shelves.first.items.first.subtitle,
      'Samar Jafri • 31 lakh plays',
    );

    final lyrics = LyricsResult.fromJson({
      'success': true,
      'lyrics': 'Line 1\nLine 2',
      'source': 'YouTube Music',
    });
    expect(lyrics.success, isTrue);
    expect(lyrics.lyrics, 'Line 1\nLine 2');
  });

  test('LyricsService.parseLrc parses timestamps and builds word timings', () {
    final parsed = LyricsService.parseLrc(
      '[00:10.50] Tainu khabar nahi\n[00:14.00] Dil kho gaya mera\n',
      totalDurationMs: 20000,
    );
    expect(parsed.length, 2);
    expect(parsed.first.startMs, 10500);
    expect(parsed.first.text, 'Tainu khabar nahi');
    expect(parsed.first.words.length, 3);
    expect(parsed.first.words.first.startMs, 10500);
    expect(parsed.first.words.last.endMs, greaterThan(10500));
    expect(parsed.last.startMs, 14000);
  });

  test('TrackPlayStat preserves completion and skip counters with legacy JSON',
      () {
    final legacy =
        TrackPlayStat.fromJson({'playCount': 3, 'lastPlayedMs': 999});
    expect(legacy.playCount, 3);
    expect(legacy.completedCount, 0);
    expect(legacy.skipCount, 0);

    const full = TrackPlayStat(
      playCount: 5,
      lastPlayedMs: 123456,
      completedCount: 4,
      skipCount: 1,
    );
    final decoded = TrackPlayStat.fromJson(full.toJson());
    expect(decoded.completedCount, 4);
    expect(decoded.skipCount, 1);
  });

  test('LyricsService.toPlainEnglishLetters strips diacritics to plain ASCII',
      () {
    expect(
      LyricsService.toPlainEnglishLetters("Maiṁ tainū pi'āra karadā hāṁ"),
      'Main tainu piara karada han',
    );
    expect(
      LyricsService.toPlainEnglishLetters("Sōhaṇi'ā vē diladāra"),
      'Sohania ve diladara',
    );
    expect(
      LyricsService.toPlainEnglishLetters('Nānu ninnannu prītisuttēne'),
      'Nanu ninnannu pritisuttene',
    );
    expect(
      LyricsService.toPlainEnglishLetters("àɓćđ śām ṣaḥīḥ don't 'uhibuk"),
      "abcd sham shahih don't uhibuk",
    );
  });

  test(
      'LyricsService.parseLrc keeps slow ELRC/LRC lines intact without fake gaps',
      () {
    final elrc = LyricsService.parseLrc(
      '[01:55.77]<01:55.77>Tera <01:58.29>mera <02:00.58>rishta <02:02.61>purana<02:04.80>\n'
      '[02:05.21]<02:05.21>Tera <02:07.75>mera <02:09.99>rishta <02:12.14>purana<02:14.29>\n'
      '[02:14.65]<02:14.65>Tera <02:16.97>mera <02:19.37>rishta <02:21.50>purana<02:23.87>\n'
      '[02:34.00]<02:34.00>Next <02:35.00>line<02:36.00>\n',
      totalDurationMs: 200000,
    );
    expect(elrc.length, 5);
    expect(elrc.take(3).every((l) => !l.isInstrumentalGap), isTrue);
    expect(elrc[1].words.last.endMs, 134290);
    expect(elrc[3].isInstrumentalGap, isTrue);
    expect(elrc[3].startMs, 143870);
    expect(elrc[3].endMs, 154000);
    expect(elrc[4].text, 'Next line');

    final slowPlain = LyricsService.parseLrc(
      '[02:05.22]Tera mera rishta purana\n'
      '[02:14.68]Tera mera rishta purana\n',
      totalDurationMs: 200000,
    );
    expect(slowPlain.length, 2);
    expect(slowPlain.every((l) => !l.isInstrumentalGap), isTrue);
  });

  test(
      'TtmlParser.parse merges syllables, extracts bg vocals, agents & strips x-translation',
      () {
    const ttml =
        '<tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata">'
        '<head><metadata><songwriters>'
        '<songwriter>Abel Tesfaye</songwriter>'
        '<songwriter>Max Martin</songwriter>'
        '</songwriters></metadata></head>'
        '<body><div>'
        '<p begin="10.000" end="20.000" ttm:agent="v1">'
        '<span begin="10.000" end="12.000">I</span> '
        '<span begin="12.000" end="20.000">wait</span>'
        '<span ttm:role="x-bg"><span begin="13.000" end="13.400">ooh</span> '
        '<span begin="13.400" end="14.000">yeah</span></span>'
        '<span ttm:role="x-translation">ignored</span>'
        '</p>'
        '<p begin="12.500" end="14.000" ttm:agent="v2">'
        '<span begin="12.500" end="13.100">long</span> '
        '<span begin="13.100" end="13.400">e</span>'
        '<span begin="13.400" end="14.000">nough</span>'
        '</p>'
        '<p begin="21.000" end="23.000" ttm:agent="v1">Hold &amp; stay</p>'
        '</div></body></tt>';
    final bundle = TtmlParser.parse(
      ttml,
      source: 'Zarz-LRC • TTML',
      totalDurationMs: 90000,
    );
    expect(bundle, isNotNull);
    expect(bundle!.isSynced, isTrue);
    expect(bundle.isDuet, isTrue);
    expect(bundle.hasBackgroundVocals, isTrue);
    final leads = bundle.leadLines;
    expect(leads.first.text, 'I wait');
    expect(leads.first.agentId, 'v1');
    final v2Line = leads.firstWhere((l) => l.agentId == 'v2');
    expect(v2Line.text, 'long enough');
    expect(v2Line.words[1].text, 'enough');
    expect(v2Line.words[1].startMs, 13100);
    expect(v2Line.words[1].endMs, 14000);
    expect(v2Line.words[1].isSyllabic, isTrue);
    expect(leads.any((l) => l.text == 'Hold & stay'), isTrue);
    expect(bundle.lines.any((l) => l.role == LyricRole.background), isTrue);
  });
}
