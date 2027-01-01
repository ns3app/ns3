import 'package:flutter/material.dart';

/// Format a [Duration] into `m:ss` or `h:mm:ss`.
String formatDuration(Duration duration) {
  final total = duration.inSeconds.clamp(0, 86400 * 10);
  final hours = total ~/ 3600;
  final minutes = (total % 3600) ~/ 60;
  final seconds = total % 60;
  if (hours > 0) {
    return '$hours:${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
  }
  return '$minutes:${seconds.toString().padLeft(2, '0')}';
}

/// Format total minutes as e.g. `42 min` or `1h 12m`.
String formatTotalDuration(Iterable<Track> tracks) {
  final totalMs = tracks.fold<int>(0, (sum, track) => sum + track.durationMs);
  if (totalMs <= 0) return '';
  final mins = (totalMs / 60000).round();
  if (mins < 1) return '< 1 min';
  if (mins < 60) return '$mins min';
  final hours = mins ~/ 60;
  final rem = mins % 60;
  return rem == 0 ? '${hours}h' : '${hours}h ${rem}m';
}

/// Format large view counts concisely (e.g. `12.4M`).
String formatCount(String raw) {
  final n = int.tryParse(raw.trim());
  if (n == null || n <= 0) return raw;
  if (n >= 1000000000) return '${(n / 1000000000).toStringAsFixed(1)}B';
  if (n >= 1000000) return '${(n / 1000000).toStringAsFixed(1)}M';
  if (n >= 1000) return '${(n / 1000).toStringAsFixed(1)}K';
  return '$n';
}

/// Extract YouTube CDN URL expiry timestamp (milliseconds since epoch).
int parseStreamExpiryMs(String url) {
  if (url.isEmpty) return 0;
  final pathMatch = RegExp(r'/expire/(\d+)').firstMatch(url);
  if (pathMatch != null) {
    final secs = int.tryParse(pathMatch.group(1)!) ?? 0;
    return secs > 0 ? secs * 1000 : 0;
  }
  final queryMatch = RegExp(r'[?&]expire=(\d+)').firstMatch(url);
  if (queryMatch != null) {
    final secs = int.tryParse(queryMatch.group(1)!) ?? 0;
    return secs > 0 ? secs * 1000 : 0;
  }
  return 0;
}

/// Per-track local listening statistics used for personalization & details.
class TrackPlayStat {
  final int playCount;
  final int lastPlayedMs;
  final int completedCount;
  final int skipCount;

  const TrackPlayStat({
    this.playCount = 0,
    this.lastPlayedMs = 0,
    this.completedCount = 0,
    this.skipCount = 0,
  });

  factory TrackPlayStat.fromJson(Map<String, dynamic> json) => TrackPlayStat(
        playCount: (json['playCount'] as num?)?.toInt() ?? 0,
        lastPlayedMs: (json['lastPlayedMs'] as num?)?.toInt() ?? 0,
        completedCount: (json['completedCount'] as num?)?.toInt() ?? 0,
        skipCount: (json['skipCount'] as num?)?.toInt() ?? 0,
      );

  Map<String, dynamic> toJson() => {
        'playCount': playCount,
        'lastPlayedMs': lastPlayedMs,
        'completedCount': completedCount,
        'skipCount': skipCount,
      };
}

/// Rich, optional metadata for a track.
///
/// Extensions may return these fields in snake_case or camelCase payloads;
/// [Track.fromJson] normalises both shapes. Fields are deliberately optional
/// because most providers only return the core id/name/artist/album/duration.
class TrackMetadata {
  final String albumArtist;
  final int trackNumber;
  final int discNumber;
  final int totalTracks;
  final int totalDiscs;
  final String releaseDate;
  final String genre;
  final String label;
  final String composer;
  final String copyright;
  final bool explicit;
  final String comment;
  final String upc;
  final String appleMusicId;
  final String previewUrl;
  final String hiResCover;

  const TrackMetadata({
    this.albumArtist = '',
    this.trackNumber = 0,
    this.discNumber = 0,
    this.totalTracks = 0,
    this.totalDiscs = 0,
    this.releaseDate = '',
    this.genre = '',
    this.label = '',
    this.composer = '',
    this.copyright = '',
    this.explicit = false,
    this.comment = '',
    this.upc = '',
    this.appleMusicId = '',
    this.previewUrl = '',
    this.hiResCover = '',
  });

  static String _text(Map<String, dynamic> json, List<String> keys) {
    for (final key in keys) {
      final value = json[key];
      if (value == null) continue;
      if (value is List) {
        final joined = value
            .map((entry) => '$entry'.trim())
            .where((entry) => entry.isNotEmpty)
            .join(', ');
        if (joined.isNotEmpty) return joined;
        continue;
      }
      if (value is Map && value['name'] != null) {
        final name = '${value['name']}'.trim();
        if (name.isNotEmpty) return name;
        continue;
      }
      final text = '$value'.trim();
      if (text.isNotEmpty) return text;
    }
    return '';
  }

  static int _int(Map<String, dynamic> json, List<String> keys) {
    for (final key in keys) {
      final value = json[key];
      if (value is num) return value.toInt();
      if (value is String) {
        final parsed = int.tryParse(value.trim());
        if (parsed != null) return parsed;
      }
    }
    return 0;
  }

  static bool _bool(Map<String, dynamic> json, List<String> keys) {
    for (final key in keys) {
      final value = json[key];
      if (value is bool) return value;
      if (value is num) return value != 0;
      if (value is String) {
        final normalized = value.trim().toLowerCase();
        if (normalized == 'true' ||
            normalized == '1' ||
            normalized == 'explicit') {
          return true;
        }
        if (normalized == 'false' ||
            normalized == '0' ||
            normalized == 'clean') {
          return false;
        }
      }
    }
    return false;
  }

  factory TrackMetadata.fromJson(Map<String, dynamic> json) => TrackMetadata(
        albumArtist: _text(json, const ['album_artist', 'albumArtist']),
        trackNumber:
            _int(json, const ['track_number', 'trackNumber', 'track_no']),
        discNumber: _int(json, const ['disc_number', 'discNumber', 'disc_no']),
        totalTracks: _int(
          json,
          const ['total_tracks', 'totalTracks', 'track_total', 'trackCount'],
        ),
        totalDiscs: _int(
          json,
          const ['total_discs', 'totalDiscs', 'disc_total', 'discCount'],
        ),
        releaseDate: _text(
          json,
          const ['release_date', 'releaseDate', 'release_year'],
        ),
        genre: _text(json, const ['genre', 'genres']),
        label: _text(json, const ['label', 'record_label', 'publisher']),
        composer: _text(json, const ['composer', 'composers']),
        copyright: _text(json, const ['copyright', 'copyright_text']),
        explicit: _bool(
          json,
          const ['explicit', 'is_explicit', 'content_rating', 'advisory'],
        ),
        comment: _text(json, const ['comment', 'description', 'comments']),
        upc: _text(json, const ['upc', 'ean', 'barcode']),
        appleMusicId: _text(
          json,
          const ['apple_music_id', 'appleMusicId', 'am_id'],
        ),
        previewUrl: _text(json, const ['preview_url', 'previewUrl']),
        hiResCover: _text(
          json,
          const [
            'hi_res_cover',
            'hiResCover',
            'hires_cover',
            'cover_hires',
            'artwork_hires',
            'high_res_cover',
          ],
        ),
      );

  Map<String, dynamic> toJson() => {
        if (albumArtist.isNotEmpty) 'album_artist': albumArtist,
        if (trackNumber > 0) 'track_number': trackNumber,
        if (discNumber > 0) 'disc_number': discNumber,
        if (totalTracks > 0) 'total_tracks': totalTracks,
        if (totalDiscs > 0) 'total_discs': totalDiscs,
        if (releaseDate.isNotEmpty) 'release_date': releaseDate,
        if (genre.isNotEmpty) 'genre': genre,
        if (label.isNotEmpty) 'label': label,
        if (composer.isNotEmpty) 'composer': composer,
        if (copyright.isNotEmpty) 'copyright': copyright,
        if (explicit) 'explicit': explicit,
        if (comment.isNotEmpty) 'comment': comment,
        if (upc.isNotEmpty) 'upc': upc,
        if (appleMusicId.isNotEmpty) 'apple_music_id': appleMusicId,
        if (previewUrl.isNotEmpty) 'preview_url': previewUrl,
        if (hiResCover.isNotEmpty) 'hi_res_cover': hiResCover,
      };

  bool get isEmpty =>
      albumArtist.isEmpty &&
      trackNumber <= 0 &&
      discNumber <= 0 &&
      totalTracks <= 0 &&
      totalDiscs <= 0 &&
      releaseDate.isEmpty &&
      genre.isEmpty &&
      label.isEmpty &&
      composer.isEmpty &&
      copyright.isEmpty &&
      !explicit &&
      comment.isEmpty &&
      upc.isEmpty &&
      appleMusicId.isEmpty &&
      previewUrl.isEmpty &&
      hiResCover.isEmpty;

  /// Fill fields that are empty in this metadata from [other].
  TrackMetadata mergeMissing(TrackMetadata other) => TrackMetadata(
        albumArtist: albumArtist.isNotEmpty ? albumArtist : other.albumArtist,
        trackNumber: trackNumber > 0 ? trackNumber : other.trackNumber,
        discNumber: discNumber > 0 ? discNumber : other.discNumber,
        totalTracks: totalTracks > 0 ? totalTracks : other.totalTracks,
        totalDiscs: totalDiscs > 0 ? totalDiscs : other.totalDiscs,
        releaseDate: releaseDate.isNotEmpty ? releaseDate : other.releaseDate,
        genre: genre.isNotEmpty ? genre : other.genre,
        label: label.isNotEmpty ? label : other.label,
        composer: composer.isNotEmpty ? composer : other.composer,
        copyright: copyright.isNotEmpty ? copyright : other.copyright,
        explicit: explicit || other.explicit,
        comment: comment.isNotEmpty ? comment : other.comment,
        upc: upc.isNotEmpty ? upc : other.upc,
        appleMusicId:
            appleMusicId.isNotEmpty ? appleMusicId : other.appleMusicId,
        previewUrl: previewUrl.isNotEmpty ? previewUrl : other.previewUrl,
        hiResCover: hiResCover.isNotEmpty ? hiResCover : other.hiResCover,
      );

  TrackMetadata copyWith({
    String? albumArtist,
    int? trackNumber,
    int? discNumber,
    int? totalTracks,
    int? totalDiscs,
    String? releaseDate,
    String? genre,
    String? label,
    String? composer,
    String? copyright,
    bool? explicit,
    String? comment,
    String? upc,
    String? appleMusicId,
    String? previewUrl,
    String? hiResCover,
  }) =>
      TrackMetadata(
        albumArtist: albumArtist ?? this.albumArtist,
        trackNumber: trackNumber ?? this.trackNumber,
        discNumber: discNumber ?? this.discNumber,
        totalTracks: totalTracks ?? this.totalTracks,
        totalDiscs: totalDiscs ?? this.totalDiscs,
        releaseDate: releaseDate ?? this.releaseDate,
        genre: genre ?? this.genre,
        label: label ?? this.label,
        composer: composer ?? this.composer,
        copyright: copyright ?? this.copyright,
        explicit: explicit ?? this.explicit,
        comment: comment ?? this.comment,
        upc: upc ?? this.upc,
        appleMusicId: appleMusicId ?? this.appleMusicId,
        previewUrl: previewUrl ?? this.previewUrl,
        hiResCover: hiResCover ?? this.hiResCover,
      );
}

/// A playable track returned by an extension.
class Track {
  final String id;
  final String name;
  final String artists;
  final String albumName;
  final int durationMs;
  final String images;
  final String isrc;

  /// Extension that produced this track, used to route follow-up provider
  /// calls (stream resolution, lyrics, recommendations) back to its source.
  final String source;

  /// Local filesystem path for scanned device audio or offline downloads.
  /// Streaming-only tracks leave this empty.
  final String filePath;

  // Rich metadata (see [TrackMetadata]).
  final String albumArtist;
  final int trackNumber;
  final int discNumber;
  final int totalTracks;
  final int totalDiscs;
  final String releaseDate;
  final String genre;
  final String label;
  final String composer;
  final String copyright;
  final bool explicit;
  final String comment;
  final String upc;
  final String appleMusicId;
  final String previewUrl;
  final String hiResCover;

  /// Field-level provenance (`field -> provider id`) recorded while merging
  /// metadata from extensions or built-in fallbacks.
  final Map<String, String> metadataSources;

  const Track({
    required this.id,
    required this.name,
    this.artists = '',
    this.albumName = '',
    this.durationMs = 0,
    this.images = '',
    this.isrc = '',
    this.source = '',
    this.filePath = '',
    this.albumArtist = '',
    this.trackNumber = 0,
    this.discNumber = 0,
    this.totalTracks = 0,
    this.totalDiscs = 0,
    this.releaseDate = '',
    this.genre = '',
    this.label = '',
    this.composer = '',
    this.copyright = '',
    this.explicit = false,
    this.comment = '',
    this.upc = '',
    this.appleMusicId = '',
    this.previewUrl = '',
    this.hiResCover = '',
    this.metadataSources = const {},
  });

  factory Track.fromJson(Map<String, dynamic> json) {
    final rich = TrackMetadata.fromJson(json);
    final rawSources = json['metadata_sources'] ?? json['metadataSources'];
    final sources = <String, String>{};
    if (rawSources is Map) {
      for (final entry in rawSources.entries) {
        final key = '${entry.key}';
        final value = '${entry.value}';
        if (key.isNotEmpty && value.isNotEmpty) sources[key] = value;
      }
    }
    return Track(
      id: '${json['id'] ?? ''}',
      name: '${json['name'] ?? json['title'] ?? ''}',
      artists: '${json['artists'] ?? json['artist'] ?? ''}',
      albumName:
          '${json['album_name'] ?? json['albumName'] ?? json['album'] ?? ''}',
      durationMs:
          (json['duration_ms'] ?? json['durationMs'] ?? json['duration']) is num
              ? ((json['duration_ms'] ?? json['durationMs'] ?? json['duration'])
                      as num)
                  .toInt()
              : 0,
      images:
          '${json['images'] ?? json['cover_url'] ?? json['coverUrl'] ?? json['thumbnail'] ?? ''}',
      isrc: '${json['isrc'] ?? ''}',
      source: '${json['source'] ?? ''}',
      filePath: '${json['file_path'] ?? json['filePath'] ?? ''}',
      albumArtist: rich.albumArtist,
      trackNumber: rich.trackNumber,
      discNumber: rich.discNumber,
      totalTracks: rich.totalTracks,
      totalDiscs: rich.totalDiscs,
      releaseDate: rich.releaseDate,
      genre: rich.genre,
      label: rich.label,
      composer: rich.composer,
      copyright: rich.copyright,
      explicit: rich.explicit,
      comment: rich.comment,
      upc: rich.upc,
      appleMusicId: rich.appleMusicId,
      previewUrl: rich.previewUrl,
      hiResCover: rich.hiResCover,
      metadataSources: Map.unmodifiable(sources),
    );
  }

  /// Rich metadata view of this track.
  TrackMetadata get metadata => TrackMetadata(
        albumArtist: albumArtist,
        trackNumber: trackNumber,
        discNumber: discNumber,
        totalTracks: totalTracks,
        totalDiscs: totalDiscs,
        releaseDate: releaseDate,
        genre: genre,
        label: label,
        composer: composer,
        copyright: copyright,
        explicit: explicit,
        comment: comment,
        upc: upc,
        appleMusicId: appleMusicId,
        previewUrl: previewUrl,
        hiResCover: hiResCover,
      );

  /// Prefer the high-resolution cover when a provider supplied one.
  String get preferredArtworkUrl => hiResCover.isNotEmpty ? hiResCover : images;

  String get durationLabel {
    if (durationMs <= 0) return '';
    return formatDuration(Duration(milliseconds: durationMs));
  }

  Track copyWith({
    String? id,
    String? name,
    String? artists,
    String? albumName,
    int? durationMs,
    String? images,
    String? isrc,
    String? source,
    String? filePath,
    String? albumArtist,
    int? trackNumber,
    int? discNumber,
    int? totalTracks,
    int? totalDiscs,
    String? releaseDate,
    String? genre,
    String? label,
    String? composer,
    String? copyright,
    bool? explicit,
    String? comment,
    String? upc,
    String? appleMusicId,
    String? previewUrl,
    String? hiResCover,
    Map<String, String>? metadataSources,
  }) =>
      Track(
        id: id ?? this.id,
        name: name ?? this.name,
        artists: artists ?? this.artists,
        albumName: albumName ?? this.albumName,
        durationMs: durationMs ?? this.durationMs,
        images: images ?? this.images,
        isrc: isrc ?? this.isrc,
        source: source ?? this.source,
        filePath: filePath ?? this.filePath,
        albumArtist: albumArtist ?? this.albumArtist,
        trackNumber: trackNumber ?? this.trackNumber,
        discNumber: discNumber ?? this.discNumber,
        totalTracks: totalTracks ?? this.totalTracks,
        totalDiscs: totalDiscs ?? this.totalDiscs,
        releaseDate: releaseDate ?? this.releaseDate,
        genre: genre ?? this.genre,
        label: label ?? this.label,
        composer: composer ?? this.composer,
        copyright: copyright ?? this.copyright,
        explicit: explicit ?? this.explicit,
        comment: comment ?? this.comment,
        upc: upc ?? this.upc,
        appleMusicId: appleMusicId ?? this.appleMusicId,
        previewUrl: previewUrl ?? this.previewUrl,
        hiResCover: hiResCover ?? this.hiResCover,
        metadataSources: metadataSources ?? this.metadataSources,
      );

  /// Merge metadata from [candidate] without overwriting fields already set
  /// on this track. Base fields win; new rich fields/sources are filled in.
  Track mergeMissing(Track candidate) {
    return copyWith(
      name: name.isNotEmpty ? name : candidate.name,
      artists: artists.isNotEmpty ? artists : candidate.artists,
      albumName: albumName.isNotEmpty ? albumName : candidate.albumName,
      durationMs: durationMs > 0 ? durationMs : candidate.durationMs,
      images: images.isNotEmpty ? images : candidate.images,
      isrc: isrc.isNotEmpty ? isrc : candidate.isrc,
      filePath: filePath.isNotEmpty ? filePath : candidate.filePath,
      albumArtist: albumArtist.isNotEmpty ? albumArtist : candidate.albumArtist,
      trackNumber: trackNumber > 0 ? trackNumber : candidate.trackNumber,
      discNumber: discNumber > 0 ? discNumber : candidate.discNumber,
      totalTracks: totalTracks > 0 ? totalTracks : candidate.totalTracks,
      totalDiscs: totalDiscs > 0 ? totalDiscs : candidate.totalDiscs,
      releaseDate: releaseDate.isNotEmpty ? releaseDate : candidate.releaseDate,
      genre: genre.isNotEmpty ? genre : candidate.genre,
      label: label.isNotEmpty ? label : candidate.label,
      composer: composer.isNotEmpty ? composer : candidate.composer,
      copyright: copyright.isNotEmpty ? copyright : candidate.copyright,
      explicit: explicit || candidate.explicit,
      comment: comment.isNotEmpty ? comment : candidate.comment,
      upc: upc.isNotEmpty ? upc : candidate.upc,
      appleMusicId:
          appleMusicId.isNotEmpty ? appleMusicId : candidate.appleMusicId,
      previewUrl: previewUrl.isNotEmpty ? previewUrl : candidate.previewUrl,
      hiResCover: hiResCover.isNotEmpty ? hiResCover : candidate.hiResCover,
      metadataSources: {
        ...candidate.metadataSources,
        ...metadataSources,
      },
    );
  }

  /// True when any rich metadata field is populated.
  bool get hasRichMetadata => !metadata.isEmpty;

  /// Merge richer metadata from [candidate] with provenance for fields that
  /// were previously empty on this track.
  Track withMetadataFrom(Track candidate, String provider) {
    final before = this;
    final merged = mergeMissing(candidate);
    final sources = <String, String>{...merged.metadataSources};
    void record(String key, String oldValue, String newValue) {
      if (oldValue.isEmpty && newValue.isNotEmpty) sources[key] = provider;
    }

    record('artists', before.artists, merged.artists);
    record('album_name', before.albumName, merged.albumName);
    record('images', before.images, merged.images);
    record('isrc', before.isrc, merged.isrc);
    record('album_artist', before.albumArtist, merged.albumArtist);
    if (before.trackNumber <= 0 && merged.trackNumber > 0) {
      sources['track_number'] = provider;
    }
    if (before.discNumber <= 0 && merged.discNumber > 0) {
      sources['disc_number'] = provider;
    }
    if (before.totalTracks <= 0 && merged.totalTracks > 0) {
      sources['total_tracks'] = provider;
    }
    if (before.totalDiscs <= 0 && merged.totalDiscs > 0) {
      sources['total_discs'] = provider;
    }
    record('release_date', before.releaseDate, merged.releaseDate);
    record('genre', before.genre, merged.genre);
    record('label', before.label, merged.label);
    record('composer', before.composer, merged.composer);
    record('copyright', before.copyright, merged.copyright);
    if (!before.explicit && merged.explicit) sources['explicit'] = provider;
    record('comment', before.comment, merged.comment);
    record('upc', before.upc, merged.upc);
    record('apple_music_id', before.appleMusicId, merged.appleMusicId);
    record('preview_url', before.previewUrl, merged.previewUrl);
    record('hi_res_cover', before.hiResCover, merged.hiResCover);
    return merged.copyWith(metadataSources: sources);
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'artists': artists,
        'album_name': albumName,
        'duration_ms': durationMs,
        'images': images,
        'isrc': isrc,
        'source': source,
        if (filePath.isNotEmpty) 'file_path': filePath,
        if (albumArtist.isNotEmpty) 'album_artist': albumArtist,
        if (trackNumber > 0) 'track_number': trackNumber,
        if (discNumber > 0) 'disc_number': discNumber,
        if (totalTracks > 0) 'total_tracks': totalTracks,
        if (totalDiscs > 0) 'total_discs': totalDiscs,
        if (releaseDate.isNotEmpty) 'release_date': releaseDate,
        if (genre.isNotEmpty) 'genre': genre,
        if (label.isNotEmpty) 'label': label,
        if (composer.isNotEmpty) 'composer': composer,
        if (copyright.isNotEmpty) 'copyright': copyright,
        if (explicit) 'explicit': explicit,
        if (comment.isNotEmpty) 'comment': comment,
        if (upc.isNotEmpty) 'upc': upc,
        if (appleMusicId.isNotEmpty) 'apple_music_id': appleMusicId,
        if (previewUrl.isNotEmpty) 'preview_url': previewUrl,
        if (hiResCover.isNotEmpty) 'hi_res_cover': hiResCover,
        if (metadataSources.isNotEmpty) 'metadata_sources': metadataSources,
      };
}

/// One item in mixed search or home shelves (track, album, artist, playlist).
class SearchResult {
  final String id;
  final String name;
  final String artists;
  final String subtitle;
  final String itemType;
  final String coverUrl;
  final String albumName;
  final String albumType;
  final String releaseDate;
  final int durationMs;
  final bool isTopResult;
  final String source;
  final String isrc;
  final TrackMetadata metadata;

  const SearchResult({
    required this.id,
    required this.name,
    this.artists = '',
    this.subtitle = '',
    this.itemType = 'track',
    this.coverUrl = '',
    this.albumName = '',
    this.albumType = '',
    this.releaseDate = '',
    this.durationMs = 0,
    this.isTopResult = false,
    this.source = '',
    this.isrc = '',
    this.metadata = const TrackMetadata(),
  });

  factory SearchResult.fromJson(Map<String, dynamic> json) => SearchResult(
        id: '${json['id'] ?? ''}',
        name: '${json['name'] ?? ''}',
        artists: '${json['artists'] ?? ''}',
        subtitle: '${json['subtitle'] ?? ''}',
        itemType: '${json['item_type'] ?? 'track'}',
        coverUrl: '${json['cover_url'] ?? json['images'] ?? ''}',
        albumName: '${json['album_name'] ?? ''}',
        albumType: '${json['album_type'] ?? ''}',
        releaseDate: '${json['release_date'] ?? ''}',
        durationMs: (json['duration_ms'] as num?)?.toInt() ?? 0,
        isTopResult: json['is_top_result'] == true,
        source: '${json['source'] ?? ''}',
        isrc: '${json['isrc'] ?? ''}',
        metadata: TrackMetadata.fromJson(json),
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'artists': artists,
        'subtitle': subtitle,
        'item_type': itemType,
        'cover_url': coverUrl,
        'album_name': albumName,
        'album_type': albumType,
        'release_date': releaseDate,
        'duration_ms': durationMs,
        'is_top_result': isTopResult,
        'source': source,
        if (isrc.isNotEmpty) 'isrc': isrc,
        ...metadata.toJson(),
      };

  /// Formatted YT Music subtitle line (e.g. "Artist • 31M plays" or "EP • Artist").
  String get displaySubtitle {
    final sub = subtitle.trim();
    if (sub.isNotEmpty) return sub;
    if (itemType == 'album') {
      final kind = switch (albumType.toLowerCase()) {
        'ep' => 'EP',
        'single' => 'Single',
        _ => 'Album',
      };
      return artists.isNotEmpty ? '$kind • $artists' : kind;
    }
    if (artists.isNotEmpty) return artists;
    if (itemType == 'track') return 'Unknown artist';
    if (itemType.isEmpty) return 'Unknown';
    return itemType[0].toUpperCase() + itemType.substring(1);
  }

  Track toTrack() {
    final rich = metadata;
    return Track(
      id: id,
      name: name,
      artists: artists,
      albumName: albumName,
      durationMs: durationMs,
      images: coverUrl,
      isrc: isrc,
      source: source,
      albumArtist: rich.albumArtist,
      trackNumber: rich.trackNumber,
      discNumber: rich.discNumber,
      totalTracks: rich.totalTracks,
      totalDiscs: rich.totalDiscs,
      releaseDate: releaseDate.isNotEmpty ? releaseDate : rich.releaseDate,
      genre: rich.genre,
      label: rich.label,
      composer: rich.composer,
      copyright: rich.copyright,
      explicit: rich.explicit,
      comment: rich.comment,
      upc: rich.upc,
      appleMusicId: rich.appleMusicId,
      previewUrl: rich.previewUrl,
      hiResCover: rich.hiResCover,
    );
  }

  IconData get icon {
    switch (itemType) {
      case 'album':
        return Icons.album_rounded;
      case 'artist':
        return Icons.person_rounded;
      case 'playlist':
        return Icons.queue_music_rounded;
      default:
        return Icons.music_note_rounded;
    }
  }
}

/// One shelf in the YouTube Music-style home feed.
class HomeShelf {
  final String title;
  final String layout; // "list" or "carousel"
  final String action; // "play_all", "more", or ""
  final String moreBrowseId;
  final String moreParams;
  final List<SearchResult> items;

  const HomeShelf({
    required this.title,
    this.layout = 'carousel',
    this.action = '',
    this.moreBrowseId = '',
    this.moreParams = '',
    this.items = const [],
  });

  factory HomeShelf.fromJson(Map<String, dynamic> json) => HomeShelf(
        title: '${json['title'] ?? ''}',
        layout: '${json['layout'] ?? 'carousel'}',
        action: '${json['action'] ?? ''}',
        moreBrowseId: '${json['more_browse_id'] ?? ''}',
        moreParams: '${json['more_params'] ?? ''}',
        items: ((json['items'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => SearchResult.fromJson(Map<String, dynamic>.from(e)))
            .where((e) => e.id.isNotEmpty)
            .toList(),
      );

  Map<String, dynamic> toJson() => {
        'title': title,
        'layout': layout,
        'action': action,
        'more_browse_id': moreBrowseId,
        'more_params': moreParams,
        'items': items.map((e) => e.toJson()).toList(),
      };
}

/// Cached home feed snapshot returned by `getHomeFeed`.
class HomeFeed {
  final List<HomeShelf> shelves;
  final String region;
  final int updatedAtMs;

  const HomeFeed({
    this.shelves = const [],
    this.region = 'IN',
    this.updatedAtMs = 0,
  });

  factory HomeFeed.fromJson(Map<String, dynamic> json) => HomeFeed(
        shelves: ((json['shelves'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => HomeShelf.fromJson(Map<String, dynamic>.from(e)))
            .where((s) => s.title.isNotEmpty && s.items.isNotEmpty)
            .toList(),
        region: '${json['region'] ?? 'IN'}',
        updatedAtMs: (json['updatedAtMs'] as num?)?.toInt() ??
            DateTime.now().millisecondsSinceEpoch,
      );

  Map<String, dynamic> toJson() => {
        'shelves': shelves.map((s) => s.toJson()).toList(),
        'region': region,
        'updatedAtMs': updatedAtMs,
      };
}

/// Lyrics response returned by `getLyrics`.
class LyricsResult {
  final bool success;
  final String lyrics;
  final String source;

  const LyricsResult({
    this.success = false,
    this.lyrics = '',
    this.source = '',
  });

  factory LyricsResult.fromJson(Map<String, dynamic> json) => LyricsResult(
        success:
            json['success'] == true && '${json['lyrics'] ?? ''}'.isNotEmpty,
        lyrics: '${json['lyrics'] ?? ''}',
        source: '${json['source'] ?? ''}',
      );
}

/// Album or playlist with its track list.
class Collection {
  final String id;
  final String name;
  final String artists;
  final String coverUrl;
  final String albumType;
  final List<Track> tracks;
  final String source;

  const Collection({
    required this.id,
    required this.name,
    this.artists = '',
    this.coverUrl = '',
    this.albumType = 'album',
    this.tracks = const [],
    this.source = '',
  });

  factory Collection.fromJson(Map<String, dynamic> json) => Collection(
        id: '${json['id'] ?? ''}',
        name: '${json['name'] ?? ''}',
        artists: '${json['artists'] ?? json['owner'] ?? ''}',
        coverUrl: '${json['cover_url'] ?? json['images'] ?? ''}',
        albumType: '${json['album_type'] ?? 'album'}',
        tracks: ((json['tracks'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => Track.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        source: '${json['source'] ?? ''}',
      );
}

/// Album card shown on artist pages.
class AlbumRef {
  final String id;
  final String name;
  final String coverUrl;
  final String albumType;
  final String releaseDate;
  final String source;

  const AlbumRef({
    required this.id,
    required this.name,
    this.coverUrl = '',
    this.albumType = 'album',
    this.releaseDate = '',
    this.source = '',
  });

  factory AlbumRef.fromJson(Map<String, dynamic> json) => AlbumRef(
        id: '${json['id'] ?? ''}',
        name: '${json['name'] ?? ''}',
        coverUrl: '${json['cover_url'] ?? json['images'] ?? ''}',
        albumType: '${json['album_type'] ?? 'album'}',
        releaseDate: '${json['release_date'] ?? ''}',
        source: '${json['source'] ?? ''}',
      );
}

/// User-created local playlist stored in [LibraryStore].
class UserPlaylist {
  final String id;
  final String name;
  final List<Track> tracks;
  final int createdAtMs;

  const UserPlaylist({
    required this.id,
    required this.name,
    this.tracks = const [],
    this.createdAtMs = 0,
  });

  factory UserPlaylist.fromJson(Map<String, dynamic> json) => UserPlaylist(
        id: '${json['id'] ?? ''}',
        name: '${json['name'] ?? 'Playlist'}',
        createdAtMs: (json['createdAtMs'] as num?)?.toInt() ?? 0,
        tracks: ((json['tracks'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => Track.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'createdAtMs': createdAtMs,
        'tracks': tracks.map((t) => t.toJson()).toList(),
      };

  UserPlaylist copyWith({String? name, List<Track>? tracks}) => UserPlaylist(
        id: id,
        name: name ?? this.name,
        tracks: tracks ?? this.tracks,
        createdAtMs: createdAtMs,
      );
}

/// One condition inside a saved smart playlist.
class SmartPlaylistRule {
  /// Track field to evaluate: title, artist, album, album_artist, genre, isrc,
  /// liked, downloaded, local, explicit, isExplicit, playCount,
  /// completedCount, skipCount, lastPlayedDays, durationMinutes,
  /// releaseYear.
  final String field;

  /// Comparison operator: contains, not_contains, equals, not_equals,
  /// starts_with, is, is_not, gte, lte, eq, gt, lt, within, older_than,
  /// never, played.
  final String operator;
  final String value;

  const SmartPlaylistRule({
    required this.field,
    required this.operator,
    this.value = '',
  });

  factory SmartPlaylistRule.fromJson(Map<String, dynamic> json) =>
      SmartPlaylistRule(
        field: '${json['field'] ?? ''}',
        operator: '${json['operator'] ?? json['op'] ?? 'contains'}',
        value: '${json['value'] ?? ''}',
      );

  Map<String, dynamic> toJson() => {
        'field': field,
        'operator': operator,
        'value': value,
      };

  SmartPlaylistRule copyWith(
          {String? field, String? operator, String? value}) =>
      SmartPlaylistRule(
        field: field ?? this.field,
        operator: operator ?? this.operator,
        value: value ?? this.value,
      );
}

/// Saved rule-based playlist. Evaluation happens at render time against the
/// current library, downloads, local scan and play statistics.
class SmartPlaylist {
  final String id;
  final String name;
  final List<SmartPlaylistRule> rules;
  final bool matchAll;
  final String sortBy;
  final bool descending;
  final int limit;
  final int createdAtMs;

  const SmartPlaylist({
    required this.id,
    required this.name,
    this.rules = const [],
    this.matchAll = true,
    this.sortBy = 'title',
    this.descending = false,
    this.limit = 100,
    this.createdAtMs = 0,
  });

  factory SmartPlaylist.fromJson(Map<String, dynamic> json) => SmartPlaylist(
        id: '${json['id'] ?? ''}',
        name: '${json['name'] ?? 'Smart playlist'}',
        rules: ((json['rules'] as List?) ?? const [])
            .whereType<Map>()
            .map(
              (entry) =>
                  SmartPlaylistRule.fromJson(Map<String, dynamic>.from(entry)),
            )
            .where((rule) => rule.field.isNotEmpty)
            .toList(growable: false),
        matchAll: json['matchAll'] != false && json['match_all'] != false,
        sortBy: '${json['sortBy'] ?? json['sort_by'] ?? 'title'}',
        descending: json['descending'] == true || json['descending'] == 'true',
        limit: ((json['limit'] as num?)?.toInt() ?? 100).clamp(1, 1000),
        createdAtMs:
            ((json['createdAtMs'] ?? json['created_at_ms']) as num?)?.toInt() ??
                0,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'rules': rules.map((rule) => rule.toJson()).toList(),
        'matchAll': matchAll,
        'sortBy': sortBy,
        'descending': descending,
        'limit': limit,
        'createdAtMs': createdAtMs,
      };

  SmartPlaylist copyWith({
    String? name,
    List<SmartPlaylistRule>? rules,
    bool? matchAll,
    String? sortBy,
    bool? descending,
    int? limit,
  }) =>
      SmartPlaylist(
        id: id,
        name: name ?? this.name,
        rules: rules ?? this.rules,
        matchAll: matchAll ?? this.matchAll,
        sortBy: sortBy ?? this.sortBy,
        descending: descending ?? this.descending,
        limit: limit ?? this.limit,
        createdAtMs: createdAtMs,
      );
}

/// A bookmarked album or playlist in the user's library.
class SavedCollection {
  final String id;
  final String kind; // "album" or "playlist"
  final String name;
  final String artists;
  final String coverUrl;
  final String source;

  const SavedCollection({
    required this.id,
    required this.kind,
    required this.name,
    this.artists = '',
    this.coverUrl = '',
    this.source = '',
  });

  factory SavedCollection.fromJson(Map<String, dynamic> json) =>
      SavedCollection(
        id: '${json['id'] ?? ''}',
        kind: '${json['kind'] ?? 'album'}',
        name: '${json['name'] ?? ''}',
        artists: '${json['artists'] ?? ''}',
        coverUrl: '${json['coverUrl'] ?? ''}',
        source: '${json['source'] ?? ''}',
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'kind': kind,
        'name': name,
        'artists': artists,
        'coverUrl': coverUrl,
        'source': source,
      };
}

/// Artist page data.
class Artist {
  final String id;
  final String name;
  final String imageUrl;
  final List<Track> topSongs;
  final List<AlbumRef> albums;
  final String source;

  const Artist({
    required this.id,
    required this.name,
    this.imageUrl = '',
    this.topSongs = const [],
    this.albums = const [],
    this.source = '',
  });

  factory Artist.fromJson(Map<String, dynamic> json) => Artist(
        id: '${json['id'] ?? ''}',
        name: '${json['name'] ?? ''}',
        imageUrl: '${json['image_url'] ?? json['images'] ?? ''}',
        topSongs: ((json['top_songs'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => Track.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        albums: ((json['albums'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => AlbumRef.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        source: '${json['source'] ?? ''}',
      );
}

/// A resolved audio stream with complete diagnostic metadata.
class StreamInfo {
  final bool success;
  final String error;
  final String errorType;
  final String url;
  final String hlsUrl;
  final String hlsMasterUrl;
  final String format;
  final String mimeType;
  final String quality;
  final int bitrate;
  final int itag;
  final String title;
  final String artist;
  final String coverUrl;
  final String viewCount;
  final String channelId;
  final String client;
  final String userAgent;
  final int durationMs;
  final int expiresAtMs;
  final int resolvedAtMs;

  // --- Widevine DRM fields (Amazon Music / Media3) ---
  final bool drm;
  final String drmScheme;
  final String drmUuid;
  final String licenseServerUrl;
  final String pssh;
  final Map<String, String> keyRequestProperties;
  final String manifestUrl;
  final String streamType;

  /// Pre-resolved Apple media playlist URL/body (in-memory only) so the
  /// native player does not fetch the master and media playlists again.
  final String hlsMediaUrl;
  final String hlsMediaPlaylist;

  /// Optional request headers (for example provider auth) needed to fetch the
  /// audio stream. Never displayed in UI or logs.
  final Map<String, String> headers;

  const StreamInfo({
    this.success = true,
    this.error = '',
    this.errorType = '',
    required this.url,
    this.hlsUrl = '',
    this.hlsMasterUrl = '',
    this.format = '',
    this.mimeType = '',
    this.quality = '',
    this.bitrate = 0,
    this.itag = 0,
    this.title = '',
    this.artist = '',
    this.coverUrl = '',
    this.viewCount = '',
    this.channelId = '',
    this.client = '',
    this.userAgent = '',
    this.durationMs = 0,
    this.expiresAtMs = 0,
    this.resolvedAtMs = 0,
    // DRM defaults
    this.drm = false,
    this.drmScheme = '',
    this.drmUuid = '',
    this.licenseServerUrl = '',
    this.pssh = '',
    this.keyRequestProperties = const {},
    this.manifestUrl = '',
    this.streamType = 'segmented',
    this.hlsMediaUrl = '',
    this.hlsMediaPlaylist = '',
    this.headers = const {},
  });

  factory StreamInfo.fromJson(Map<String, dynamic> json) {
    final url = '${json['url'] ?? ''}';
    final hlsUrl = '${json['hls_url'] ?? ''}';
    final hlsMasterUrl = '${json['hls_master_url'] ?? ''}';
    final manifestUrl = '${json['manifest_url'] ?? ''}';
    final explicitOk =
        json.containsKey('success') ? json['success'] == true : true;
    final hasPlayable = url.isNotEmpty ||
        hlsUrl.isNotEmpty ||
        hlsMasterUrl.isNotEmpty ||
        manifestUrl.isNotEmpty;
    final primaryUri = hlsUrl.isNotEmpty
        ? hlsUrl
        : (hlsMasterUrl.isNotEmpty
            ? hlsMasterUrl
            : (manifestUrl.isNotEmpty ? manifestUrl : url));
    final rawProps = json['key_request_properties'];
    final Map<String, String> props = {};
    if (rawProps is Map) {
      rawProps.forEach((k, v) => props['$k'] = '$v');
    }
    final rawHeaders = json['headers'];
    final Map<String, String> headers = {};
    if (rawHeaders is Map) {
      rawHeaders.forEach((k, v) {
        final key = '$k'.trim();
        final value = '$v';
        if (key.isNotEmpty && value.isNotEmpty) headers[key] = value;
      });
    }
    return StreamInfo(
      success: explicitOk && hasPlayable,
      error: '${json['error'] ?? ''}',
      errorType: '${json['error_type'] ?? ''}',
      url: url,
      hlsUrl: hlsUrl,
      hlsMasterUrl: hlsMasterUrl,
      format: '${json['format'] ?? ''}',
      mimeType: '${json['mime_type'] ?? ''}',
      quality: '${json['quality'] ?? ''}',
      bitrate: (json['bitrate'] as num?)?.toInt() ?? 0,
      itag: (json['itag'] as num?)?.toInt() ?? 0,
      title: '${json['title'] ?? ''}',
      artist: '${json['artist'] ?? ''}',
      coverUrl: '${json['cover_url'] ?? ''}',
      viewCount: '${json['view_count'] ?? ''}',
      channelId: '${json['channel_id'] ?? ''}',
      client: '${json['client'] ?? ''}',
      userAgent: '${json['user_agent'] ?? ''}',
      durationMs: (json['duration_ms'] as num?)?.toInt() ?? 0,
      expiresAtMs: parseStreamExpiryMs(primaryUri),
      resolvedAtMs: DateTime.now().millisecondsSinceEpoch,
      // DRM fields
      drm: json['drm'] == true,
      drmScheme: '${json['drm_scheme'] ?? ''}',
      drmUuid: '${json['drm_uuid'] ?? ''}',
      licenseServerUrl: '${json['license_server_url'] ?? ''}',
      pssh: '${json['pssh'] ?? ''}',
      keyRequestProperties: props,
      manifestUrl: manifestUrl,
      streamType: '${json['stream_type'] ?? 'segmented'}',
      hlsMediaUrl:
          '${json['hls_media_url'] ?? json['media_playlist_url'] ?? ''}',
      hlsMediaPlaylist:
          '${json['hls_media_playlist'] ?? json['media_playlist'] ?? ''}',
      headers: headers,
    );
  }

  bool get isHls =>
      format == 'hls' || hlsUrl.isNotEmpty || hlsMasterUrl.isNotEmpty;

  /// True for DASH (.mpd) streams (would use DashAudioSource).
  bool get isDash {
    if (streamType == 'DASH') return true;
    final mPath = Uri.tryParse(manifestUrl)?.path.toLowerCase() ?? '';
    final uPath = Uri.tryParse(url)?.path.toLowerCase() ?? '';
    return mPath.endsWith('.mpd') || uPath.endsWith('.mpd');
  }

  bool get hasPlayableUri =>
      hlsUrl.isNotEmpty ||
      hlsMasterUrl.isNotEmpty ||
      manifestUrl.isNotEmpty ||
      url.isNotEmpty;

  /// True when this stream needs Widevine DRM before it can be played.
  bool get needsDrm => drm && licenseServerUrl.isNotEmpty && pssh.isNotEmpty;

  int get bitrateKbps => bitrate > 0 ? (bitrate / 1000).round() : 0;

  /// True when the signed stream URL is still valid for at least 5 minutes.
  bool get isFresh {
    if (!success || !hasPlayableUri) return false;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (expiresAtMs > 0) {
      return now < expiresAtMs - 5 * 60 * 1000;
    }
    return now - resolvedAtMs < 30 * 60 * 1000;
  }

  String get hlsSourceUri {
    if (hlsUrl.isNotEmpty) return hlsUrl;
    if (hlsMasterUrl.isNotEmpty) return hlsMasterUrl;
    return url;
  }

  String get host => Uri.tryParse(playerUri)?.host ?? '';

  /// The URI to feed the player: DASH manifest for DASH streams, HLS playlist
  /// for HLS, otherwise the direct URL.
  String get playerUri {
    if (isDash && manifestUrl.isNotEmpty) return manifestUrl;
    if (isHls) return hlsSourceUri;
    return url;
  }
}
