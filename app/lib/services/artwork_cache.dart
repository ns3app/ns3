import 'dart:async';

import 'package:flutter/widgets.dart';

import 'app_log.dart';

/// Requests crisp high-resolution artwork from YouTube's CDN while keeping
/// memory usage reasonable (1080px square instead of multi-megapixel `=s0`).
String originalArtworkUrl(String url) {
  if (!url.contains('googleusercontent.com')) return url;
  return url.replaceFirst(RegExp(r'=w\d+-h\d+.*$'), '=w1080-h1080-l90-rj');
}

/// Fast small thumbnail URL for instant frame-0 previews and preloading.
String thumbnailArtworkUrl(String url) {
  if (!url.contains('googleusercontent.com')) return url;
  return url.replaceFirst(RegExp(r'=w\d+-h\d+.*$'), '=w240-h240-l90-rj');
}

/// Keeps the current track's and upcoming queue tracks' decoded artwork pinned
/// in memory so opening Now Playing and skipping tracks shows art instantaneously.
class ArtworkCache {
  ArtworkCache._();

  static final ArtworkCache instance = ArtworkCache._();

  static const int _maxPinned = 10;
  final Map<String, _PinnedEntry> _pins = {};

  String? _primaryFullUrl;
  String? _primaryThumbUrl;
  String? get pinnedUrl => _primaryFullUrl ?? _primaryThumbUrl;

  /// Preloads and pins both the fast 240px preview and crisp 1080px artwork
  /// for [rawUrl] using the exact cache keys requested by `_HighResArt`.
  void pin(String rawUrl) {
    final fullUrl = originalArtworkUrl(rawUrl);
    final thumbUrl = thumbnailArtworkUrl(rawUrl);
    if (fullUrl.isEmpty && thumbUrl.isEmpty) return;
    _primaryFullUrl = fullUrl.isNotEmpty ? fullUrl : null;
    _primaryThumbUrl = thumbUrl.isNotEmpty ? thumbUrl : null;
    if (thumbUrl.isNotEmpty) {
      _ensurePinned(
        key: 'thumb|$thumbUrl',
        provider: ResizeImage(
          NetworkImage(thumbUrl),
          width: 240,
          height: 240,
        ),
        url: thumbUrl,
        tag: 'primary-thumb',
      );
    }
    if (fullUrl.isNotEmpty) {
      _ensurePinned(
        key: 'full|$fullUrl',
        provider: ResizeImage(NetworkImage(fullUrl), width: 1080),
        url: fullUrl,
        tag: 'primary-full',
      );
    }
    _trim();
  }

  /// Pre-warm both thumbnail and 1080px artwork for upcoming queue tracks so
  /// skipping songs displays crisp artwork instantaneously with zero blank frame.
  void prefetchMany(Iterable<String> rawUrls) {
    for (final raw in rawUrls) {
      final thumbUrl = thumbnailArtworkUrl(raw);
      final fullUrl = originalArtworkUrl(raw);
      if (thumbUrl.isNotEmpty) {
        _ensurePinned(
          key: 'thumb|$thumbUrl',
          provider: ResizeImage(
            NetworkImage(thumbUrl),
            width: 240,
            height: 240,
          ),
          url: thumbUrl,
          tag: 'prefetch-thumb',
        );
      }
      if (fullUrl.isNotEmpty) {
        _ensurePinned(
          key: 'full|$fullUrl',
          provider: ResizeImage(NetworkImage(fullUrl), width: 1080),
          url: fullUrl,
          tag: 'prefetch-full',
        );
      }
    }
    _trim();
  }

  void _ensurePinned({
    required String key,
    required ImageProvider provider,
    required String url,
    required String tag,
  }) {
    final existing = _pins.remove(key);
    if (existing != null) {
      _pins[key] = existing;
      return;
    }
    final stream = provider.resolve(ImageConfiguration.empty);
    late final ImageStreamListener listener;
    final entry = _PinnedEntry(stream: stream);
    listener = ImageStreamListener(
      (info, synchronousCall) {
        info.dispose();
        if (_pins[key] == entry) {
          AppLog.instance.debug(
            'artwork',
            'pinned ($tag) ${Uri.tryParse(url)?.host}',
          );
        }
      },
      onError: (error, stack) {
        if (_pins[key] != entry) return;
        scheduleMicrotask(() {
          if (_pins[key] == entry) {
            _pins.remove(key);
            stream.removeListener(listener);
          }
        });
      },
    );
    entry.listener = listener;
    _pins[key] = entry;
    stream.addListener(listener);
  }

  void _trim() {
    while (_pins.length > _maxPinned) {
      final primaryFull = _primaryFullUrl;
      final primaryThumb = _primaryThumbUrl;
      final oldestKey = _pins.keys.firstWhere(
        (k) =>
            (primaryFull == null || k != 'full|$primaryFull') &&
            (primaryThumb == null || k != 'thumb|$primaryThumb'),
        orElse: () => _pins.keys.first,
      );
      final removed = _pins.remove(oldestKey);
      removed?.dispose();
    }
  }

  /// Releases all pinned artwork entries.
  void release() {
    for (final entry in _pins.values) {
      entry.dispose();
    }
    _pins.clear();
    _primaryFullUrl = null;
    _primaryThumbUrl = null;
  }
}

class _PinnedEntry {
  final ImageStream stream;
  ImageStreamListener? listener;
  _PinnedEntry({required this.stream});

  void dispose() {
    final l = listener;
    if (l != null) {
      stream.removeListener(l);
      listener = null;
    }
  }
}
