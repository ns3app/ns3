import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import '../models.dart';
import 'app_log.dart';
import 'artwork_cache.dart';
import 'audio_tagger.dart';
import 'lyric_models.dart';
import 'lyrics_service.dart';
import 'metadata_service.dart';

const int _maxCoverBytes = 16 * 1024 * 1024;

/// Fetched cover artwork in a format embeddable in audio tags.
class CoverArtwork {
  final Uint8List bytes;
  final String mimeType;
  final String extension;

  const CoverArtwork({
    required this.bytes,
    required this.mimeType,
    required this.extension,
  });

  static CoverArtwork? fromBytes(
    List<int> bytes, {
    String mimeType = '',
  }) {
    if (bytes.isEmpty || bytes.length > _maxCoverBytes) return null;
    final data = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
    bool starts(List<int> magic) {
      if (data.length < magic.length) return false;
      for (var i = 0; i < magic.length; i++) {
        if (data[i] != magic[i]) return false;
      }
      return true;
    }

    if (starts(const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])) {
      return CoverArtwork(bytes: data, mimeType: 'image/png', extension: 'png');
    }
    if (starts(const [0xFF, 0xD8, 0xFF])) {
      return CoverArtwork(
          bytes: data, mimeType: 'image/jpeg', extension: 'jpg');
    }
    if (starts(const [0x47, 0x49, 0x46, 0x38])) {
      return CoverArtwork(bytes: data, mimeType: 'image/gif', extension: 'gif');
    }
    if (starts(const [0x42, 0x4D])) {
      return CoverArtwork(bytes: data, mimeType: 'image/bmp', extension: 'bmp');
    }
    if (starts(const [0x49, 0x49, 0x2A, 0x00]) ||
        starts(const [0x4D, 0x4D, 0x00, 0x2A])) {
      return CoverArtwork(
          bytes: data, mimeType: 'image/tiff', extension: 'tif');
    }
    final normalized = mimeType.trim().toLowerCase().split(';').first.trim();
    switch (normalized) {
      case 'image/jpeg':
      case 'image/jpg':
        return CoverArtwork(
          bytes: data,
          mimeType: 'image/jpeg',
          extension: 'jpg',
        );
      case 'image/png':
        return CoverArtwork(
            bytes: data, mimeType: 'image/png', extension: 'png');
      case 'image/gif':
        return CoverArtwork(
            bytes: data, mimeType: 'image/gif', extension: 'gif');
      case 'image/bmp':
        return CoverArtwork(
            bytes: data, mimeType: 'image/bmp', extension: 'bmp');
      case 'image/tiff':
        return CoverArtwork(
          bytes: data,
          mimeType: 'image/tiff',
          extension: 'tif',
        );
    }
    return null;
  }
}

/// Inputs supplied by [DownloadsManager] once a download is finalized on disk.
class DownloadPostProcessInput {
  final Track track;
  final String directory;
  final String audioFileName;
  final bool isHls;
  final String format;
  final bool Function() isCancelled;

  const DownloadPostProcessInput({
    required this.track,
    required this.directory,
    required this.audioFileName,
    required this.isHls,
    required this.format,
    this.isCancelled = _neverCancelled,
  });

  static bool _neverCancelled() => false;
}

/// Enriched metadata plus embedded/sidecar tagging outcome persisted on the
/// download entry. Post-processing is best-effort: failures never fail the
/// download itself.
class DownloadPostProcessResult {
  final Track track;
  final bool embeddedTags;
  final bool embeddedCover;
  final bool embeddedLyrics;
  final String tagError;
  final String coverFile;
  final String lyricsFile;

  const DownloadPostProcessResult({
    required this.track,
    this.embeddedTags = false,
    this.embeddedCover = false,
    this.embeddedLyrics = false,
    this.tagError = '',
    this.coverFile = '',
    this.lyricsFile = '',
  });

  factory DownloadPostProcessResult.unchanged(
    Track track, {
    String tagError = '',
  }) =>
      DownloadPostProcessResult(track: track, tagError: tagError);
}

typedef DownloadPostProcessor = Future<DownloadPostProcessResult> Function(
  DownloadPostProcessInput input,
);

typedef CoverArtworkFetcher = Future<CoverArtwork?> Function(Track track);

typedef LyricsSidecarWriter = Future<File?> Function({
  required String directory,
  required String audioFileName,
  required SyncedLyrics lyrics,
});

/// No-op post-processor used by offline unit-test managers and as a safe
/// fallback when no backend/pipeline is configured.
Future<DownloadPostProcessResult> noOpDownloadPostProcessor(
  DownloadPostProcessInput input,
) async =>
    DownloadPostProcessResult.unchanged(input.track);

/// Orchestrates metadata enrichment, cover fetching, `.lrc` sidecar writing
/// and embedded audio tagging after a download completes.
///
/// Every stage is independently guarded and timeout-bounded. A failure in one
/// stage (for example an unsupported container or offline metadata provider)
/// still lets the remaining stages run and never fails the download itself.
class DownloadEnrichmentPipeline {
  DownloadEnrichmentPipeline({
    Future<Track> Function(Track track)? enrichTrack,
    Future<SyncedLyrics> Function(Track track)? fetchLyrics,
    CoverArtworkFetcher? fetchCover,
    AudioTagWrite? writeTags,
    LyricsSidecarWriter? writeLyricsSidecar,
    this.metadataTimeout = const Duration(seconds: 12),
    this.lyricsTimeout = const Duration(seconds: 15),
    this.coverTimeout = const Duration(seconds: 8),
  })  : _enrichTrack =
            enrichTrack ?? ((track) => MetadataService.instance.enrich(track)),
        _fetchLyrics =
            fetchLyrics ?? ((track) => LyricsService.instance.load(track)),
        _fetchCover = fetchCover ?? fetchTrackCoverArtwork,
        _writeTags = writeTags ?? AudioTagger.instance.writeTags,
        _writeLyricsSidecar =
            writeLyricsSidecar ?? LyricsService.instance.writeLrcSidecar;

  static final DownloadEnrichmentPipeline standard =
      DownloadEnrichmentPipeline();

  final Future<Track> Function(Track track) _enrichTrack;
  final Future<SyncedLyrics> Function(Track track) _fetchLyrics;
  final CoverArtworkFetcher _fetchCover;
  final AudioTagWrite _writeTags;
  final LyricsSidecarWriter _writeLyricsSidecar;
  final Duration metadataTimeout;
  final Duration lyricsTimeout;
  final Duration coverTimeout;

  Future<DownloadPostProcessResult> process(
    DownloadPostProcessInput input,
  ) async {
    var track = input.track;

    if (!input.isCancelled()) {
      try {
        final enriched = await _enrichTrack(track).timeout(metadataTimeout);
        if (enriched.id.isNotEmpty || track.id.isEmpty) track = enriched;
      } catch (error) {
        AppLog.instance.debug(
          'downloads',
          'metadata enrichment skipped for ${track.id}: $error',
        );
      }
    }
    if (input.isCancelled()) {
      return DownloadPostProcessResult.unchanged(track);
    }

    var lyrics = const SyncedLyrics();
    if (!input.isCancelled()) {
      try {
        lyrics = await _fetchLyrics(track).timeout(lyricsTimeout);
      } catch (error) {
        AppLog.instance.debug(
          'downloads',
          'lyrics lookup skipped for ${track.id}: $error',
        );
      }
    }
    if (input.isCancelled()) {
      return DownloadPostProcessResult.unchanged(track);
    }

    CoverArtwork? cover;
    if (!input.isCancelled()) {
      try {
        cover = await _fetchCover(track).timeout(coverTimeout);
      } catch (error) {
        AppLog.instance.debug(
          'downloads',
          'cover fetch skipped for ${track.id}: $error',
        );
      }
    }
    if (input.isCancelled()) {
      return DownloadPostProcessResult.unchanged(track);
    }

    final warnings = <String>[];
    String coverFile = '';
    File? storedCover;
    if (cover != null && cover.bytes.isNotEmpty) {
      try {
        final extension = _safeExtension(cover.extension, 'jpg');
        final name = 'cover.$extension';
        final file = File('${input.directory}${Platform.pathSeparator}$name');
        final tmp = File('${file.path}.tmp');
        await tmp.writeAsBytes(cover.bytes, flush: true);
        await tmp.rename(file.path);
        coverFile = name;
        storedCover = file;
      } catch (error) {
        warnings.add('cover save failed: ${_shortError(error)}');
      }
    }

    String lyricsFile = '';
    String? lyricsText;
    if (lyrics.hasLyrics || lyrics.isInstrumental) {
      final serialized = lyrics.toLrc();
      if (serialized.trim().isNotEmpty) {
        lyricsText = serialized;
        try {
          final sidecar = await _writeLyricsSidecar(
            directory: input.directory,
            audioFileName: input.audioFileName,
            lyrics: lyrics,
          );
          if (sidecar != null) lyricsFile = _baseName(sidecar.path);
        } catch (error) {
          warnings.add('lyrics sidecar failed: ${_shortError(error)}');
        }
      }
    }

    var embeddedTags = false;
    var embeddedCover = false;
    var embeddedLyrics = false;
    if (!input.isCancelled() && !input.isHls) {
      final audioPath =
          '${input.directory}${Platform.pathSeparator}${input.audioFileName}';
      try {
        final result = await _writeTags(
          path: audioPath,
          track: track,
          coverPath: storedCover?.path,
          coverMime: storedCover == null ? null : cover?.mimeType,
          lyrics: lyricsText,
        );
        embeddedTags = true;
        embeddedCover = result.hasCover;
        embeddedLyrics = result.hasLyrics;
        warnings.addAll(result.warnings);
      } catch (error) {
        warnings.add(_shortError(error));
        AppLog.instance.debug(
          'downloads',
          'embedded tagging skipped for ${track.id}: $error',
        );
      }
    }

    return DownloadPostProcessResult(
      track: track,
      embeddedTags: embeddedTags,
      embeddedCover: embeddedCover,
      embeddedLyrics: embeddedLyrics,
      tagError: warnings.join('; '),
      coverFile: coverFile,
      lyricsFile: lyricsFile,
    );
  }
}

/// Fetches crisp cover artwork for [track] using a conservative size cap.
Future<CoverArtwork?> fetchTrackCoverArtwork(Track track) async {
  final raw = track.preferredArtworkUrl.trim();
  if (raw.isEmpty) return null;
  final parsed = Uri.tryParse(raw);
  if (parsed == null || (parsed.scheme != 'http' && parsed.scheme != 'https')) {
    return null;
  }
  final uri = Uri.parse(originalArtworkUrl(raw));
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
  try {
    final request =
        await client.getUrl(uri).timeout(const Duration(seconds: 6));
    request.headers.set(HttpHeaders.userAgentHeader, 'ns3/1.0 (artwork)');
    request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
    request.headers.set(
      HttpHeaders.acceptHeader,
      'image/jpeg,image/png,image/gif,image/bmp,image/tiff,*/*;q=0.4',
    );
    final response = await request.close().timeout(const Duration(seconds: 6));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      await response
          .drain<void>()
          .timeout(const Duration(seconds: 2))
          .catchError((_) {});
      return null;
    }
    if (response.contentLength > _maxCoverBytes) {
      await response
          .drain<void>()
          .timeout(const Duration(seconds: 2))
          .catchError((_) {});
      return null;
    }
    final builder = BytesBuilder(copy: false);
    await for (final chunk in response.timeout(const Duration(seconds: 8))) {
      builder.add(chunk);
      if (builder.length > _maxCoverBytes) return null;
    }
    final mime = response.headers.value(HttpHeaders.contentTypeHeader) ?? '';
    return CoverArtwork.fromBytes(builder.takeBytes(), mimeType: mime);
  } catch (error) {
    AppLog.instance.debug(
      'downloads',
      'cover fetch failed for ${track.id}: $error',
    );
    return null;
  } finally {
    client.close(force: true);
  }
}

String _safeExtension(String raw, String fallback) {
  final cleaned = raw.trim().toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
  if (cleaned.isEmpty) return fallback;
  return cleaned.length > 5 ? cleaned.substring(0, 5) : cleaned;
}

String _baseName(String path) {
  final normalized = path.replaceAll('\\', '/');
  final index = normalized.lastIndexOf('/');
  return index >= 0 ? normalized.substring(index + 1) : normalized;
}

String _shortError(Object error) {
  var text = '$error'
      .replaceFirst(RegExp(r'^Exception:\s*'), '')
      .replaceFirst(RegExp(r'^StateError:\s*'), '')
      .replaceAll(RegExp(r'https?://\S+'), '[url]')
      .trim();
  if (text.isEmpty) text = 'post-processing failed';
  if (text.length > 240) text = '${text.substring(0, 240)}…';
  return text;
}
