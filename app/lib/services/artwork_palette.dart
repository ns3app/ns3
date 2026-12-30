import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'artwork_cache.dart';

/// Dominant & accent colors extracted dynamically from album artwork for the
/// Apple Music-inspired Now Playing backdrop, ambient mesh, and live lyrics.
class ArtworkPalette {
  final Color dominant;
  final Color secondary;
  final Color accent;

  /// Four spatially sampled quadrant tones (TL, TR, BL, BR) lifted for the
  /// fluid Apple Music-style animated mesh backdrop.
  final List<Color> meshColors;

  const ArtworkPalette({
    required this.dominant,
    required this.secondary,
    required this.accent,
    this.meshColors = const [],
  });

  static const ArtworkPalette fallback = ArtworkPalette(
    dominant: Color(0xFF33294A),
    secondary: Color(0xFF14182B),
    accent: Color(0xFF8EA8FF),
    meshColors: [
      Color(0xFF3B2C5C),
      Color(0xFF1F385E),
      Color(0xFF281F3D),
      Color(0xFF162742),
    ],
  );

  /// Always returns 4 smooth mesh colors even for legacy/manual palettes.
  List<Color> get resolvedMesh {
    if (meshColors.length >= 4) return meshColors;
    return [
      dominant,
      Color.lerp(dominant, accent, 0.35) ?? dominant,
      secondary,
      Color.lerp(secondary, dominant, 0.45) ?? secondary,
    ];
  }

  /// Compares both core colors and the 4 quadrant mesh colors.
  bool sameAs(ArtworkPalette other) {
    if (dominant != other.dominant ||
        secondary != other.secondary ||
        accent != other.accent) {
      return false;
    }
    final ma = resolvedMesh;
    final mb = other.resolvedMesh;
    for (var i = 0; i < 4; i++) {
      if (ma[i] != mb[i]) return false;
    }
    return true;
  }

  /// Smoothly interpolates between two palettes (ideal for track transitions).
  static ArtworkPalette lerp(ArtworkPalette a, ArtworkPalette b, double t) {
    final ma = a.resolvedMesh;
    final mb = b.resolvedMesh;
    return ArtworkPalette(
      dominant: Color.lerp(a.dominant, b.dominant, t) ?? b.dominant,
      secondary: Color.lerp(a.secondary, b.secondary, t) ?? b.secondary,
      accent: Color.lerp(a.accent, b.accent, t) ?? b.accent,
      meshColors: List<Color>.generate(
        4,
        (i) => Color.lerp(ma[i], mb[i], t) ?? mb[i],
        growable: false,
      ),
    );
  }
}

/// Fast pure-Dart Apple Music-style ambient color extractor (zero packages).
///
/// Decodes the compact thumbnail at 32x32, applies center-weighted 24-bucket
/// hue clustering, preserves sleek monochrome covers, and shapes deep luminous
/// tones tailored for dark ambient mesh backgrounds.
class ArtworkPaletteExtractor {
  ArtworkPaletteExtractor._();

  static final ArtworkPaletteExtractor instance = ArtworkPaletteExtractor._();

  static const int _sampleSize = 32;
  static const int _bucketCount = 24; // 15° per hue bucket

  final Map<String, ArtworkPalette> _cache = {};
  final Map<String, Future<ArtworkPalette?>> _inflight = {};

  ArtworkPalette cached(String rawUrl) {
    final url = thumbnailArtworkUrl(rawUrl);
    return _cache[url] ?? ArtworkPalette.fallback;
  }

  /// Returns the cached palette for [rawUrl], or `null` on a cache miss so UI
  /// can hold the current song's mesh instead of flashing through `fallback`.
  ArtworkPalette? peekCached(String rawUrl) {
    final url = thumbnailArtworkUrl(rawUrl);
    if (url.isEmpty) return ArtworkPalette.fallback;
    return _cache[url];
  }

  Future<ArtworkPalette> extract(String rawUrl) async {
    final url = thumbnailArtworkUrl(rawUrl);
    if (url.isEmpty) return ArtworkPalette.fallback;
    final existing = _cache[url];
    if (existing != null) return existing;
    final pending = _inflight[url];
    if (pending != null) return (await pending) ?? ArtworkPalette.fallback;

    final future = _compute(url).whenComplete(() {
      _inflight.remove(url);
    });
    _inflight[url] = future;
    final result = await future;
    // Never poison the cache with fallback colors on transient network errors.
    if (result == null) return ArtworkPalette.fallback;
    _cache[url] = result;
    if (_cache.length > 80) {
      _cache.remove(_cache.keys.first);
    }
    return result;
  }

  Future<ArtworkPalette?> _compute(String url) async {
    ui.Codec? codec;
    ui.Image? img;
    HttpClient? client;
    try {
      Uint8List bytes;
      final trimmed = url.trim();
      final isLocalFile =
          trimmed.startsWith('file://') || trimmed.startsWith('/');
      if (isLocalFile) {
        final file = trimmed.startsWith('file://')
            ? File.fromUri(Uri.parse(trimmed))
            : File(trimmed);
        if (!await file.exists()) return null;
        final length = await file.length();
        if (length <= 0 || length > 8 * 1024 * 1024) return null;
        bytes = await file.readAsBytes();
      } else {
        client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
        final req = await client
            .getUrl(Uri.parse(url))
            .timeout(const Duration(seconds: 6));
        req.headers.set(HttpHeaders.userAgentHeader, 'ns3/1.0');
        final res = await req.close().timeout(const Duration(seconds: 6));
        if (res.statusCode != 200) {
          try {
            await res.drain<void>().timeout(const Duration(seconds: 2));
          } catch (_) {}
          return null;
        }

        final builder = BytesBuilder(copy: false);
        await for (final chunk in res.timeout(const Duration(seconds: 6))) {
          builder.add(chunk);
          if (builder.length > 512 * 1024) {
            return null;
          }
        }
        bytes = builder.takeBytes();
      }
      if (bytes.isEmpty) return null;

      codec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: _sampleSize,
        targetHeight: _sampleSize,
      );
      final frame = await codec.getNextFrame();
      img = frame.image;
      final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (data == null) return null;

      final width = img.width;
      final height = img.height;
      final pixels = data.buffer.asUint8List();

      final weights = List<double>.filled(_bucketCount, 0);
      final rSum = List<double>.filled(_bucketCount, 0);
      final gSum = List<double>.filled(_bucketCount, 0);
      final bSum = List<double>.filled(_bucketCount, 0);

      // Quadrant accumulators (0: TL, 1: TR, 2: BL, 3: BR) for spatial mesh.
      final qR = List<double>.filled(4, 0);
      final qG = List<double>.filled(4, 0);
      final qB = List<double>.filled(4, 0);
      final qW = List<double>.filled(4, 0);

      var totalR = 0.0;
      var totalG = 0.0;
      var totalB = 0.0;
      var totalWeight = 0.0;
      var chromaticWeight = 0.0;

      for (var y = 0; y < height; y++) {
        // Slightly down-weight extreme outer edges to avoid white/black borders.
        final ny = height > 1 ? (y / (height - 1)) * 2.0 - 1.0 : 0.0;
        final rowQuad = y < height / 2 ? 0 : 2;
        for (var x = 0; x < width; x++) {
          final offset = (y * width + x) * 4;
          if (offset + 3 >= pixels.length) continue;

          final a = pixels[offset + 3];
          if (a < 180) continue;

          final nx = width > 1 ? (x / (width - 1)) * 2.0 - 1.0 : 0.0;
          final radial = math.sqrt(nx * nx + ny * ny).clamp(0.0, 1.42);
          final spatialW = 1.0 - 0.32 * (radial / 1.42);

          final ri = pixels[offset];
          final gi = pixels[offset + 1];
          final bi = pixels[offset + 2];
          final r = ri / 255.0;
          final g = gi / 255.0;
          final b = bi / 255.0;

          final hsl = HSLColor.fromColor(Color.fromARGB(255, ri, gi, bi));

          totalR += r * spatialW;
          totalG += g * spatialW;
          totalB += b * spatialW;
          totalWeight += spatialW;

          // Bias quadrant mesh colors toward richer mid-tones so the animated
          // backdrop glows vividly instead of turning muddy brown/gray.
          final qIdx = rowQuad + (x < width / 2 ? 0 : 1);
          final qLight = 1.0 - (2.0 * hsl.lightness - 1.0).abs();
          final qPixelW = 0.25 + hsl.saturation * 1.6 + qLight * 0.6;
          qR[qIdx] += r * qPixelW;
          qG[qIdx] += g * qPixelW;
          qB[qIdx] += b * qPixelW;
          qW[qIdx] += qPixelW;

          // Ignore crushed blacks, blown-out whites, and near-gray pixels for hue buckets.
          if (hsl.lightness < 0.07 || hsl.lightness > 0.93) continue;
          if (hsl.saturation < 0.12) continue;

          // Favor vibrant mid-tones just like Apple Music's ambient renderer.
          final lightScore =
              1.0 - math.pow((2.0 * hsl.lightness - 1.0).abs(), 1.45);
          final satScore = math.pow(hsl.saturation, 1.35);
          final w =
              spatialW * (0.18 + satScore * 3.0) * (0.35 + lightScore * 0.65);

          final bucket =
              ((hsl.hue / (360.0 / _bucketCount)).floor()) % _bucketCount;
          weights[bucket] += w;
          rSum[bucket] += r * w;
          gSum[bucket] += g * w;
          bSum[bucket] += b * w;
          chromaticWeight += w;
        }
      }

      if (totalWeight <= 0) return null;

      // Smooth neighboring buckets slightly so split hues (e.g. red-orange) merge cleanly.
      final smoothed = List<double>.generate(_bucketCount, (i) {
        final prev = weights[(i - 1 + _bucketCount) % _bucketCount];
        final next = weights[(i + 1) % _bucketCount];
        return weights[i] * 0.70 + (prev + next) * 0.15;
      });

      var bestBucket = 0;
      for (var i = 1; i < _bucketCount; i++) {
        if (smoothed[i] > smoothed[bestBucket]) {
          bestBucket = i;
        }
      }

      // Detect monochrome / grayscale artwork so it stays sleek charcoal & silver
      // instead of getting artificially tinted red/brown.
      final isMonochrome =
          chromaticWeight < totalWeight * 0.16 || weights[bestBucket] <= 0.6;
      if (isMonochrome) {
        final avgColor = Color.fromARGB(
          255,
          ((totalR / totalWeight) * 255).round().clamp(0, 255),
          ((totalG / totalWeight) * 255).round().clamp(0, 255),
          ((totalB / totalWeight) * 255).round().clamp(0, 255),
        );
        final mono = HSLColor.fromColor(avgColor);
        final subtleSat = mono.saturation.clamp(0.0, 0.08);
        final d = mono.withSaturation(subtleSat).withLightness(0.24).toColor();
        final s = mono.withSaturation(subtleSat).withLightness(0.13).toColor();
        return ArtworkPalette(
          dominant: d,
          secondary: s,
          accent: mono
              .withSaturation(subtleSat * 0.6)
              .withLightness(0.78)
              .toColor(),
          meshColors: [
            mono.withSaturation(subtleSat).withLightness(0.32).toColor(),
            mono.withSaturation(subtleSat).withLightness(0.22).toColor(),
            mono.withSaturation(subtleSat).withLightness(0.18).toColor(),
            mono.withSaturation(subtleSat).withLightness(0.28).toColor(),
          ],
        );
      }

      // Pick a visually distinct secondary bucket (at least 60° / 4 buckets apart).
      int secondBucket = -1;
      var bestSecondScore = 0.0;
      for (var i = 0; i < _bucketCount; i++) {
        final rawDist = (i - bestBucket).abs();
        final circularDist = math.min(rawDist, _bucketCount - rawDist);
        if (circularDist < 4) continue;
        if (weights[i] <= 0.5) continue;
        if (smoothed[i] > bestSecondScore) {
          bestSecondScore = smoothed[i];
          secondBucket = i;
        }
      }

      Color bucketColor(int b) {
        final w = weights[b];
        if (w <= 0) return const Color(0xFF282C40);
        return Color.fromARGB(
          255,
          ((rSum[b] / w) * 255).round().clamp(0, 255),
          ((gSum[b] / w) * 255).round().clamp(0, 255),
          ((bSum[b] / w) * 255).round().clamp(0, 255),
        );
      }

      final baseHsl = HSLColor.fromColor(bucketColor(bestBucket));
      final hasDistinctSecond =
          secondBucket >= 0 && bestSecondScore >= smoothed[bestBucket] * 0.22;
      final secHsl = hasDistinctSecond
          ? HSLColor.fromColor(bucketColor(secondBucket))
          : baseHsl.withHue((baseHsl.hue + 38) % 360);

      Color clampLuminance(
          double hue, double sat, double light, double maxLum) {
        var l = light;
        var color = HSLColor.fromAHSL(1.0, hue, sat, l).toColor();
        var lum = color.computeLuminance();
        for (var step = 0; step < 8 && lum > maxLum; step++) {
          l = (l * 0.84).clamp(0.10, 0.48);
          color = HSLColor.fromAHSL(1.0, hue, sat, l).toColor();
          lum = color.computeLuminance();
        }
        return color;
      }

      // Apple Music-inspired velvety depth: rich luminous colors that stay
      // vibrant instead of turning muddy brown, while keeping white controls legible.
      final dominant = clampLuminance(
        baseHsl.hue,
        (baseHsl.saturation * 1.08).clamp(0.42, 0.88),
        (0.32 + baseHsl.lightness * 0.16).clamp(0.32, 0.46),
        0.22,
      );

      final secondary = clampLuminance(
        secHsl.hue,
        (secHsl.saturation * 1.02).clamp(0.34, 0.78),
        (0.18 + secHsl.lightness * 0.12).clamp(0.18, 0.30),
        0.14,
      );

      final accentSource =
          hasDistinctSecond && secHsl.saturation > baseHsl.saturation + 0.10
              ? secHsl
              : baseHsl;
      final accent = accentSource
          .withSaturation(accentSource.saturation.clamp(0.50, 0.94))
          .withLightness(0.72)
          .toColor();

      Color shapeMeshTone(int qIdx, Color fallback, double targetLight) {
        if (qW[qIdx] <= 0.0) return fallback;
        final raw = Color.fromARGB(
          255,
          ((qR[qIdx] / qW[qIdx]) * 255).round().clamp(0, 255),
          ((qG[qIdx] / qW[qIdx]) * 255).round().clamp(0, 255),
          ((qB[qIdx] / qW[qIdx]) * 255).round().clamp(0, 255),
        );
        final hsl = HSLColor.fromColor(raw);
        final sat = hsl.saturation < 0.14
            ? (baseHsl.saturation * 0.60).clamp(0.20, 0.50)
            : (hsl.saturation * 1.28).clamp(0.48, 0.92);
        final hue = hsl.saturation < 0.14 ? baseHsl.hue : hsl.hue;
        final light = (targetLight + hsl.lightness * 0.16).clamp(0.28, 0.54);
        return clampLuminance(hue, sat, light, 0.24);
      }

      final meshColors = <Color>[
        shapeMeshTone(0, dominant, 0.34),
        shapeMeshTone(1, Color.lerp(dominant, accent, 0.32) ?? dominant, 0.30),
        shapeMeshTone(2, secondary, 0.22),
        shapeMeshTone(
            3, Color.lerp(secondary, dominant, 0.45) ?? secondary, 0.28),
      ];

      return ArtworkPalette(
        dominant: dominant,
        secondary: secondary,
        accent: accent,
        meshColors: meshColors,
      );
    } catch (_) {
      return null;
    } finally {
      img?.dispose();
      codec?.dispose();
      client?.close(force: true);
    }
  }
}
