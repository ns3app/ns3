import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';

import '../models.dart';
import '../paths.dart';
import '../screens/logs_screen.dart';
import '../services/artwork_cache.dart';
import '../services/artwork_palette.dart';
import '../services/downloads_manager.dart';
import '../services/library_store.dart';
import '../services/player_controller.dart';
import '../widgets/common.dart';
import '../widgets/cover_art.dart';
import '../widgets/download_actions.dart';
import '../widgets/frosted_popup.dart';
import '../widgets/glow_button.dart';
import '../widgets/live_lyrics_view.dart';
import '../widgets/playing_bars.dart';
import '../widgets/song_details_sheet.dart';
import '../widgets/track_menu.dart';
import 'player_sheet_controller.dart';
import 'rewind_shapes_backdrop.dart';

const Color _kSheetBg = Color(0xFF1C1C1E);
const Color _kWhite = Color(0xFFFFFFFF);
const Color _kMuted = Color(0x9EFFFFFF);

final RegExp _urduArabicRegex = RegExp(
  r'[\u0600-\u06FF\u0750-\u077F\u08A0-\u08FF\uFB50-\uFDFF\uFE70-\uFEFF]',
);
final RegExp _latinRegex = RegExp(r'[A-Za-z]');

const List<String> _urduFallback = [
  'Noto Sans Arabic',
  'Noto Nastaliq Urdu',
  'Noto Naskh Arabic',
];

bool _hasUrdu(String text) => _urduArabicRegex.hasMatch(text);

bool _isRtl(String text) {
  final rtl = _urduArabicRegex.allMatches(text).length;
  if (rtl == 0) return false;
  return rtl >= _latinRegex.allMatches(text).length;
}

TextStyle _amStyle({
  required String text,
  required double size,
  required FontWeight weight,
  required Color color,
  double letterSpacing = 0.0,
  double height = 1.2,
}) {
  final urdu = _hasUrdu(text);
  return TextStyle(
    color: color,
    fontFamily: urdu ? 'Noto Sans Arabic' : 'Inter',
    fontFamilyFallback: urdu ? _urduFallback : const ['Noto Sans Arabic'],
    fontSize: urdu ? size + 1.0 : size,
    fontWeight: urdu && weight.value >= FontWeight.w700.value
        ? FontWeight.w700
        : weight,
    letterSpacing: urdu ? 0.0 : letterSpacing,
    height: urdu ? 1.48 : height,
  );
}

enum _PlayerMode { artwork, lyrics, queue }

/// Reusable high-res shared artwork widget passed into `PlayerMorphHost.sharedArtwork`.
///
/// Smoothly breathes between `1.0` (playing) and `0.86` (paused) when expanded,
/// while staying at `1.0` when collapsed inside the Mini Player.
class SharedMorphArtwork extends StatefulWidget {
  final String artworkUrl;
  final String? trackKey;
  final int skipDirection;
  final bool playing;
  final Animation<double> progress;

  const SharedMorphArtwork({
    super.key,
    required this.artworkUrl,
    this.trackKey,
    this.skipDirection = 1,
    required this.playing,
    required this.progress,
  });

  @override
  State<SharedMorphArtwork> createState() => _SharedMorphArtworkState();
}

class _SharedMorphArtworkState extends State<SharedMorphArtwork>
    with SingleTickerProviderStateMixin {
  late final AnimationController _playScaleCtrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 380),
    reverseDuration: const Duration(milliseconds: 320),
    value: widget.playing ? 1.0 : 0.0,
  );
  late final CurvedAnimation _playScaleAnim = CurvedAnimation(
    parent: _playScaleCtrl,
    curve: Curves.easeOutBack,
    reverseCurve: Curves.easeInOutCubic,
  );

  @override
  void didUpdateWidget(SharedMorphArtwork oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.playing != oldWidget.playing) {
      if (widget.playing) {
        _playScaleCtrl.forward();
      } else {
        _playScaleCtrl.reverse();
      }
    }
  }

  @override
  void dispose() {
    _playScaleAnim.dispose();
    _playScaleCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final itemKey =
        (widget.trackKey != null && widget.trackKey!.isNotEmpty)
            ? widget.trackKey!
            : widget.artworkUrl;
    return AnimatedBuilder(
      animation: Listenable.merge([widget.progress, _playScaleAnim]),
      builder: (context, _) {
        final artP = PlayerSheetController.intervalOf(
          widget.progress.value,
          0.0,
          0.74,
        );
        final artSizeT = Curves.easeInOutCubic.transform(artP);
        final arc = math.sin(artP * math.pi);
        final target = ui.lerpDouble(0.84, 1.0, _playScaleAnim.value)!;
        final scale = ui.lerpDouble(1.0, target, artSizeT)!;
        final radius = ui.lerpDouble(10.0, 20.0, artSizeT)! + 5.0 * arc;
        final shadowT = Curves.easeOut.transform(artP);
        final shadowAlpha = shadowT > 0.01
            ? (0.40 * shadowT + 0.08 * arc)
            : 0.0;
        final shadowBlur = 30.0 + 10.0 * arc;
        final shadowOffsetY = 14.0 * shadowT + 5.0 * arc;
        final expanded = artSizeT >= 0.5;
        return _ArtworkSlideCarousel(
          key: const ValueKey('shared-artwork-carousel'),
          itemKey: itemKey,
          artworkUrl: widget.artworkUrl,
          skipDirection: widget.skipDirection,
          borderRadius: radius,
          shadowAlpha: shadowAlpha,
          shadowBlur: shadowBlur,
          shadowOffsetY: shadowOffsetY,
          scale: scale,
          clipToSlot: !expanded,
          gapFraction: expanded ? 0.09 : 0.0,
        );
      },
    );
  }
}

/// Full-screen Apple Music-style Now Playing screen mounted persistently inside
/// [PlayerMorphHost].
///
/// Replaces its main artwork image with an empty `SizedBox(key: artworkSlotKey)`
/// so the single shared floating artwork lands cleanly in that slot at `t == 1.0`.
/// Fades content smoothly over `t` in `[0.45, 1.0]` while letting the flowing
/// mesh backdrop fade smoothly in over `[0.0, 0.22]`.
class NowPlayingScreen extends StatefulWidget {
  final Animation<double> progress;
  final GlobalKey artworkSlotKey;
  final VoidCallback onCollapse;
  final PlayerSheetController sheetController;
  final Track track;
  final PlayerController playerController;
  final VoidCallback? onArtworkSlotChanged;
  final ValueNotifier<double>? horizontalOffset;

  const NowPlayingScreen({
    super.key,
    required this.progress,
    required this.artworkSlotKey,
    required this.onCollapse,
    required this.sheetController,
    required this.track,
    required this.playerController,
    this.onArtworkSlotChanged,
    this.horizontalOffset,
  });

  @override
  State<NowPlayingScreen> createState() => _NowPlayingScreenState();
}

class _NowPlayingScreenState extends State<NowPlayingScreen>
    with SingleTickerProviderStateMixin {
  _PlayerMode _mode = _PlayerMode.artwork;
  _PlayerMode _lastCompactMode = _PlayerMode.lyrics;
  bool _lyricsFullscreen = false;
  double _volume = 0.72;
  ArtworkPalette _palette = ArtworkPalette.fallback;
  String _paletteUrl = '';

  // Keeps the bottom Lyrics / Audio Output / Queue glow states alive across
  // Artwork <-> Lyrics <-> Queue layout switches so tap glows finish smoothly.
  final GlobalKey _bottomIconsKey = GlobalKey(debugLabel: 'npBottomIcons');

  // 0.0 = Artwork mode (hero center), 1.0 = Lyrics / Queue mode (artwork
  // swept along a curved arc to top-right, title+artist trailing left of it,
  // quick actions tucking away, controls settling lower, pane rising in).
  late final AnimationController _modeCtrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 560),
    reverseDuration: const Duration(milliseconds: 460),
    value: 0.0,
  );

  static double _stagger(double p, double start, double end, Curve curve) =>
      curve.transform(PlayerSheetController.intervalOf(p, start, end));

  static final ui.ImageFilter _kNoOpBlur = ui.ImageFilter.blur(
    sigmaX: 0.0,
    sigmaY: 0.0,
  );

  @override
  void initState() {
    super.initState();
    _modeCtrl.addListener(_syncSharedArtOpacity);
    widget.sheetController.setInnerBackHandler(_handleBack);
    widget.progress.addListener(_onProgressChanged);
    _syncPalette(widget.track.images, notify: false);
    _syncSharedArtOpacity();
    unawaited(_loadVolume());
  }

  @override
  void didUpdateWidget(NowPlayingScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.sheetController != widget.sheetController) {
      oldWidget.sheetController.setInnerBackHandler(null);
      widget.sheetController.setInnerBackHandler(_handleBack);
      _syncSharedArtOpacity();
    }
    if (oldWidget.progress != widget.progress) {
      oldWidget.progress.removeListener(_onProgressChanged);
      widget.progress.addListener(_onProgressChanged);
    }
    if (oldWidget.track.images != widget.track.images) {
      _syncPalette(widget.track.images);
    }
  }

  @override
  void dispose() {
    widget.progress.removeListener(_onProgressChanged);
    widget.sheetController.setInnerBackHandler(null);
    _modeCtrl.removeListener(_syncSharedArtOpacity);
    _modeCtrl.dispose();
    super.dispose();
  }

  void _syncSharedArtOpacity() {
    // Hand off seamlessly from PlayerMorphHost's sharedArtwork (m == 0) to the
    // local morphing artwork card (m > 0) so the artwork flies smoothly to the
    // top-right header without ever showing two copies or ghosting on collapse.
    widget.sheetController.sharedArtworkOpacity.value =
        _modeCtrl.value <= 0.001 ? 1.0 : 0.0;
  }

  void _skipNext(PlayerController controller) {
    controller.next();
  }

  void _skipPrevious(PlayerController controller) {
    controller.previous();
  }

  void _onProgressChanged() {
    if (widget.progress.value <= 0.01 &&
        (_mode != _PlayerMode.artwork ||
            _lyricsFullscreen ||
            _modeCtrl.value > 0.0)) {
      void reset() {
        if (!mounted || widget.progress.value > 0.01) return;
        if (_mode == _PlayerMode.artwork &&
            !_lyricsFullscreen &&
            _modeCtrl.value == 0.0) {
          return;
        }
        _mode = _PlayerMode.artwork;
        _lyricsFullscreen = false;
        _modeCtrl.value = 0.0;
        setState(() {});
        widget.onArtworkSlotChanged?.call();
      }

      if (SchedulerBinding.instance.schedulerPhase ==
          SchedulerPhase.persistentCallbacks) {
        WidgetsBinding.instance.addPostFrameCallback((_) => reset());
      } else {
        reset();
      }
    }
  }

  bool _handleBack() {
    if (_lyricsFullscreen) {
      setState(() => _lyricsFullscreen = false);
      return true;
    }
    if (_mode != _PlayerMode.artwork) {
      _setMode(_PlayerMode.artwork);
      return true;
    }
    return false;
  }

  void _setMode(_PlayerMode next) {
    if (_mode == next && !_lyricsFullscreen) return;
    final disableAnim = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (next == _PlayerMode.artwork) {
      if (disableAnim) {
        _modeCtrl.value = 0.0;
      } else {
        _modeCtrl.reverse();
      }
    } else {
      _lastCompactMode = next;
      if (disableAnim) {
        _modeCtrl.value = 1.0;
      } else {
        _modeCtrl.forward();
      }
    }
    setState(() {
      _lyricsFullscreen = false;
      _mode = next;
    });
    if (next == _PlayerMode.artwork) {
      widget.onArtworkSlotChanged?.call();
    }
  }

  void _toggleMode(_PlayerMode target) {
    HapticFeedback.selectionClick();
    _setMode(_mode == target ? _PlayerMode.artwork : target);
  }

  void _onDismissOrBack() {
    if (!_handleBack()) {
      widget.onCollapse();
    }
  }

  void _syncPalette(String url, {bool notify = true}) {
    _paletteUrl = url;
    final instant = ArtworkPaletteExtractor.instance.peekCached(url);
    if (instant != null && !instant.sameAs(_palette)) {
      if (notify && mounted) {
        setState(() => _palette = instant);
      } else {
        _palette = instant;
      }
    }
    if (url.isEmpty) {
      if (!ArtworkPalette.fallback.sameAs(_palette)) {
        if (notify && mounted) {
          setState(() => _palette = ArtworkPalette.fallback);
        } else {
          _palette = ArtworkPalette.fallback;
        }
      }
      return;
    }
    ArtworkPaletteExtractor.instance.extract(url).then((extracted) {
      if (!mounted || _paletteUrl != url) return;
      if (!extracted.sameAs(_palette)) {
        setState(() => _palette = extracted);
      }
    });
  }

  Future<void> _loadVolume() async {
    try {
      final vol = await getMediaVolume();
      if (!mounted || vol == null) return;
      setState(() => _volume = vol.clamp(0.0, 1.0));
    } catch (_) {}
  }

  Future<void> _setVolume(double value) async {
    final safe = value.clamp(0.0, 1.0);
    setState(() => _volume = safe);
    try {
      final applied = await setMediaVolume(safe);
      if (applied == null) {
        await widget.playerController.setVolume(safe);
      }
    } catch (_) {
      try {
        await widget.playerController.setVolume(safe);
      } catch (_) {}
    }
  }

  @override
  Widget build(BuildContext context) {
    final track = widget.track;
    final controller = widget.playerController;
    final compact = _mode != _PlayerMode.artwork;
    final mq = MediaQuery.of(context);
    final topInset = mq.viewPadding.top;
    final bottomInset = mq.viewPadding.bottom;
    final screenW = math.max(1.0, mq.size.width);
    final travelDistance = widget.sheetController.travelDistance;
    final isWide = screenW >= 760 && !_lyricsFullscreen;
    final hPad = screenW < 360 ? 20.0 : 24.0;

    final content = Theme(
      data: Theme.of(context).copyWith(
        brightness: Brightness.dark,
        colorScheme: ColorScheme.dark(
          primary: _kWhite,
          secondary: _palette.accent,
          surface: _kSheetBg,
          onSurface: _kWhite,
          onSurfaceVariant: _kMuted,
        ),
      ),
      child: ScaffoldMessenger(
        child: Scaffold(
          backgroundColor: Colors.transparent,
          resizeToAvoidBottomInset: false,
          body: Padding(
            padding: EdgeInsets.only(top: topInset, bottom: bottomInset),
            child: _lyricsFullscreen
                ? _buildFullscreenLyrics(
                    context,
                    track,
                    controller,
                    travelDistance,
                  )
                : isWide
                    ? _buildWideLayout(
                        context,
                        track,
                        controller,
                        screenW,
                        travelDistance,
                      )
                    : _buildPhoneLayout(
                        context,
                        track,
                        controller,
                        hPad,
                        compact,
                        travelDistance,
                      ),
          ),
        ),
      ),
    );

    return Stack(
      fit: StackFit.expand,
      children: [
        // Background stays mounted with zero per-frame didUpdateWidget churn,
        // fades smoothly to fully opaque [0.14, 0.52] before any controls
        // appear, and pauses its ambient ticker whenever the sheet is closed.
        ValueListenableBuilder<bool>(
          valueListenable: widget.sheetController.isOpenNotifier,
          builder: (context, isOpen, _) {
            final bg = RewindNowPlayingBackground(
              trackId: track.id,
              artworkUrl: track.images,
              isPlaying: isOpen,
              skipDirection: controller.lastSkipDirection,
              darken: _lyricsFullscreen,
              opacity: 1.0,
            );
            return AnimatedBuilder(
              animation: widget.progress,
              child: bg,
              builder: (context, bgChild) {
                final bgAlpha = Curves.easeOutCubic.transform(
                  PlayerSheetController.intervalOf(
                    widget.progress.value,
                    0.14,
                    0.52,
                  ),
                );
                // Keep Visibility -> Opacity -> bgChild fixed across the full
                // [0, 1] range so RewindNowPlayingBackground never unmounts or
                // resets its ambient phase/palette mid-morph. RenderOpacity
                // skips saveLayer completely when bgAlpha == 1.0.
                return Visibility(
                  visible: bgAlpha > 0.005,
                  maintainSize: true,
                  maintainAnimation: true,
                  maintainState: true,
                  child: Opacity(opacity: bgAlpha, child: bgChild),
                );
              },
            );
          },
        ),

        // Smooth tonal veil synced with the Lyrics / Queue morph so the
        // backdrop dims gracefully over 640ms instead of snapping on tap.
        IgnorePointer(
          child: AnimatedBuilder(
            animation: _modeCtrl,
            builder: (context, _) {
              final d = Curves.easeInOutCubic.transform(_modeCtrl.value);
              if (d <= 0.005 || _lyricsFullscreen) {
                return const SizedBox.shrink();
              }
              return DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.black.withValues(alpha: 0.18 * d),
                      Colors.black.withValues(alpha: 0.05 * d),
                      Colors.black.withValues(alpha: 0.14 * d),
                    ],
                    stops: const [0.0, 0.44, 1.0],
                  ),
                ),
                child: const SizedBox.expand(),
              );
            },
          ),
        ),

        // Controls stay completely hidden until the artwork has landed at its
        // final hero slot (t >= 0.74) and the background is 100% opaque, then
        // fade in rising subtly from below their resting positions (28 -> 0dp).
        // On close they vanish first so the descending artwork never overlaps
        // title or controls. Visibility keeps the subtree mounted (no stutter).
        AnimatedBuilder(
          animation: widget.progress,
          child: content,
          builder: (context, child) {
            final t = widget.progress.value.clamp(0.0, 1.0);
            final visible = t > 0.74;
            final ctrlT = visible
                ? Curves.easeOutCubic.transform(
                    PlayerSheetController.intervalOf(t, 0.74, 0.98),
                  )
                : 0.0;
            final slideY = ui.lerpDouble(28.0, 0.0, ctrlT)!;
            // Keep Visibility -> Opacity -> Transform.translate tree depth
            // constant so toggling controls at t=0.74 or settling at t=0.98
            // never reparents the Scaffold/lyrics/queue subtree or triggers a
            // GPU layer snap against the backdrop.
            return IgnorePointer(
              ignoring: t < 0.86,
              child: Visibility(
                visible: visible,
                maintainSize: true,
                maintainAnimation: true,
                maintainState: true,
                child: Opacity(
                  opacity: ctrlT,
                  child: Transform.translate(
                    offset: Offset(0.0, slideY),
                    child: child,
                  ),
                ),
              ),
            );
          },
        ),
      ],
    );
  }

  /* ------------------------------------------------------------------------ */
  /* Phone Portrait Layout                                                    */
  /* ------------------------------------------------------------------------ */

  Widget _buildPhoneLayout(
    BuildContext context,
    Track track,
    PlayerController controller,
    double hPad,
    bool compact,
    double travelDistance,
  ) {
    final activeCompactMode =
        _mode == _PlayerMode.artwork ? _lastCompactMode : _mode;
    final morphArt = RepaintBoundary(
      child: _ArtworkSlideCarousel(
        itemKey: track.id.isNotEmpty ? track.id : track.images,
        artworkUrl: track.images,
        skipDirection: controller.lastSkipDirection,
        borderRadius: 0.0,
        shadowAlpha: 0.0,
        shadowBlur: 0.0,
        shadowOffsetY: 0.0,
        scale: 1.0,
        clipToSlot: true,
        gapFraction: 0.0,
      ),
    );

    return Column(
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final fullW = math.max(1.0, constraints.maxWidth);
              final fullH = math.max(1.0, constraints.maxHeight);
              final availW = math.max(1.0, fullW - hPad * 2);
              final hasError = controller.error != null;
              final errorH = hasError ? 52.0 : 0.0;
              final errorGap = hasError ? 10.0 : 0.0;
              final textScale = MediaQuery.textScalerOf(
                context,
              ).scale(1.0).clamp(1.0, 1.35);

              // Artwork mode target geometry (balanced rhythm including the
              // 4-button quick-actions row beneath the transport controls).
              final fixedControlsH =
                  250.0 + errorH + errorGap + (textScale - 1.0) * 32.0;
              final maxArtH = math.max(140.0, fullH - fixedControlsH);
              final heroArtSide = math
                  .min(availW, maxArtH)
                  .clamp(math.min(140.0, maxArtH), 420.0)
                  .toDouble();
              final heroOfflineH = controller.playingOffline ? 20.0 : 0.0;
              final heroTitleH = 54.0 + heroOfflineH;
              const scrubberH = 48.0;
              const heroTransportH = 80.0;
              const heroQuickRowH = 44.0;
              final freeH = math.max(
                0.0,
                fullH -
                    (heroArtSide +
                        heroTitleH +
                        errorH +
                        errorGap +
                        scrubberH +
                        heroTransportH +
                        heroQuickRowH),
              );
              final u = freeH / 64.0;
              final heroArtLeft = (fullW - heroArtSide) / 2.0;
              final heroArtTop = u * 9.0;
              final heroTitleTop = heroArtTop + heroArtSide + u * 13.0;
              final heroScrubberTop =
                  heroTitleTop + heroTitleH + errorH + errorGap + u * 9.0;
              final heroTransportTop = heroScrubberTop + scrubberH + u * 12.0;
              final heroQuickTop = heroTransportTop + heroTransportH + u * 12.0;

              // Compact (Lyrics / Queue) target geometry: match Mini Player
              // sizing (50x50 art, r=10, 15.5/13 text) with artwork top-right,
              // title+artist left of it, scrubber & transport shifted lower.
              const compactArtSide = 50.0;
              const compactHeaderTop = 14.0;
              final compactArtLeft = fullW - hPad - compactArtSide;
              final compactTitleW =
                  math.max(120.0, compactArtLeft - 12.0 - hPad);
              const compactTransportH = 66.0;
              final compactTransportTop = fullH - 12.0 - compactTransportH;
              final compactScrubberTop = compactTransportTop - 10.0 - scrubberH;
              final compactPaneTop = compactHeaderTop + compactArtSide + 12.0;
              final compactPaneBottom =
                  (fullH - compactScrubberTop) + errorH + errorGap + 14.0;

              final heroArtRect = Rect.fromLTWH(
                heroArtLeft,
                heroArtTop,
                heroArtSide,
                heroArtSide,
              );
              final compactArtRect = Rect.fromLTWH(
                compactArtLeft,
                compactHeaderTop,
                compactArtSide,
                compactArtSide,
              );
              final heroCenter = heroArtRect.center;
              final compactCenter = compactArtRect.center;
              final compactScale = compactArtSide / heroArtSide;

              final middlePane = RepaintBoundary(
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 280),
                  switchInCurve: const Cubic(0.22, 1.0, 0.36, 1.0),
                  switchOutCurve: Curves.easeInCubic,
                  transitionBuilder: (child, anim) => FadeTransition(
                    opacity: anim,
                    child: SlideTransition(
                      position: Tween<Offset>(
                        begin: const Offset(0, 0.03),
                        end: Offset.zero,
                      ).animate(anim),
                      child: child,
                    ),
                  ),
                  child: activeCompactMode == _PlayerMode.lyrics
                      ? Padding(
                          key: const ValueKey('np-inline-lyrics-wrap'),
                          padding: EdgeInsets.symmetric(
                            horizontal: math.max(12.0, hPad - 10),
                          ),
                          child: LiveLyricsView(
                            key: const ValueKey('np-inline-lyrics'),
                            track: track,
                            palette: _palette,
                            fullscreen: false,
                            showHeader: false,
                            isFullyExpanded:
                                widget.sheetController.isExpandedNotifier,
                            onToggleFullscreen: () =>
                                setState(() => _lyricsFullscreen = true),
                            onClose: _onDismissOrBack,
                          ),
                        )
                      : _InlinePlayingNext(
                          key: const ValueKey('np-inline-queue'),
                          controller: controller,
                          palette: _palette,
                          horizontalPadding: hPad,
                          isFullyExpanded:
                              widget.sheetController.isExpandedNotifier,
                        ),
                ),
              );

              final scrubberChild = _AppleScrubber(
                key: const ValueKey('np-scrubber'),
                controller: controller,
              );
              final quickActionsChild = _buildQuickActionsRow(
                context,
                track,
                controller,
              );

              final pauseScale =
                  (controller.playing && !controller.loading) ? 1.0 : 0.84;

              return AnimatedBuilder(
                animation: _modeCtrl,
                child: middlePane,
                builder: (context, paneChild) {
                  final p = _modeCtrl.value.clamp(0.0, 1.0);
                  // Controls & artwork clear the center before the Lyrics/Queue
                  // pane enters (and wait until it blurs away before returning
                  // on close), preventing seekbar/title overlap mid-transition.
                  final artYT = _stagger(
                    p,
                    0.0,
                    0.66,
                    Curves.easeInOutCubic,
                  );
                  final artXT = _stagger(
                    p,
                    0.02,
                    0.68,
                    Curves.easeInOutCubic,
                  );
                  final artSizeT = _stagger(
                    p,
                    0.0,
                    0.64,
                    Curves.easeInOutCubic,
                  );
                  final arcPhase = _stagger(p, 0.0, 0.68, Curves.easeInOut);
                  final arc = math.sin(arcPhase * math.pi);

                  final curCenterX =
                      ui.lerpDouble(heroCenter.dx, compactCenter.dx, artXT)!;
                  final curCenterY =
                      ui.lerpDouble(heroCenter.dy, compactCenter.dy, artYT)!;
                  final artDx = curCenterX - heroCenter.dx;
                  final artDy = curCenterY - heroCenter.dy;
                  final baseScale = ui.lerpDouble(1.0, compactScale, artSizeT)!;
                  final pauseFactor = ui.lerpDouble(pauseScale, 1.0, artSizeT)!;
                  final artScale = (baseScale * pauseFactor).clamp(0.05, 2.0);
                  // Compensate corner radius for GPU scale so visual radius
                  // interpolates cleanly from 20dp to 10dp with zero relayout.
                  final visualRadius =
                      ui.lerpDouble(20.0, 10.0, artSizeT)! + 4.0 * arc;
                  final rawRadius = visualRadius / artScale;
                  final artShadowAlpha =
                      0.40 * ui.lerpDouble(1.0, 0.52, artSizeT)! + 0.08 * arc;
                  final tiltAngle = 0.045 * arc;

                  final headerT = _stagger(
                    p,
                    0.02,
                    0.66,
                    Curves.easeInOutCubic,
                  );
                  final titleTop =
                      ui.lerpDouble(heroTitleTop, compactHeaderTop, headerT)!;
                  final titleW = ui.lerpDouble(availW, compactTitleW, headerT)!;
                  final titleH =
                      ui.lerpDouble(heroTitleH, compactArtSide, headerT)!;

                  final scrubberT = _stagger(
                    p,
                    0.02,
                    0.64,
                    Curves.easeInOutCubic,
                  );
                  final transportT = _stagger(
                    p,
                    0.04,
                    0.68,
                    Curves.easeInOutCubic,
                  );
                  final scrubberTop = ui.lerpDouble(
                      heroScrubberTop, compactScrubberTop, scrubberT)!;
                  final transportTop = ui.lerpDouble(
                      heroTransportTop, compactTransportTop, transportT)!;

                  final paneT = _stagger(
                    p,
                    0.48,
                    0.98,
                    Curves.easeInOutCubic,
                  );
                  final paneSlideY = ui.lerpDouble(14.0, 0.0, paneT)!;
                  final rawBlur = 6.0 * (1.0 - paneT);
                  final paneBlurSigma = rawBlur <= 0.12
                      ? 0.0
                      : (rawBlur * 4.0).roundToDouble() / 4.0;
                  final quickT =
                      1.0 - _stagger(p, 0.0, 0.26, Curves.easeInCubic);
                  final quickScale = ui.lerpDouble(0.92, 1.0, quickT)!;

                  // Keep ImageFiltered permanently mounted at the exact same
                  // tree slot and toggle `enabled` so crossing the blur cutoff
                  // never unmounts/remounts LiveLyricsView or Queue mid-flight.
                  final paneVisible = paneT > 0.005;
                  final styledPane = TickerMode(
                    enabled: paneVisible || _mode != _PlayerMode.artwork,
                    child: Visibility(
                      visible: paneVisible,
                      maintainSize: true,
                      maintainAnimation: true,
                      maintainState: true,
                      child: ClipRect(
                        child: Transform.translate(
                          offset: Offset(0, paneSlideY),
                          child: Opacity(
                            opacity: paneT,
                            child: ImageFiltered(
                              enabled: paneBlurSigma > 0.0,
                              imageFilter: paneBlurSigma > 0.0
                                  ? ui.ImageFilter.blur(
                                      sigmaX: paneBlurSigma,
                                      sigmaY: paneBlurSigma,
                                      tileMode: ui.TileMode.decal,
                                    )
                                  : _kNoOpBlur,
                              child: paneChild,
                            ),
                          ),
                        ),
                      ),
                    ),
                  );

                  final artCard = Transform(
                    alignment: Alignment.center,
                    transform: Matrix4.identity()
                      ..translateByDouble(artDx, artDy, 0.0, 1.0)
                      ..rotateZ(tiltAngle)
                      ..scaleByDouble(artScale, artScale, 1.0, 1.0),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(rawRadius),
                        boxShadow: [
                          BoxShadow(
                            color:
                                Colors.black.withValues(alpha: artShadowAlpha),
                            blurRadius: 30.0,
                            offset: const Offset(0, 14.0),
                          ),
                        ],
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(rawRadius),
                        clipBehavior: Clip.antiAlias,
                        child: morphArt,
                      ),
                    ),
                  );

                  return Stack(
                    clipBehavior: Clip.none,
                    children: [
                      // Fixed hero artwork slot measured by ArtworkRectTracker;
                      // stays anchored at heroArtRect so collapse morphs cleanly.
                      Positioned.fromRect(
                        rect: heroArtRect,
                        child: IgnorePointer(
                          ignoring: p > 0.05,
                          child: _buildArtworkSlotStage(
                            0.0,
                            heroArtSide,
                            controller,
                          ),
                        ),
                      ),

                      // Middle Lyrics / Queue pane stays pre-mounted & idle in
                      // Artwork mode so opening fades in smoothly with zero stall
                      // or mid-animation scroll jump.
                      Positioned(
                        left: 0,
                        right: 0,
                        top: compactPaneTop,
                        bottom: math.max(0.0, compactPaneBottom),
                        child: IgnorePointer(
                          ignoring: p < 0.72,
                          child: styledPane,
                        ),
                      ),

                      // Title + Artist + Heart glides up trailing the artwork.
                      Positioned(
                        key: const ValueKey('np-title-slot'),
                        left: hPad,
                        top: titleTop,
                        width: titleW,
                        height: titleH,
                        child: _buildMorphHeaderRow(
                          context,
                          track,
                          controller,
                          headerT,
                        ),
                      ),

                      // Error strip rides smoothly directly above the scrubber.
                      if (hasError)
                        Positioned(
                          key: const ValueKey('np-error-slot'),
                          left: hPad,
                          right: hPad,
                          top: math.max(0.0, scrubberTop - errorH - 8.0),
                          child: _buildErrorStrip(controller),
                        ),

                      // Scrubber shifts smoothly downward in Lyrics / Queue mode.
                      Positioned(
                        left: hPad,
                        right: hPad,
                        top: scrubberTop,
                        child: scrubberChild,
                      ),

                      // Transport controls trail the scrubber down gently.
                      Positioned(
                        key: const ValueKey('np-transport'),
                        left: hPad,
                        right: hPad,
                        top: transportTop,
                        child: _buildTransportRow(
                          controller,
                          compact: false,
                          compactT: transportT,
                        ),
                      ),

                      // 4 quick-action buttons tuck away first with subtle
                      // downward drift + scale so controls glide into place.
                      if (quickT > 0.005)
                        Positioned(
                          key: const ValueKey('np-quick-actions'),
                          left: hPad,
                          right: hPad,
                          top: heroQuickTop,
                          height: heroQuickRowH,
                          child: IgnorePointer(
                            ignoring: p > 0.20,
                            child: quickT >= 0.999
                                ? quickActionsChild
                                : Opacity(
                                    opacity: quickT,
                                    child: Transform.translate(
                                      offset: Offset(0, 14.0 * (1.0 - quickT)),
                                      child: Transform.scale(
                                        scale: quickScale,
                                        child: quickActionsChild,
                                      ),
                                    ),
                                  ),
                          ),
                        ),

                      // Local morphing artwork stays anchored at heroArtRect and
                      // moves purely via GPU Transform so _HighResArt never
                      // relayouts or flickers across handoff/open/close. Always
                      // ignore pointers on the hero box so taps inside Lyrics /
                      // Queue never close back to Artwork mode.
                      Positioned.fromRect(
                        rect: heroArtRect,
                        child: IgnorePointer(
                          child: Visibility(
                            visible: p > 0.001,
                            maintainSize: true,
                            maintainAnimation: true,
                            maintainState: true,
                            child: artCard,
                          ),
                        ),
                      ),

                      // Dedicated tap target positioned at the settled 50×50
                      // top-right compact artwork rect (never over Lyrics/Queue).
                      if (p > 0.72)
                        Positioned.fromRect(
                          key: const ValueKey('np-compact-art-hit'),
                          rect: compactArtRect,
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () => _setMode(_PlayerMode.artwork),
                          ),
                        ),
                    ],
                  );
                },
              );
            },
          ),
        ),
        // Single pinned footer shared across Artwork, Lyrics, and Queue modes
        // so the 3 bottom mode buttons never shift vertically or horizontally.
        Padding(
          padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 12),
          child: KeyedSubtree(
            key: _bottomIconsKey,
            child: _buildBottomIcons(context),
          ),
        ),
      ],
    );
  }

  Widget _buildArtworkSlotStage(
    double hPad,
    double artSide,
    PlayerController controller,
  ) {
    final dxNotifier = widget.horizontalOffset;
    return GestureDetector(
      key: const ValueKey('np-stage-artwork'),
      behavior: HitTestBehavior.opaque,
      onHorizontalDragUpdate: dxNotifier == null
          ? null
          : (d) => dxNotifier.value =
              (dxNotifier.value + d.delta.dx).clamp(-96.0, 96.0),
      onHorizontalDragEnd: dxNotifier == null
          ? null
          : (d) {
              final v = d.primaryVelocity ?? 0.0;
              final dx = dxNotifier.value;
              if (dx < -60 || v < -420) {
                HapticFeedback.lightImpact();
                _skipNext(controller);
              } else if (dx > 60 || v > 420) {
                HapticFeedback.lightImpact();
                _skipPrevious(controller);
              }
              dxNotifier.value = 0.0;
            },
      onHorizontalDragCancel:
          dxNotifier == null ? null : () => dxNotifier.value = 0.0,
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: hPad),
        // Empty slot measured by ArtworkRectTracker so the single shared
        // floating artwork lands cleanly right here at t == 1.0.
        child: SizedBox(
          key: widget.artworkSlotKey,
          width: artSide,
          height: artSide,
        ),
      ),
    );
  }

  Widget _buildFullscreenLyrics(
    BuildContext context,
    Track track,
    PlayerController controller,
    double travelDistance,
  ) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 8, 22, 16),
      child: Column(
        children: [
          _buildMiniHeader(context, track, controller),
          const SizedBox(height: 8),
          Expanded(
            child: LiveLyricsView(
              track: track,
              palette: _palette,
              fullscreen: true,
              showHeader: false,
              onToggleFullscreen: () =>
                  setState(() => _lyricsFullscreen = false),
              onClose: _onDismissOrBack,
            ),
          ),
          const SizedBox(height: 10),
          _AppleScrubber(controller: controller),
          const SizedBox(height: 8),
          _buildTransportRow(controller, compact: true),
        ],
      ),
    );
  }

  Widget _buildWideLayout(
    BuildContext context,
    Track track,
    PlayerController controller,
    double screenW,
    double travelDistance,
  ) {
    final leftW = math.min(440.0, screenW * 0.44);
    final rightMode =
        _mode == _PlayerMode.queue ? _PlayerMode.queue : _PlayerMode.lyrics;
    return Padding(
      padding: const EdgeInsets.fromLTRB(32, 6, 32, 20),
      child: Column(
        children: [
          const SizedBox(height: 12),
          Expanded(
            child: Row(
              children: [
                SizedBox(
                  width: leftW,
                  child: Column(
                    children: [
                      Expanded(
                        child: LayoutBuilder(
                          builder: (context, box) {
                            final maxSide = math.max(
                              1.0,
                              math.min(leftW * 0.90, box.maxHeight * 0.92),
                            );
                            final side = maxSide
                                .clamp(math.min(160.0, maxSide), 400.0)
                                .toDouble();
                            return Center(
                              child: SizedBox(
                                key: widget.artworkSlotKey,
                                width: side,
                                height: side,
                              ),
                            );
                          },
                        ),
                      ),
                      const SizedBox(height: 18),
                      _buildTrackInfoRow(context, track, controller),
                      const SizedBox(height: 16),
                      _AppleScrubber(controller: controller),
                      const SizedBox(height: 14),
                      _buildTransportRow(controller, compact: false),
                      const SizedBox(height: 16),
                      _buildBottomIcons(context),
                    ],
                  ),
                ),
                const SizedBox(width: 40),
                Expanded(
                  child: rightMode == _PlayerMode.queue
                      ? _InlinePlayingNext(
                          controller: controller,
                          palette: _palette,
                          horizontalPadding: 8,
                          isFullyExpanded:
                              widget.sheetController.isExpandedNotifier,
                        )
                      : LiveLyricsView(
                          track: track,
                          palette: _palette,
                          fullscreen: false,
                          isFullyExpanded:
                              widget.sheetController.isExpandedNotifier,
                          onToggleFullscreen: () =>
                              setState(() => _lyricsFullscreen = true),
                        ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /* ------------------------------------------------------------------------ */
  /* Sub-components (exact Apple Music styling)                               */
  /* ------------------------------------------------------------------------ */

  Widget _buildMiniHeader(
    BuildContext context,
    Track track,
    PlayerController controller,
  ) {
    final artist = track.artists.isEmpty ? 'Unknown artist' : track.artists;
    final titleRtl = _isRtl(track.name);
    final artistRtl = _isRtl(artist);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _setMode(_PlayerMode.artwork),
      onLongPress: () => _showMoreSheet(context, track, controller),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment:
                  titleRtl ? CrossAxisAlignment.end : CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                _MarqueeText(
                  text: track.name,
                  textDirection:
                      titleRtl ? TextDirection.rtl : TextDirection.ltr,
                  style: _amStyle(
                    text: track.name,
                    size: 15.5,
                    weight: FontWeight.w700,
                    color: _kWhite,
                    height: 1.15,
                  ),
                ),
                const SizedBox(height: 1.5),
                _MarqueeText(
                  text: artist,
                  textDirection:
                      artistRtl ? TextDirection.rtl : TextDirection.ltr,
                  style: _amStyle(
                    text: artist,
                    size: 13,
                    weight: FontWeight.w400,
                    color: _kWhite.withValues(alpha: 0.65),
                    height: 1.15,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          CoverArt(
            url: track.images,
            size: 50,
            radius: 10,
            elevated: true,
            fallback: Icons.music_note_rounded,
          ),
        ],
      ),
    );
  }

  Widget _buildMorphHeaderRow(
    BuildContext context,
    Track track,
    PlayerController controller,
    double m,
  ) {
    final artist = track.artists.isEmpty ? 'Unknown artist' : track.artists;
    final titleRtl = _isRtl(track.name);
    final artistRtl = _isRtl(artist);
    final titleSize = ui.lerpDouble(21.0, 15.5, m)!;
    final artistSize = ui.lerpDouble(18.0, 13.0, m)!;
    final titleGap = ui.lerpDouble(2.0, 1.5, m)!;
    final textHeight = ui.lerpDouble(1.2, 1.15, m)!;
    final titleTracking = ui.lerpDouble(-0.35, 0.0, m)!;
    final artistTracking = ui.lerpDouble(-0.2, 0.0, m)!;
    final showOffline = controller.playingOffline && m < 0.35;
    final morphingHeader = m > 0.001 && m < 0.999;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: m > 0.5 ? () => _setMode(_PlayerMode.artwork) : null,
      onLongPress: () => _showMoreSheet(context, track, controller),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment:
                  titleRtl ? CrossAxisAlignment.end : CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                _MarqueeText(
                  text: track.name,
                  freeze: morphingHeader,
                  textDirection:
                      titleRtl ? TextDirection.rtl : TextDirection.ltr,
                  style: _amStyle(
                    text: track.name,
                    size: titleSize,
                    weight: FontWeight.w700,
                    color: _kWhite,
                    letterSpacing: titleTracking,
                    height: textHeight,
                  ),
                ),
                SizedBox(height: titleGap),
                _MarqueeText(
                  text: artist,
                  freeze: morphingHeader,
                  textDirection:
                      artistRtl ? TextDirection.rtl : TextDirection.ltr,
                  style: _amStyle(
                    text: artist,
                    size: artistSize,
                    weight: FontWeight.w400,
                    color: _kWhite.withValues(alpha: 0.65),
                    letterSpacing: artistTracking,
                    height: textHeight,
                  ),
                ),
                if (showOffline) ...[
                  const SizedBox(height: 4),
                  Opacity(
                    opacity: (1.0 - (m / 0.35)).clamp(0.0, 1.0),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.download_done_rounded,
                          size: 13,
                          color: _kWhite.withValues(alpha: 0.72),
                        ),
                        const SizedBox(width: 4),
                        Text(
                          'Playing offline',
                          style: _amStyle(
                            text: 'Playing offline',
                            size: 12,
                            weight: FontWeight.w500,
                            color: _kWhite.withValues(alpha: 0.72),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildQuickActionsRow(
    BuildContext context,
    Track track,
    PlayerController controller,
  ) {
    final shuffle = controller.shuffle;
    final loopMode = controller.loopMode;
    final modeIcon = shuffle
        ? Icons.shuffle_rounded
        : (loopMode == LoopMode.one
            ? Icons.repeat_one_rounded
            : Icons.repeat_rounded);
    final modeActive = shuffle || loopMode != LoopMode.off;
    final modeTooltip = shuffle
        ? 'Shuffle play'
        : switch (loopMode) {
            LoopMode.off => 'Repeat off',
            LoopMode.all => 'Repeat all',
            LoopMode.one => 'Repeat one',
          };
    final timerActive = controller.hasSleepTimer;

    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: [
        _BottomModeIcon(
          tooltip: modeTooltip,
          icon: modeIcon,
          active: modeActive,
          onPressed: () {
            HapticFeedback.selectionClick();
            controller.cycleNotificationPlaybackMode();
          },
        ),
        ListenableBuilder(
          listenable: LibraryStore.instance,
          builder: (context, _) {
            final liked = LibraryStore.instance.isLiked(track.id);
            return _BottomModeIcon(
              tooltip: liked ? 'Undo Favorite' : 'Favorite',
              icon: liked
                  ? Icons.favorite_rounded
                  : Icons.favorite_border_rounded,
              active: liked,
              onPressed: () {
                HapticFeedback.lightImpact();
                LibraryStore.instance.toggleLike(track);
              },
            );
          },
        ),
        _BottomModeIcon(
          tooltip: timerActive ? 'Sleep timer (active)' : 'Sleep timer',
          icon: timerActive ? Icons.bedtime_rounded : Icons.bedtime_outlined,
          active: timerActive,
          onPressed: () {
            HapticFeedback.selectionClick();
            _showSleepSheet(context);
          },
        ),
        _BottomModeIcon(
          tooltip: 'Song info',
          icon: Icons.info_outline_rounded,
          active: false,
          onPressed: () {
            HapticFeedback.selectionClick();
            showSongDetailsSheet(context, track);
          },
        ),
      ],
    );
  }

  Widget _buildTrackInfoRow(
    BuildContext context,
    Track track,
    PlayerController controller,
  ) {
    final artist = track.artists.isEmpty ? 'Unknown artist' : track.artists;
    final titleRtl = _isRtl(track.name);
    final artistRtl = _isRtl(artist);
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onLongPress: () => _showMoreSheet(context, track, controller),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment:
                  titleRtl ? CrossAxisAlignment.end : CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                _MarqueeText(
                  text: track.name,
                  textDirection:
                      titleRtl ? TextDirection.rtl : TextDirection.ltr,
                  style: _amStyle(
                    text: track.name,
                    size: 21,
                    weight: FontWeight.w700,
                    color: _kWhite,
                    letterSpacing: -0.35,
                  ),
                ),
                const SizedBox(height: 2),
                _MarqueeText(
                  text: artist,
                  textDirection:
                      artistRtl ? TextDirection.rtl : TextDirection.ltr,
                  style: _amStyle(
                    text: artist,
                    size: 18,
                    weight: FontWeight.w400,
                    color: _kWhite.withValues(alpha: 0.65),
                    letterSpacing: -0.2,
                  ),
                ),
                if (controller.playingOffline) ...[
                  const SizedBox(height: 4),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.download_done_rounded,
                        size: 13,
                        color: _kWhite.withValues(alpha: 0.72),
                      ),
                      const SizedBox(width: 4),
                      Text(
                        'Playing offline',
                        style: _amStyle(
                          text: 'Playing offline',
                          size: 12,
                          weight: FontWeight.w500,
                          color: _kWhite.withValues(alpha: 0.72),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 8),
          _buildFavoriteCircle(track),
        ],
      ),
    );
  }

  Widget _buildFavoriteCircle(Track track) {
    return ListenableBuilder(
      listenable: LibraryStore.instance,
      builder: (context, _) {
        final liked = LibraryStore.instance.isLiked(track.id);
        return _AppleCircleIcon(
          tooltip: liked ? 'Undo Favorite' : 'Favorite',
          icon: liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
          active: liked,
          onPressed: () {
            HapticFeedback.lightImpact();
            LibraryStore.instance.toggleLike(track);
          },
        );
      },
    );
  }

  Widget _buildTransportRow(
    PlayerController controller, {
    required bool compact,
    double? compactT,
  }) {
    final t = compactT ?? (compact ? 1.0 : 0.0);
    final sideSize = ui.lerpDouble(50.0, 38.0, t)!;
    final playSize = ui.lerpDouble(64.0, 50.0, t)!;
    final boxH = ui.lerpDouble(72.0, 58.0, t)!;
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: [
        _BareGlyphButton(
          tooltip: 'Previous',
          icon: Icons.fast_rewind_rounded,
          iconSize: sideSize,
          hitSize: boxH,
          onPressed: () => _skipPrevious(controller),
        ),
        _BarePlayPauseButton(
          playing: controller.playing,
          loading: controller.loading,
          iconSize: playSize,
          hitSize: boxH + 8,
          onPressed: controller.toggle,
        ),
        _BareGlyphButton(
          tooltip: 'Next',
          icon: Icons.fast_forward_rounded,
          iconSize: sideSize,
          hitSize: boxH,
          onPressed: () => _skipNext(controller),
        ),
      ],
    );
  }

  Widget _buildBottomIcons(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceAround,
      children: [
        _BottomModeIcon(
          tooltip: 'Lyrics',
          icon: Icons.lyrics_rounded,
          active: _mode == _PlayerMode.lyrics,
          onPressed: () => _toggleMode(_PlayerMode.lyrics),
        ),
        _BottomModeIcon(
          tooltip: 'Audio output',
          icon: Icons.airplay_rounded,
          active: false,
          onPressed: () => _showAudioOutputSheet(context),
        ),
        _BottomModeIcon(
          tooltip: 'Playing Next',
          icon: Icons.format_list_bulleted_rounded,
          active: _mode == _PlayerMode.queue,
          onPressed: () => _toggleMode(_PlayerMode.queue),
        ),
      ],
    );
  }

  Widget _buildErrorStrip(PlayerController controller) {
    final needsReconnect = controller.appleAuthRequired;
    final reconnectBusy = needsReconnect && controller.appleAuthBusy;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
      decoration: BoxDecoration(
        color: Colors.red.shade900.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          const Icon(Icons.error_outline_rounded, size: 18, color: _kWhite),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              controller.error!,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: _kWhite,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          GlowTextButton(
            label: needsReconnect
                ? (reconnectBusy ? 'Signing in…' : 'Reconnect')
                : 'Retry',
            color: _kWhite,
            glowColor: _kWhite,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            onPressed: needsReconnect
                ? (reconnectBusy
                    ? null
                    : controller.reconnectAppleMusicAndRetry)
                : controller.retryCurrent,
          ),
        ],
      ),
    );
  }

  /* ------------------------------------------------------------------------ */
  /* Action Sheets (More, Audio Output, Speed, Sleep Timer)                   */
  /* ------------------------------------------------------------------------ */

  void _showMoreSheet(
    BuildContext context,
    Track track,
    PlayerController controller,
  ) {
    final artist = track.artists.isEmpty ? 'Unknown artist' : track.artists;
    showFrostedPopup<void>(
      context: context,
      backgroundColor: _kSheetBg,
      isScrollControlled: true,
      builder: (sheetCtx) => SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: CoverArt(url: track.images, size: 46, radius: 8),
                title: Text(
                  track.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: _amStyle(
                    text: track.name,
                    size: 15.5,
                    weight: FontWeight.w700,
                    color: _kWhite,
                  ),
                ),
                subtitle: Text(
                  artist,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: _amStyle(
                    text: artist,
                    size: 13,
                    weight: FontWeight.w400,
                    color: _kMuted,
                  ),
                ),
              ),
              const Divider(color: Color(0x26FFFFFF), height: 12),
              _sheetTile(Icons.info_outline_rounded, 'Song details', () {
                Navigator.of(sheetCtx).pop();
                showSongDetailsSheet(context, track);
              }),
              if (!track.id.startsWith('local:'))
                _sheetTile(
                  downloadActionIcon(
                    DownloadsManager.instance.entryForTrack(track),
                    source: track.source,
                  ),
                  downloadActionLabel(
                    DownloadsManager.instance.entryForTrack(track),
                    source: track.source,
                  ),
                  () {
                    Navigator.of(sheetCtx).pop();
                    handleTrackDownloadAction(context, track);
                  },
                ),
              _sheetTile(Icons.playlist_add_rounded, 'Add to a Playlist', () {
                Navigator.of(sheetCtx).pop();
                showAddToPlaylistSheet(context, track);
              }),
              _sheetTile(
                Icons.shuffle_rounded,
                controller.shuffle ? 'Turn Shuffle Off' : 'Shuffle',
                () {
                  Navigator.of(sheetCtx).pop();
                  controller.toggleShuffle();
                },
              ),
              _sheetTile(
                controller.loopMode == LoopMode.one
                    ? Icons.repeat_one_rounded
                    : Icons.repeat_rounded,
                switch (controller.loopMode) {
                  LoopMode.off => 'Repeat: Off',
                  LoopMode.all => 'Repeat: All',
                  LoopMode.one => 'Repeat: One',
                },
                () {
                  Navigator.of(sheetCtx).pop();
                  controller.cycleLoopMode();
                },
              ),
              _sheetTile(
                Icons.speed_rounded,
                'Playback Speed (${_fmtSpeed(controller.speed)})',
                () {
                  Navigator.of(sheetCtx).pop();
                  _showSpeedSheet(context);
                },
              ),
              _sheetTile(
                Icons.bedtime_outlined,
                controller.hasSleepTimer
                    ? 'Sleep Timer (active)'
                    : 'Sleep Timer',
                () {
                  Navigator.of(sheetCtx).pop();
                  _showSleepSheet(context);
                },
              ),
              _sheetTile(Icons.refresh_rounded, 'Refresh Stream', () {
                Navigator.of(sheetCtx).pop();
                controller.refreshCurrentStream();
              }),
              _sheetTile(Icons.copy_rounded, 'Copy Song Info', () {
                Navigator.of(sheetCtx).pop();
                final text = track.artists.isNotEmpty
                    ? '${track.name} — ${track.artists}'
                    : track.name;
                Clipboard.setData(ClipboardData(text: text));
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Song info copied')),
                );
              }),
              _sheetTile(Icons.article_outlined, 'View Logs', () {
                Navigator.of(sheetCtx).pop();
                Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const LogsScreen()),
                );
              }),
            ],
          ),
        ),
      ),
    );
  }

  void _showAudioOutputSheet(BuildContext context) {
    showFrostedPopup<void>(
      context: context,
      backgroundColor: _kSheetBg,
      builder: (sheetCtx) => StatefulBuilder(
        builder: (sheetCtx, refresh) => SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 6, 20, 22),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Audio Output',
                  style: TextStyle(
                    color: _kWhite,
                    fontSize: 19,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 16),
                _AppleVolumeRow(
                  volume: _volume,
                  onChanged: (v) {
                    refresh(() => _volume = v.clamp(0.0, 1.0));
                    unawaited(_setVolume(v));
                  },
                ),
                const SizedBox(height: 14),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: CircleAvatar(
                    backgroundColor: _kWhite.withValues(alpha: 0.14),
                    child: const Icon(
                      Icons.speaker_group_rounded,
                      color: _kWhite,
                    ),
                  ),
                  title: const Text(
                    'Speakers & Bluetooth',
                    style:
                        TextStyle(color: _kWhite, fontWeight: FontWeight.w600),
                  ),
                  subtitle: const Text(
                    'Switch system audio output device',
                    style: TextStyle(color: _kMuted, fontSize: 12.5),
                  ),
                  trailing: const Icon(
                    Icons.chevron_right_rounded,
                    color: _kMuted,
                  ),
                  onTap: () {
                    Navigator.of(sheetCtx).pop();
                    openAudioOutput();
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _showSpeedSheet(BuildContext context) {
    final controller = widget.playerController;
    const speeds = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0];
    showFrostedPopup<void>(
      context: context,
      backgroundColor: _kSheetBg,
      builder: (sheetCtx) => SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 6, 20, 22),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Playback Speed',
                style: TextStyle(
                  color: _kWhite,
                  fontSize: 19,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final s in speeds)
                    ChoiceChip(
                      label: Text(_fmtSpeed(s)),
                      selected: (controller.speed - s).abs() < 0.01,
                      showCheckmark: false,
                      side: BorderSide.none,
                      selectedColor: Colors.transparent,
                      backgroundColor: Colors.transparent,
                      labelStyle: TextStyle(
                        color: (controller.speed - s).abs() < 0.01
                            ? _kWhite
                            : _kMuted,
                        fontWeight: FontWeight.w700,
                      ),
                      onSelected: (_) {
                        controller.setSpeed(s);
                        Navigator.of(sheetCtx).pop();
                      },
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showSleepSheet(BuildContext context) {
    final controller = widget.playerController;
    const options = [
      (label: 'Off', minutes: 0),
      (label: '15 min', minutes: 15),
      (label: '30 min', minutes: 30),
      (label: '45 min', minutes: 45),
      (label: '60 min', minutes: 60),
    ];
    showFrostedPopup<void>(
      context: context,
      backgroundColor: _kSheetBg,
      builder: (sheetCtx) => SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                child: Text(
                  'Sleep Timer',
                  style: TextStyle(
                    color: _kWhite,
                    fontSize: 19,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              for (final opt in options)
                _sheetTile(
                  opt.minutes == 0
                      ? Icons.timer_off_outlined
                      : Icons.bedtime_outlined,
                  opt.label,
                  () {
                    controller.setSleepTimer(
                      opt.minutes == 0 ? null : Duration(minutes: opt.minutes),
                    );
                    Navigator.of(sheetCtx).pop();
                  },
                ),
              ListTile(
                leading: Icon(
                  Icons.music_note_outlined,
                  color: _kWhite.withValues(alpha: 0.88),
                ),
                title: const Text(
                  'End of current track',
                  style: TextStyle(color: _kWhite, fontWeight: FontWeight.w500),
                ),
                trailing: controller.sleepEndOfTrack
                    ? const Icon(Icons.check_rounded, color: _kWhite)
                    : null,
                onTap: () {
                  controller.setSleepEndOfTrack();
                  Navigator.of(sheetCtx).pop();
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _sheetTile(IconData icon, String label, VoidCallback onTap) =>
      ListTile(
        leading: Icon(icon, color: _kWhite.withValues(alpha: 0.88)),
        title: Text(
          label,
          style: const TextStyle(color: _kWhite, fontWeight: FontWeight.w500),
        ),
        onTap: onTap,
      );

  static String _fmtSpeed(double s) =>
      s == s.roundToDouble() ? '${s.toInt()}×' : '$s×';
}

/* ========================================================================== */
/* Inline "Playing Next" Queue with Nested Scroll Handoff                     */
/* ========================================================================== */

class _InlinePlayingNext extends StatefulWidget {
  final PlayerController controller;
  final ArtworkPalette palette;
  final double horizontalPadding;
  final ValueListenable<bool>? isFullyExpanded;

  const _InlinePlayingNext({
    super.key,
    required this.controller,
    required this.palette,
    required this.horizontalPadding,
    this.isFullyExpanded,
  });

  @override
  State<_InlinePlayingNext> createState() => _InlinePlayingNextState();
}

class _InlinePlayingNextState extends State<_InlinePlayingNext> {
  static const double _kHistoryHeaderH = 34.0;
  static const double _kQueueRowH = 64.0;

  late final ScrollController _scroll;
  int _lastActiveIndex = -1;
  String? _lastTrackId;

  double _offsetFor(int activeIndex) =>
      activeIndex > 0 ? _kHistoryHeaderH + activeIndex * _kQueueRowH : 0.0;

  @override
  void initState() {
    super.initState();
    _lastActiveIndex = widget.controller.currentIndex;
    _lastTrackId = widget.controller.current?.id;
    _scroll =
        ScrollController(initialScrollOffset: _offsetFor(_lastActiveIndex));
    widget.controller.addListener(_onControllerChanged);
  }

  @override
  void didUpdateWidget(covariant _InlinePlayingNext oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      widget.controller.addListener(_onControllerChanged);
      _lastActiveIndex = widget.controller.currentIndex;
      _lastTrackId = widget.controller.current?.id;
    }
  }

  void _onControllerChanged() {
    final nextIdx = widget.controller.currentIndex;
    final nextId = widget.controller.current?.id;
    if (nextId == _lastTrackId && nextIdx == _lastActiveIndex) return;
    final trackChanged = nextId != _lastTrackId;
    _lastActiveIndex = nextIdx;
    _lastTrackId = nextId;
    if (!trackChanged || !_scroll.hasClients) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final target =
          _offsetFor(nextIdx).clamp(0.0, _scroll.position.maxScrollExtent);
      if ((_scroll.offset - target).abs() > 4.0) {
        _scroll.animateTo(
          target,
          duration: const Duration(milliseconds: 280),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    _scroll.dispose();
    super.dispose();
  }

  Widget _buildQueueRow({
    required BuildContext context,
    required ScaffoldMessengerState messenger,
    required PlayerController controller,
    required List<Track> queue,
    required int queueIndex,
    required bool active,
    required bool played,
    required bool showAutoplayHeader,
    Widget? dragHandle,
  }) {
    final track = queue[queueIndex];
    var occ = 0;
    for (var i = 0; i < queueIndex; i++) {
      if (queue[i].source == track.source && queue[i].id == track.id) occ++;
    }
    final stableId = '${track.source}|${track.id}#$occ';
    final artist = track.artists.isEmpty ? 'Unknown artist' : track.artists;

    final rowContent = Dismissible(
      key: ValueKey('np-d-$stableId'),
      direction: active ? DismissDirection.none : DismissDirection.endToStart,
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 18),
        decoration: BoxDecoration(
          color: Colors.redAccent.withValues(alpha: 0.35),
          borderRadius: BorderRadius.circular(10),
        ),
        child: const Icon(
          Icons.delete_outline_rounded,
          color: _kWhite,
        ),
      ),
      onDismissed: (_) {
        final removedIndex = queueIndex;
        final removed = controller.removeAt(removedIndex);
        if (removed == null) return;
        messenger
          ..clearSnackBars()
          ..showSnackBar(
            SnackBar(
              content: Text('Removed "${removed.name}"'),
              action: SnackBarAction(
                label: 'Undo',
                onPressed: () => controller.insertTrack(removedIndex, removed),
              ),
            ),
          );
      },
      // Paint active row highlight on a local clipped Material so it can never
      // leak onto the ancestor Scaffold behind the scrubber.
      child: Opacity(
        opacity: played ? 0.68 : 1.0,
        child: Material(
          color: active ? _kWhite.withValues(alpha: 0.12) : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          clipBehavior: Clip.antiAlias,
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.only(
              left: 10,
              right: dragHandle != null ? 2 : 12,
            ),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
            leading: CoverArt(url: track.images, size: 46, radius: 7),
            title: Directionality(
              textDirection:
                  _isRtl(track.name) ? TextDirection.rtl : TextDirection.ltr,
              child: Text(
                track.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: _amStyle(
                  text: track.name,
                  size: 15,
                  weight: active ? FontWeight.w700 : FontWeight.w500,
                  color: _kWhite,
                ),
              ),
            ),
            subtitle: Text(
              artist,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: _amStyle(
                text: artist,
                size: 13,
                weight: FontWeight.w400,
                color: _kWhite.withValues(alpha: 0.58),
              ),
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (active)
                  Padding(
                    padding: EdgeInsets.only(
                      right: dragHandle != null ? 6 : 2,
                    ),
                    child: PlayingBars(
                      playing: controller.playing,
                      size: 14,
                      color: _kWhite,
                    ),
                  ),
                if (dragHandle != null) dragHandle,
              ],
            ),
            onTap:
                active ? null : () => controller.jumpToQueueIndex(queueIndex),
          ),
        ),
      ),
    );

    if (showAutoplayHeader) {
      return Column(
        key: ValueKey('np-q-$stableId'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
            child: Text(
              'AutoPlay • Similar Music',
              style: TextStyle(
                color: _kWhite.withValues(alpha: 0.62),
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          rowContent,
        ],
      );
    }
    return KeyedSubtree(
      key: ValueKey('np-q-$stableId'),
      child: rowContent,
    );
  }

  @override
  Widget build(BuildContext context) {
    final messenger = ScaffoldMessenger.of(context);
    final controller = widget.controller;
    final queue = controller.queue;
    final activeIndex = controller.currentIndex;
    final radioStart = controller.radioStartIndex;
    final hPad = widget.horizontalPadding;
    final listHPad = math.max(8.0, hPad - 12);
    final hasValidActive = activeIndex >= 0 && activeIndex < queue.length;
    final historyCount = hasValidActive ? activeIndex : 0;
    final upNextStart = hasValidActive ? activeIndex + 1 : 0;
    final upNextCount = math.max(0, queue.length - upNextStart);

    Widget buildList(bool canScroll) {
      return ShaderMask(
        shaderCallback: (bounds) => const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Colors.transparent,
            Colors.white,
            Colors.white,
            Colors.transparent,
          ],
          stops: [0.0, 0.09, 0.87, 1.0],
        ).createShader(bounds),
        blendMode: BlendMode.dstIn,
        child: ClipRect(
          child: CustomScrollView(
            controller: _scroll,
            clipBehavior: Clip.hardEdge,
            physics: canScroll
                ? const BouncingScrollPhysics(
                    parent: AlwaysScrollableScrollPhysics(),
                  )
                : const NeverScrollableScrollPhysics(),
            slivers: [
              const SliverToBoxAdapter(child: SizedBox(height: 16)),
              if (historyCount > 0) ...[
                SliverPadding(
                  padding: EdgeInsets.symmetric(horizontal: listHPad),
                  sliver: SliverToBoxAdapter(
                    child: SizedBox(
                      height: _kHistoryHeaderH,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        child: Row(
                          children: [
                            Icon(
                              Icons.history_rounded,
                              size: 16,
                              color: _kWhite.withValues(alpha: 0.54),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              'History',
                              style: TextStyle(
                                color: _kWhite.withValues(alpha: 0.62),
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 0.2,
                              ),
                            ),
                            const Spacer(),
                            Text(
                              '$historyCount played',
                              style: TextStyle(
                                color: _kWhite.withValues(alpha: 0.42),
                                fontSize: 11.5,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                SliverPadding(
                  padding: EdgeInsets.symmetric(horizontal: listHPad),
                  sliver: SliverFixedExtentList(
                    itemExtent: _kQueueRowH,
                    delegate: SliverChildBuilderDelegate(
                      (context, index) => _buildQueueRow(
                        context: context,
                        messenger: messenger,
                        controller: controller,
                        queue: queue,
                        queueIndex: index,
                        active: false,
                        played: true,
                        showAutoplayHeader: false,
                      ),
                      childCount: historyCount,
                    ),
                  ),
                ),
              ],
              if (hasValidActive)
                SliverPadding(
                  padding: EdgeInsets.symmetric(horizontal: listHPad),
                  sliver: SliverToBoxAdapter(
                    child: _buildQueueRow(
                      context: context,
                      messenger: messenger,
                      controller: controller,
                      queue: queue,
                      queueIndex: activeIndex,
                      active: true,
                      played: false,
                      showAutoplayHeader: false,
                    ),
                  ),
                ),
              if (hasValidActive && upNextCount > 0)
                SliverPadding(
                  padding:
                      EdgeInsets.fromLTRB(listHPad + 10, 12, listHPad + 10, 4),
                  sliver: SliverToBoxAdapter(
                    child: Text(
                      'Up Next • $upNextCount',
                      style: TextStyle(
                        color: _kWhite.withValues(alpha: 0.56),
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.2,
                      ),
                    ),
                  ),
                ),
              if (upNextCount > 0)
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(listHPad, 0, listHPad, 28),
                  sliver: SliverReorderableList(
                    itemCount: upNextCount,
                    onReorderItem: (oldLocal, newLocal) {
                      final oldQ = upNextStart + oldLocal;
                      final adjustedLocal =
                          newLocal > oldLocal ? newLocal + 1 : newLocal;
                      final newQ = upNextStart + adjustedLocal;
                      controller.moveQueueItem(oldQ, newQ);
                    },
                    proxyDecorator: (child, index, anim) => Material(
                      color: _kSheetBg.withValues(alpha: 0.85),
                      borderRadius: BorderRadius.circular(12),
                      clipBehavior: Clip.antiAlias,
                      child: child,
                    ),
                    itemBuilder: (context, localIndex) {
                      final qIdx = upNextStart + localIndex;
                      return _buildQueueRow(
                        context: context,
                        messenger: messenger,
                        controller: controller,
                        queue: queue,
                        queueIndex: qIdx,
                        active: false,
                        played: false,
                        showAutoplayHeader:
                            radioStart >= 0 && qIdx == radioStart,
                        dragHandle: ReorderableDragStartListener(
                          index: localIndex,
                          child: Padding(
                            padding: const EdgeInsets.all(10),
                            child: Icon(
                              Icons.drag_handle_rounded,
                              size: 20,
                              color: _kWhite.withValues(alpha: 0.48),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                )
              else if (hasValidActive)
                SliverPadding(
                  padding:
                      EdgeInsets.fromLTRB(listHPad + 12, 18, listHPad + 12, 24),
                  sliver: SliverToBoxAdapter(
                    child: Text(
                      'No upcoming tracks in queue',
                      style: TextStyle(
                        color: _kWhite.withValues(alpha: 0.42),
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
    }

    // Absorb vertical drags anywhere inside the queue pane (header, empty
    // state, or list edges) so only the queue reacts and Now Playing never
    // collapses from inside the queue area.
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onVerticalDragStart: (_) {},
      onVerticalDragUpdate: (_) {},
      onVerticalDragEnd: (_) {},
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(hPad, 4, hPad, 8),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Playing Next',
                        style: TextStyle(
                          color: _kWhite,
                          fontSize: 16.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        controller.queueContext,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: _kWhite.withValues(alpha: 0.56),
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
                _QueueModeSquare(
                  tooltip: 'Shuffle',
                  icon: Icons.shuffle_rounded,
                  active: controller.shuffle,
                  onPressed: controller.toggleShuffle,
                ),
                const SizedBox(width: 8),
                _QueueModeSquare(
                  tooltip: 'Repeat',
                  icon: controller.loopMode == LoopMode.one
                      ? Icons.repeat_one_rounded
                      : Icons.repeat_rounded,
                  active: controller.loopMode != LoopMode.off,
                  onPressed: controller.cycleLoopMode,
                ),
                const SizedBox(width: 8),
                _QueueModeSquare(
                  tooltip: 'Autoplay',
                  icon: Icons.all_inclusive_rounded,
                  active: controller.autoplayRecommendations,
                  onPressed: () => controller.autoplayRecommendations =
                      !controller.autoplayRecommendations,
                ),
              ],
            ),
          ),
          if (queue.length > 1)
            Padding(
              padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 6),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  GlowTextButton(
                    label: 'Save',
                    color: _kWhite.withValues(alpha: 0.72),
                    glowColor: _kWhite,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    textStyle: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                    onPressed: () async {
                      final pl = await showCreatePlaylistDialog(
                        context,
                        initialTracks: queue,
                        suggestedName: controller.queueContext,
                      );
                      if (pl != null && context.mounted) {
                        messenger.showSnackBar(
                          SnackBar(
                            content: Text(
                              'Saved "${pl.name}" (${pl.tracks.length} songs)',
                            ),
                          ),
                        );
                      }
                    },
                  ),
                  GlowTextButton(
                    label: 'Clear',
                    color: _kWhite.withValues(alpha: 0.72),
                    glowColor: _kWhite,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    textStyle: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                    onPressed: () => controller.clearQueue(keepCurrent: true),
                  ),
                ],
              ),
            ),
          Expanded(
            child: queue.isEmpty
                ? const EmptyState(
                    icon: Icons.queue_music_rounded,
                    title: 'Queue is empty',
                  )
                : widget.isFullyExpanded == null
                    ? buildList(true)
                    : ValueListenableBuilder<bool>(
                        valueListenable: widget.isFullyExpanded!,
                        builder: (_, expanded, __) => buildList(expanded),
                      ),
          ),
        ],
      ),
    );
  }
}

class _QueueModeSquare extends StatelessWidget {
  final String tooltip;
  final IconData icon;
  final bool active;
  final VoidCallback onPressed;

  const _QueueModeSquare({
    required this.tooltip,
    required this.icon,
    required this.active,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: GlowSurface(
        onTap: onPressed,
        glowColor: _kWhite,
        glowSize: 48,
        child: SizedBox(
          width: 40,
          height: 36,
          child: Center(
            child: Icon(
              icon,
              size: 20,
              color: active ? _kWhite : _kWhite.withValues(alpha: 0.45),
            ),
          ),
        ),
      ),
    );
  }
}

class _ArtSlideItem {
  final String key;
  final String url;

  const _ArtSlideItem({required this.key, required this.url});
}

/// Directional horizontal carousel for song-change artwork transitions.
///
/// Slides outgoing and incoming cards strictly along the X axis with zero
/// crossfade:
/// - Next / auto-advance (`skipDirection >= 0`): outgoing exits left, incoming
///   enters from right.
/// - Previous (`skipDirection < 0`): outgoing exits right, incoming enters from
///   left.
class _ArtworkSlideCarousel extends StatefulWidget {
  final String itemKey;
  final String artworkUrl;
  final int skipDirection;
  final double borderRadius;
  final double shadowAlpha;
  final double shadowBlur;
  final double shadowOffsetY;
  final double scale;
  final bool clipToSlot;
  final double gapFraction;

  const _ArtworkSlideCarousel({
    super.key,
    required this.itemKey,
    required this.artworkUrl,
    required this.skipDirection,
    required this.borderRadius,
    required this.shadowAlpha,
    required this.shadowBlur,
    required this.shadowOffsetY,
    required this.scale,
    required this.clipToSlot,
    required this.gapFraction,
  });

  @override
  State<_ArtworkSlideCarousel> createState() => _ArtworkSlideCarouselState();
}

class _ArtworkSlideCarouselState extends State<_ArtworkSlideCarousel>
    with SingleTickerProviderStateMixin {
  static const Duration _slideDuration = Duration(milliseconds: 420);
  static const Cubic _slideEasing = Cubic(0.22, 1.0, 0.36, 1.0);

  late final AnimationController _slideCtrl = AnimationController(
    vsync: this,
    duration: _slideDuration,
    value: 1.0,
  );
  late final CurvedAnimation _slideCurve = CurvedAnimation(
    parent: _slideCtrl,
    curve: _slideEasing,
  );

  late _ArtSlideItem _current;
  late Widget _currentArt;
  _ArtSlideItem? _outgoing;
  Widget? _outgoingArt;

  double _outStartFrac = 0.0;
  double _outEndFrac = -1.0;
  double _inStartFrac = 1.0;
  double _inEndFrac = 0.0;

  String get _resolvedKey =>
      widget.itemKey.isNotEmpty ? widget.itemKey : widget.artworkUrl;

  Widget _buildArt(_ArtSlideItem item) => RepaintBoundary(
        key: ValueKey('art-slide-item-${item.key}'),
        child: _HighResArt(url: item.url),
      );

  @override
  void initState() {
    super.initState();
    _current = _ArtSlideItem(key: _resolvedKey, url: widget.artworkUrl);
    _currentArt = _buildArt(_current);
    _slideCtrl.addStatusListener(_onSlideStatus);
  }

  void _onSlideStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && _outgoing != null && mounted) {
      setState(() {
        _outgoing = null;
        _outgoingArt = null;
      });
    }
  }

  @override
  void didUpdateWidget(_ArtworkSlideCarousel oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextKey = _resolvedKey;
    if (nextKey == _current.key) {
      // Same track received an updated artwork URL (e.g. after enrichment):
      // refresh the image in place without triggering a horizontal slide.
      if (widget.artworkUrl != _current.url) {
        _current = _ArtSlideItem(key: nextKey, url: widget.artworkUrl);
        _currentArt = _buildArt(_current);
      }
      return;
    }

    final nextItem = _ArtSlideItem(key: nextKey, url: widget.artworkUrl);
    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (reduceMotion) {
      _outgoing = null;
      _outgoingArt = null;
      _current = nextItem;
      _currentArt = _buildArt(nextItem);
      _slideCtrl.value = 1.0;
      return;
    }

    final dir = (widget.skipDirection < 0 ? -1 : 1).toDouble();
    final curInFrac = (_outgoing != null && _slideCtrl.value < 1.0)
        ? ui.lerpDouble(_inStartFrac, _inEndFrac, _slideCurve.value)!
        : 0.0;

    // Keep outgoing and incoming separated by at least one full slot width
    // even across rapid consecutive skips so cards never snap back or overlap.
    _outgoing = _current;
    _outgoingArt = _currentArt;
    _current = nextItem;
    _currentArt = _buildArt(nextItem);

    _outStartFrac = curInFrac;
    _outEndFrac = -dir;
    _inStartFrac = (curInFrac * dir > 0.0) ? curInFrac + dir : dir;
    _inEndFrac = 0.0;

    _slideCtrl.forward(from: 0.0);
  }

  @override
  void dispose() {
    _slideCtrl.removeStatusListener(_onSlideStatus);
    _slideCurve.dispose();
    _slideCtrl.dispose();
    super.dispose();
  }

  Widget _styleCard(Widget child) {
    final radius = widget.borderRadius;
    final card = DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        boxShadow: widget.shadowAlpha > 0.001
            ? [
                BoxShadow(
                  color: Colors.black.withValues(alpha: widget.shadowAlpha),
                  blurRadius: widget.shadowBlur,
                  offset: Offset(0, widget.shadowOffsetY),
                ),
              ]
            : null,
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        clipBehavior: Clip.antiAlias,
        child: child,
      ),
    );
    return widget.scale == 1.0
        ? card
        : Transform.scale(scale: widget.scale, child: card);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.hasBoundedWidth && constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : 0.0;
        final gap = widget.clipToSlot
            ? 0.0
            : (w * widget.gapFraction).clamp(24.0, 36.0);
        final stride = w + gap;

        final stack = AnimatedBuilder(
          animation: _slideCurve,
          builder: (context, _) {
            final t = _slideCurve.value;
            final sliding = _outgoing != null && _outgoingArt != null && t < 1.0;

            Widget wrapSlide(
              Key slotKey,
              Widget art,
              double frac, {
              required bool isCard,
            }) {
              final styled =
                  isCard ? _styleCard(art) : SizedBox.expand(child: art);
              return Transform.translate(
                key: slotKey,
                offset: Offset(frac * stride, 0.0),
                child: styled,
              );
            }

            // Keep the active track permanently at Stack slot 0 so settling
            // from sliding -> idle never unmounts or flickers _HighResArt.
            final inFrac =
                sliding ? ui.lerpDouble(_inStartFrac, _inEndFrac, t)! : 0.0;
            final outFrac =
                sliding ? ui.lerpDouble(_outStartFrac, _outEndFrac, t)! : 0.0;
            return Stack(
              fit: StackFit.expand,
              clipBehavior: widget.clipToSlot ? Clip.hardEdge : Clip.none,
              children: [
                wrapSlide(
                  ValueKey('art-slot-current-${_current.key}'),
                  _currentArt,
                  inFrac,
                  isCard: !widget.clipToSlot,
                ),
                if (sliding)
                  wrapSlide(
                    ValueKey('art-slot-outgoing-${_outgoing!.key}'),
                    _outgoingArt!,
                    outFrac,
                    isCard: !widget.clipToSlot,
                  ),
              ],
            );
          },
        );

        if (widget.clipToSlot) {
          return _styleCard(stack);
        }
        return stack;
      },
    );
  }
}

class _HighResArt extends StatelessWidget {
  final String url;

  const _HighResArt({required this.url});

  @override
  Widget build(BuildContext context) {
    final fullUrl = originalArtworkUrl(url);
    final thumbUrl = thumbnailArtworkUrl(url);
    final placeholder = LayoutBuilder(
      builder: (context, box) => Container(
        color: const Color(0xFF232326),
        child: Center(
          child: Icon(
            Icons.music_note_rounded,
            size: (math.min(box.maxWidth, box.maxHeight) * 0.28).clamp(
              18.0,
              96.0,
            ),
            color: _kWhite.withValues(alpha: 0.4),
          ),
        ),
      ),
    );
    if (url.isEmpty) return placeholder;
    final trimmed = url.trim();
    String? localPath;
    if (trimmed.startsWith('file://')) {
      try {
        localPath = Uri.parse(trimmed).toFilePath();
      } catch (_) {}
    } else if (trimmed.startsWith('/')) {
      localPath = trimmed;
    }

    if (localPath != null) {
      return SizedBox.expand(
        key: ValueKey(url),
        child: Image.file(
          File(localPath),
          fit: BoxFit.cover,
          cacheWidth: 1080,
          gaplessPlayback: true,
          errorBuilder: (_, __, ___) => placeholder,
        ),
      );
    }

    return Stack(
      key: ValueKey(url),
      fit: StackFit.expand,
      children: [
        Image.network(
          thumbUrl,
          fit: BoxFit.cover,
          cacheWidth: 240,
          cacheHeight: 240,
          gaplessPlayback: true,
          errorBuilder: (_, __, ___) => placeholder,
        ),
        Image.network(
          fullUrl,
          fit: BoxFit.cover,
          cacheWidth: 1080,
          gaplessPlayback: true,
          errorBuilder: (_, __, ___) => const SizedBox.shrink(),
          frameBuilder: (context, child, frame, wasSync) {
            if (wasSync) return child;
            return AnimatedOpacity(
              opacity: frame == null ? 0 : 1,
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOut,
              child: child,
            );
          },
        ),
      ],
    );
  }
}

/* ========================================================================== */
/* Scrubber, Volume Sheet Control & Bare Transport Buttons                    */
/* ========================================================================== */

class _AppleScrubber extends StatefulWidget {
  final PlayerController controller;

  const _AppleScrubber({super.key, required this.controller});

  @override
  State<_AppleScrubber> createState() => _AppleScrubberState();
}

class _AppleScrubberState extends State<_AppleScrubber> {
  // Shared across Artwork, Lyrics, Queue & Fullscreen Lyrics modes so toggling
  // between remaining and total duration stays consistent everywhere.
  static final ValueNotifier<bool> _showTotalDuration = ValueNotifier<bool>(
    false,
  );

  bool _dragging = false;
  bool _cancelArmed = false;
  double _dragRatio = 0;
  double _dragStartRatio = 0;
  String _lastTrackKey = '';

  String _trackKey(PlayerController controller) {
    final t = controller.current;
    return t == null ? '' : '${t.source}|${t.id}';
  }

  @override
  void initState() {
    super.initState();
    _lastTrackKey = _trackKey(widget.controller);
    widget.controller.addListener(_onControllerChanged);
  }

  @override
  void didUpdateWidget(covariant _AppleScrubber oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      _lastTrackKey = _trackKey(widget.controller);
      widget.controller.addListener(_onControllerChanged);
      if (_dragging || _cancelArmed) {
        _dragging = false;
        _cancelArmed = false;
      }
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    super.dispose();
  }

  void _onControllerChanged() {
    final key = _trackKey(widget.controller);
    if (key == _lastTrackKey) return;
    _lastTrackKey = key;
    if ((_dragging || _cancelArmed) && mounted) {
      setState(() {
        _dragging = false;
        _cancelArmed = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<PlaybackProgress>(
      valueListenable: widget.controller.progress,
      builder: (context, prog, _) {
        final durationMs = prog.duration.inMilliseconds;
        final shownRatio = _dragging
            ? (_cancelArmed ? _dragStartRatio : _dragRatio)
            : prog.ratio;
        final elapsed = _dragging
            ? Duration(milliseconds: (durationMs * shownRatio).round())
            : prog.position;
        final remaining = durationMs > 0
            ? Duration(
                milliseconds: math.max(0, durationMs - elapsed.inMilliseconds),
              )
            : Duration.zero;
        final textColor = (_dragging && !_cancelArmed)
            ? _kWhite
            : _kWhite.withValues(alpha: 0.56);

        return Stack(
          clipBehavior: Clip.none,
          children: [
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _CapsuleBar(
                  ratio: shownRatio,
                  active: _dragging && !_cancelArmed,
                  enableCancelZone: true,
                  onTapSeek: durationMs <= 0
                      ? null
                      : (r) {
                          HapticFeedback.selectionClick();
                          unawaited(
                            widget.controller.seek(
                              Duration(milliseconds: (durationMs * r).round()),
                            ),
                          );
                        },
                  onScrubStart: durationMs <= 0
                      ? null
                      : (r) {
                          HapticFeedback.selectionClick();
                          setState(() {
                            _dragging = true;
                            _cancelArmed = false;
                            _dragStartRatio = prog.ratio;
                            _dragRatio = r;
                          });
                        },
                  onScrubUpdate: durationMs <= 0
                      ? null
                      : (r) => setState(() => _dragRatio = r),
                  onCancelArmedChanged: (armed) {
                    if (armed == _cancelArmed) return;
                    if (armed) {
                      HapticFeedback.mediumImpact();
                    } else {
                      HapticFeedback.selectionClick();
                    }
                    setState(() => _cancelArmed = armed);
                  },
                  onScrubEnd: durationMs <= 0
                      ? null
                      : (r) {
                          final cancelled = _cancelArmed;
                          setState(() {
                            _dragging = false;
                            _cancelArmed = false;
                          });
                          if (cancelled) return;
                          final target = Duration(
                            milliseconds: (durationMs * r).round(),
                          );
                          unawaited(widget.controller.seek(target));
                        },
                  onScrubCancel: () {
                    if (!_dragging) return;
                    setState(() {
                      _dragging = false;
                      _cancelArmed = false;
                    });
                  },
                ),
                const SizedBox(height: 6),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    AnimatedDefaultTextStyle(
                      duration: const Duration(milliseconds: 140),
                      style: TextStyle(
                        color: textColor,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                      child: Text(formatDuration(elapsed)),
                    ),
                    ValueListenableBuilder<bool>(
                      valueListenable: _showTotalDuration,
                      builder: (context, showTotal, _) {
                        final rightLabel = durationMs <= 0
                            ? '--:--'
                            : showTotal
                                ? formatDuration(prog.duration)
                                : '-${formatDuration(remaining)}';
                        return GlowSurface(
                          onTap: () {
                            HapticFeedback.selectionClick();
                            _showTotalDuration.value = !showTotal;
                          },
                          tooltip: showTotal
                              ? 'Show remaining time'
                              : 'Show total duration',
                          glowColor: _kWhite,
                          glowSize: 48,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 2,
                            vertical: 2,
                          ),
                          child: AnimatedDefaultTextStyle(
                            duration: const Duration(milliseconds: 140),
                            style: TextStyle(
                              color: textColor,
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              fontFeatures: const [
                                FontFeature.tabularFigures()
                              ],
                            ),
                            child: Text(rightLabel),
                          ),
                        );
                      },
                    ),
                  ],
                ),
              ],
            ),
            // Floating frosted cross button above the seekbar while scrubbing;
            // sliding the finger onto it cancels the seek without lifting.
            // Mount BackdropFilter only while actively dragging so idle
            // playback and Lyrics/Queue morphs pay zero hidden blur cost.
            if (_dragging)
              Positioned(
                top: -54,
                left: 0,
                right: 0,
                child: IgnorePointer(
                  child: Center(
                    child: TweenAnimationBuilder<double>(
                      tween: Tween<double>(begin: 0.0, end: 1.0),
                      duration: const Duration(milliseconds: 160),
                      curve: Curves.easeOutCubic,
                      builder: (context, enter, child) => Opacity(
                        opacity: enter,
                        child: Transform.scale(
                          scale: ui.lerpDouble(0.72, 1.0, enter)!,
                          child: child,
                        ),
                      ),
                      child: AnimatedScale(
                        scale: _cancelArmed ? 1.18 : 1.0,
                        duration: const Duration(milliseconds: 170),
                        curve: const Cubic(0.22, 1.0, 0.36, 1.0),
                        child: ClipOval(
                          child: BackdropFilter(
                            filter: ui.ImageFilter.blur(
                              sigmaX: 16,
                              sigmaY: 16,
                            ),
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 140),
                              width: 42,
                              height: 42,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: _cancelArmed
                                    ? Colors.white.withValues(alpha: 0.94)
                                    : Colors.black.withValues(alpha: 0.38),
                              ),
                              child: Icon(
                                Icons.close_rounded,
                                size: 21,
                                color: _cancelArmed
                                    ? const Color(0xFF1C1C1E)
                                    : _kWhite,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _AppleVolumeRow extends StatefulWidget {
  final double volume;
  final ValueChanged<double> onChanged;

  const _AppleVolumeRow({required this.volume, required this.onChanged});

  @override
  State<_AppleVolumeRow> createState() => _AppleVolumeRowState();
}

class _AppleVolumeRowState extends State<_AppleVolumeRow> {
  bool _dragging = false;

  @override
  Widget build(BuildContext context) {
    final iconColor = _dragging ? _kWhite : _kWhite.withValues(alpha: 0.56);
    return Row(
      children: [
        Icon(
          widget.volume <= 0.01
              ? Icons.volume_mute_rounded
              : Icons.volume_down_rounded,
          size: 18,
          color: iconColor,
        ),
        const SizedBox(width: 10),
        Expanded(
          child: _CapsuleBar(
            ratio: widget.volume.clamp(0.0, 1.0),
            active: _dragging,
            onTapSeek: widget.onChanged,
            onScrubStart: (r) {
              setState(() => _dragging = true);
              widget.onChanged(r);
            },
            onScrubUpdate: widget.onChanged,
            onScrubEnd: (r) {
              widget.onChanged(r);
              setState(() => _dragging = false);
            },
          ),
        ),
        const SizedBox(width: 10),
        Icon(Icons.volume_up_rounded, size: 18, color: iconColor),
      ],
    );
  }
}

class _CapsuleBar extends StatelessWidget {
  final double ratio;
  final bool active;
  final bool enableCancelZone;
  final ValueChanged<double>? onTapSeek;
  final ValueChanged<double>? onScrubStart;
  final ValueChanged<double>? onScrubUpdate;
  final ValueChanged<double>? onScrubEnd;
  final VoidCallback? onScrubCancel;
  final ValueChanged<bool>? onCancelArmedChanged;

  const _CapsuleBar({
    required this.ratio,
    required this.active,
    this.enableCancelZone = false,
    this.onTapSeek,
    this.onScrubStart,
    this.onScrubUpdate,
    this.onScrubEnd,
    this.onScrubCancel,
    this.onCancelArmedChanged,
  });

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = math.max(1.0, constraints.maxWidth);
        double ratioFor(double dx) => (dx / width).clamp(0.0, 1.0);
        final height = active ? 13.0 : 7.0;
        final cancelCenter = Offset(width / 2.0, -33.0);

        void checkCancelZone(Offset pos) {
          if (!enableCancelZone || onCancelArmedChanged == null) return;
          final armed = (pos - cancelCenter).distance <= 38.0;
          onCancelArmedChanged!(armed);
        }

        final bar = SizedBox(
          height: 22,
          child: Center(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              curve: Curves.easeOutCubic,
              height: height,
              width: double.infinity,
              decoration: BoxDecoration(
                color: _kWhite.withValues(alpha: active ? 0.28 : 0.20),
                borderRadius: BorderRadius.circular(999),
              ),
              clipBehavior: Clip.antiAlias,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (ratio > 0)
                    FractionallySizedBox(
                      alignment: Alignment.centerLeft,
                      widthFactor: ratio.clamp(0.0, 1.0),
                      child: ColoredBox(
                        color:
                            active ? _kWhite : _kWhite.withValues(alpha: 0.80),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );

        if (enableCancelZone) {
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: onTapSeek == null
                ? null
                : (d) => onTapSeek!(ratioFor(d.localPosition.dx)),
            onPanStart: onScrubStart == null
                ? null
                : (d) => onScrubStart!(ratioFor(d.localPosition.dx)),
            onPanUpdate: onScrubUpdate == null
                ? null
                : (d) {
                    checkCancelZone(d.localPosition);
                    onScrubUpdate!(ratioFor(d.localPosition.dx));
                  },
            onPanEnd: onScrubEnd == null ? null : (_) => onScrubEnd!(ratio),
            onPanCancel: onScrubCancel,
            child: bar,
          );
        }

        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: onTapSeek == null
              ? null
              : (d) => onTapSeek!(ratioFor(d.localPosition.dx)),
          onHorizontalDragStart: onScrubStart == null
              ? null
              : (d) => onScrubStart!(ratioFor(d.localPosition.dx)),
          onHorizontalDragUpdate: onScrubUpdate == null
              ? null
              : (d) => onScrubUpdate!(ratioFor(d.localPosition.dx)),
          onHorizontalDragEnd:
              onScrubEnd == null ? null : (_) => onScrubEnd!(ratio),
          onHorizontalDragCancel:
              onScrubEnd == null ? null : () => onScrubEnd!(ratio),
          child: bar,
        );
      },
    );
  }
}

class _AppleCircleIcon extends StatelessWidget {
  final String tooltip;
  final IconData icon;
  final VoidCallback onPressed;
  final bool active;

  const _AppleCircleIcon({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.active = false,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: GlowSurface(
        onTap: onPressed,
        glowColor: active ? const Color(0xFFFF375F) : _kWhite,
        glowSize: 52,
        child: SizedBox(
          width: 40,
          height: 40,
          child: Center(
            child: Icon(
              icon,
              size: 24,
              color: active
                  ? const Color(0xFFFF375F)
                  : _kWhite.withValues(alpha: 0.70),
            ),
          ),
        ),
      ),
    );
  }
}

class _BareGlyphButton extends StatelessWidget {
  final String tooltip;
  final IconData icon;
  final double iconSize;
  final double hitSize;
  final VoidCallback onPressed;

  const _BareGlyphButton({
    required this.tooltip,
    required this.icon,
    required this.iconSize,
    required this.hitSize,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return GlowSurface(
      onTap: () {
        HapticFeedback.selectionClick();
        onPressed();
      },
      tooltip: tooltip,
      glowColor: _kWhite,
      glowSize: hitSize + 10,
      child: SizedBox(
        width: hitSize,
        height: hitSize,
        child: Center(child: Icon(icon, size: iconSize, color: _kWhite)),
      ),
    );
  }
}

class _BarePlayPauseButton extends StatelessWidget {
  final bool playing;
  final bool loading;
  final double iconSize;
  final double hitSize;
  final VoidCallback onPressed;

  const _BarePlayPauseButton({
    required this.playing,
    required this.loading,
    required this.iconSize,
    required this.hitSize,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return GlowSurface(
      onTap: () {
        HapticFeedback.lightImpact();
        onPressed();
      },
      tooltip: playing ? 'Pause' : 'Play',
      glowColor: _kWhite,
      glowSize: hitSize + 18,
      child: SizedBox(
        width: hitSize,
        height: hitSize,
        child: Center(
          child: loading
              ? const SizedBox(
                  width: 30,
                  height: 30,
                  child: CircularProgressIndicator(
                    strokeWidth: 3,
                    color: _kWhite,
                  ),
                )
              : Icon(
                  playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                  size: iconSize,
                  color: _kWhite,
                ),
        ),
      ),
    );
  }
}

class _BottomModeIcon extends StatelessWidget {
  final String tooltip;
  final IconData icon;
  final bool active;
  final VoidCallback onPressed;

  const _BottomModeIcon({
    required this.tooltip,
    required this.icon,
    required this.active,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return GlowSurface(
      onTap: onPressed,
      tooltip: tooltip,
      glowColor: _kWhite,
      glowSize: 68,
      child: SizedBox(
        width: 44,
        height: 36,
        child: Center(
          child: Icon(
            icon,
            size: 22,
            color: active ? _kWhite : _kWhite.withValues(alpha: 0.50),
          ),
        ),
      ),
    );
  }
}

/// Pure-Flutter single-line one-way continuous marquee (Apple Music style:
/// glides endlessly in the reading direction and never reverses back).
class _MarqueeText extends StatefulWidget {
  final String text;
  final TextStyle style;
  final TextDirection textDirection;
  final bool freeze;

  const _MarqueeText({
    required this.text,
    required this.style,
    required this.textDirection,
    this.freeze = false,
  });

  @override
  State<_MarqueeText> createState() => _MarqueeTextState();
}

class _MarqueeTextState extends State<_MarqueeText> {
  static const double _gap = 48.0;
  static const double _speedPxPerSec = 34.0;
  static const Duration _pauseDuration = Duration(milliseconds: 1800);

  final ScrollController _scroll = ScrollController();
  Timer? _timer;
  double _lastCycleWidth = 0.0;
  bool _running = false;
  int _generation = 0;

  @override
  void didUpdateWidget(_MarqueeText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text ||
        oldWidget.textDirection != widget.textDirection ||
        (widget.freeze && !oldWidget.freeze)) {
      _stopLoop();
      if (_scroll.hasClients) _scroll.jumpTo(0.0);
    }
  }

  @override
  void dispose() {
    _stopLoop();
    _scroll.dispose();
    super.dispose();
  }

  void _stopLoop() {
    _generation++;
    _running = false;
    _timer?.cancel();
    _timer = null;
  }

  void _ensureLoop(double overflow, double cycleWidth) {
    if (overflow <= 2.0) {
      if (_running) {
        _stopLoop();
        if (_scroll.hasClients) _scroll.jumpTo(0.0);
      }
      _lastCycleWidth = 0.0;
      return;
    }
    if (_running && (cycleWidth - _lastCycleWidth).abs() < 2.0) return;
    _stopLoop();
    _lastCycleWidth = cycleWidth;
    _running = true;
    final gen = _generation;
    _scheduleCycle(gen, cycleWidth);
  }

  void _scheduleCycle(int gen, double cycleWidth) {
    _timer = Timer(_pauseDuration, () async {
      if (!mounted || gen != _generation || !_scroll.hasClients) return;
      final durationMs =
          ((cycleWidth / _speedPxPerSec) * 1000).round().clamp(2400, 24000);
      try {
        await _scroll.animateTo(
          cycleWidth,
          duration: Duration(milliseconds: durationMs),
          curve: Curves.linear,
        );
      } catch (_) {
        return;
      }
      if (!mounted || gen != _generation || !_scroll.hasClients) return;
      // Seamless invisible reset: the second copy sits at the exact same pixel
      // offset as offset 0.0, so scrolling only ever moves in one direction.
      _scroll.jumpTo(0.0);
      _scheduleCycle(gen, cycleWidth);
    });
  }

  @override
  Widget build(BuildContext context) {
    if (widget.freeze) {
      return Directionality(
        textDirection: widget.textDirection,
        child: Align(
          alignment: widget.textDirection == TextDirection.rtl
              ? Alignment.centerRight
              : Alignment.centerLeft,
          child: Text(
            widget.text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: widget.style,
          ),
        ),
      );
    }
    final textScaler = MediaQuery.textScalerOf(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.maxWidth;
        final painter = TextPainter(
          text: TextSpan(text: widget.text, style: widget.style),
          maxLines: 1,
          textDirection: widget.textDirection,
          textScaler: textScaler,
        )..layout();
        final textWidth = painter.width;
        final overflow = maxWidth.isFinite ? textWidth - maxWidth : 0.0;
        painter.dispose();

        final cycleWidth = textWidth + _gap;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _ensureLoop(overflow, cycleWidth);
        });

        if (overflow <= 2.0) {
          return Directionality(
            textDirection: widget.textDirection,
            child: Align(
              alignment: widget.textDirection == TextDirection.rtl
                  ? Alignment.centerRight
                  : Alignment.centerLeft,
              child: Text(
                widget.text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: widget.style,
              ),
            ),
          );
        }

        final textWidget = Text(
          widget.text,
          maxLines: 1,
          softWrap: false,
          overflow: TextOverflow.visible,
          textDirection: widget.textDirection,
          style: widget.style,
        );

        return ClipRect(
          child: SingleChildScrollView(
            controller: _scroll,
            scrollDirection: Axis.horizontal,
            physics: const NeverScrollableScrollPhysics(),
            reverse: widget.textDirection == TextDirection.rtl,
            child: Directionality(
              textDirection: widget.textDirection,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  textWidget,
                  const SizedBox(width: _gap),
                  textWidget,
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
