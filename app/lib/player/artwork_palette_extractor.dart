import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

/// Two-tone palette derived from album artwork for the Now Playing scalloped
/// blob background. Both colors are luminance-clamped so foreground white text
/// maintains WCAG >= 4.5:1 contrast.
class BlobArtworkPalette {
  final Color baseColor;
  final Color blobColor;
  final Color dominant;
  final Color secondary;

  const BlobArtworkPalette({
    required this.baseColor,
    required this.blobColor,
    required this.dominant,
    required this.secondary,
  });

  static const BlobArtworkPalette fallback = BlobArtworkPalette(
    baseColor: Color(0xFF141320),
    blobColor: Color(0xFF2B2742),
    dominant: Color(0xFF3A345C),
    secondary: Color(0xFF1F2A44),
  );

  static BlobArtworkPalette lerp(
    BlobArtworkPalette a,
    BlobArtworkPalette b,
    double t,
  ) {
    final safe = t.clamp(0.0, 1.0);
    return BlobArtworkPalette(
      baseColor: Color.lerp(a.baseColor, b.baseColor, safe) ?? b.baseColor,
      blobColor: Color.lerp(a.blobColor, b.blobColor, safe) ?? b.blobColor,
      dominant: Color.lerp(a.dominant, b.dominant, safe) ?? b.dominant,
      secondary: Color.lerp(a.secondary, b.secondary, safe) ?? b.secondary,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is BlobArtworkPalette &&
          other.baseColor == baseColor &&
          other.blobColor == blobColor &&
          other.dominant == dominant &&
          other.secondary == secondary;

  @override
  int get hashCode => Object.hash(baseColor, blobColor, dominant, secondary);
}

/// Pure-Flutter palette extractor (zero third-party packages).
///
/// Resolves any [ImageProvider], decodes it to a compact 32×32 grid using
/// `dart:ui` (`instantiateImageCodec` + `toByteData`), clusters chromatic
/// pixels while ignoring near-black/near-white pixels, and derives a dark
/// base background plus a slightly lighter tonal blob color clamped so white
/// foreground text keeps >= 4.5:1 contrast.
class ArtworkPaletteExtractorService {
  ArtworkPaletteExtractorService._();

  static final ArtworkPaletteExtractorService instance =
      ArtworkPaletteExtractorService._();

  static const int _sampleSize = 32;
  static const int _bucketCount = 24; // 15° per hue bucket
  static const int _maxCacheEntries = 64;

  // WCAG 2.1 contrast ratio against #FFFFFF (L = 1.0):
  //   (1.0 + 0.05) / (L + 0.05) >= 4.5  =>  L <= 0.1833...
  static const double _maxBaseLuminance = 0.095; // >= 7.2:1 vs white
  static const double _maxBlobLuminance = 0.172; // >= 4.7:1 vs white

  final Map<String, BlobArtworkPalette> _cache = {};
  final Map<String, Future<BlobArtworkPalette?>> _inflight = {};

  /// Synchronous cache lookup so previously seen tracks switch with zero flash.
  BlobArtworkPalette? peek(String trackKey) {
    if (trackKey.isEmpty) return null;
    return _cache[trackKey];
  }

  /// Extracts and caches a [BlobArtworkPalette] for [trackKey].
  Future<BlobArtworkPalette> extract({
    required String trackKey,
    required ImageProvider? imageProvider,
  }) async {
    if (trackKey.isEmpty || imageProvider == null) {
      return BlobArtworkPalette.fallback;
    }
    final cached = _cache[trackKey];
    if (cached != null) return cached;

    final pending = _inflight[trackKey];
    if (pending != null) {
      return (await pending) ?? BlobArtworkPalette.fallback;
    }

    final future = _computeFromProvider(imageProvider).whenComplete(() {
      _inflight.remove(trackKey);
    });
    _inflight[trackKey] = future;

    final result = await future;
    if (result == null) return BlobArtworkPalette.fallback;
    _cache[trackKey] = result;
    while (_cache.length > _maxCacheEntries) {
      _cache.remove(_cache.keys.first);
    }
    return result;
  }

  Future<BlobArtworkPalette?> _computeFromProvider(
    ImageProvider provider,
  ) async {
    ImageStream? stream;
    ImageStreamListener? listener;
    ImageInfo? resolvedInfo;
    ui.Codec? codec;
    ui.Image? sampled;

    try {
      final completer = Completer<ImageInfo?>();
      stream = provider.resolve(ImageConfiguration.empty);
      listener = ImageStreamListener(
        (info, _) {
          if (!completer.isCompleted) {
            completer.complete(info);
          } else {
            info.dispose();
          }
        },
        onError: (_, __) {
          if (!completer.isCompleted) completer.complete(null);
        },
      );
      stream.addListener(listener);
      resolvedInfo = await completer.future.timeout(
        const Duration(seconds: 8),
        onTimeout: () => null,
      );
      if (resolvedInfo == null) return null;

      final pngData = await resolvedInfo.image.toByteData(
        format: ui.ImageByteFormat.png,
      );
      if (pngData == null) return null;

      codec = await ui.instantiateImageCodec(
        pngData.buffer.asUint8List(),
        targetWidth: _sampleSize,
        targetHeight: _sampleSize,
      );
      final frame = await codec.getNextFrame();
      sampled = frame.image;
      final rgba = await sampled.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (rgba == null) return null;

      return _paletteFromRgba(rgba.buffer.asUint8List());
    } catch (_) {
      return null;
    } finally {
      if (stream != null && listener != null) {
        stream.removeListener(listener);
      }
      sampled?.dispose();
      codec?.dispose();
      resolvedInfo?.dispose();
    }
  }

  BlobArtworkPalette? _paletteFromRgba(List<int> pixels) {
    final weights = List<double>.filled(_bucketCount, 0.0);
    final rSum = List<double>.filled(_bucketCount, 0.0);
    final gSum = List<double>.filled(_bucketCount, 0.0);
    final bSum = List<double>.filled(_bucketCount, 0.0);

    var totalR = 0.0;
    var totalG = 0.0;
    var totalB = 0.0;
    var totalW = 0.0;
    var chromaW = 0.0;

    for (var i = 0; i + 3 < pixels.length; i += 4) {
      final a = pixels[i + 3];
      if (a < 180) continue;

      final r = pixels[i] / 255.0;
      final g = pixels[i + 1] / 255.0;
      final b = pixels[i + 2] / 255.0;
      final hsl = HSLColor.fromColor(
        Color.fromARGB(255, pixels[i], pixels[i + 1], pixels[i + 2]),
      );

      totalR += r;
      totalG += g;
      totalB += b;
      totalW += 1.0;

      // Skip near-black, near-white, and flat gray pixels when clustering hues.
      if (hsl.lightness < 0.08 || hsl.lightness > 0.92) continue;
      if (hsl.saturation < 0.14) continue;

      final lightScore = 1.0 - (2.0 * hsl.lightness - 1.0).abs();
      final weight = (0.2 + hsl.saturation * 2.4) * (0.35 + lightScore * 0.65);
      final bucket = ((hsl.hue / (360.0 / _bucketCount)).floor()) % _bucketCount;
      weights[bucket] += weight;
      rSum[bucket] += r * weight;
      gSum[bucket] += g * weight;
      bSum[bucket] += b * weight;
      chromaW += weight;
    }

    if (totalW <= 0.0) return null;

    final smoothed = List<double>.generate(_bucketCount, (i) {
      final prev = weights[(i - 1 + _bucketCount) % _bucketCount];
      final next = weights[(i + 1) % _bucketCount];
      return weights[i] * 0.70 + (prev + next) * 0.15;
    });

    var bestBucket = 0;
    for (var i = 1; i < _bucketCount; i++) {
      if (smoothed[i] > smoothed[bestBucket]) bestBucket = i;
    }

    final isMonochrome =
        chromaW < totalW * 0.15 || weights[bestBucket] <= 0.5;
    if (isMonochrome) {
      final avg = Color.fromARGB(
        255,
        ((totalR / totalW) * 255).round().clamp(0, 255),
        ((totalG / totalW) * 255).round().clamp(0, 255),
        ((totalB / totalW) * 255).round().clamp(0, 255),
      );
      final mono = HSLColor.fromColor(avg);
      final sat = mono.saturation.clamp(0.0, 0.08);
      final dom = mono.withSaturation(sat).withLightness(0.32).toColor();
      final sec = mono.withSaturation(sat).withLightness(0.20).toColor();
      return BlobArtworkPalette(
        baseColor: _clampLuminance(mono.hue, sat, 0.14, _maxBaseLuminance),
        blobColor: _clampLuminance(mono.hue, sat, 0.28, _maxBlobLuminance),
        dominant: dom,
        secondary: sec,
      );
    }

    Color bucketColor(int idx) {
      final w = weights[idx];
      if (w <= 0) return const Color(0xFF2B2742);
      return Color.fromARGB(
        255,
        ((rSum[idx] / w) * 255).round().clamp(0, 255),
        ((gSum[idx] / w) * 255).round().clamp(0, 255),
        ((bSum[idx] / w) * 255).round().clamp(0, 255),
      );
    }

    var secondBucket = -1;
    var bestSecond = 0.0;
    for (var i = 0; i < _bucketCount; i++) {
      final rawDist = (i - bestBucket).abs();
      final dist = math.min(rawDist, _bucketCount - rawDist);
      if (dist < 3 || weights[i] <= 0.4) continue;
      if (smoothed[i] > bestSecond) {
        bestSecond = smoothed[i];
        secondBucket = i;
      }
    }

    final domHsl = HSLColor.fromColor(bucketColor(bestBucket));
    final hasSecond =
        secondBucket >= 0 && bestSecond >= smoothed[bestBucket] * 0.22;
    final secHsl = hasSecond
        ? HSLColor.fromColor(bucketColor(secondBucket))
        : domHsl.withHue((domHsl.hue + 34.0) % 360.0);

    // Derive a deep dark base and a slightly lighter, low-contrast tonal blob
    // in the same visual family, strictly clamped so white text keeps >= 4.5:1.
    final baseColor = _clampLuminance(
      domHsl.hue,
      (domHsl.saturation * 0.72).clamp(0.26, 0.62),
      0.16,
      _maxBaseLuminance,
    );
    final blobHue = _lerpHue(domHsl.hue, secHsl.hue, hasSecond ? 0.24 : 0.12);
    final blobColor = _clampLuminance(
      blobHue,
      (domHsl.saturation * 0.88).clamp(0.32, 0.74),
      0.30,
      _maxBlobLuminance,
    );

    return BlobArtworkPalette(
      baseColor: baseColor,
      blobColor: blobColor,
      dominant: domHsl.toColor(),
      secondary: secHsl.toColor(),
    );
  }

  static double _lerpHue(double a, double b, double t) {
    var diff = ((b - a + 540.0) % 360.0) - 180.0;
    return (a + diff * t + 360.0) % 360.0;
  }

  static Color _clampLuminance(
    double hue,
    double sat,
    double startLight,
    double maxLuminance,
  ) {
    var light = startLight.clamp(0.06, 0.50);
    var color = HSLColor.fromAHSL(1.0, hue, sat, light).toColor();
    for (var i = 0; i < 16 && color.computeLuminance() > maxLuminance; i++) {
      light = (light * 0.86).clamp(0.04, 0.50);
      color = HSLColor.fromAHSL(1.0, hue, sat, light).toColor();
    }
    return color;
  }
}
