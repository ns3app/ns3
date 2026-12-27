import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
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
import '../widgets/glow_button.dart';
import '../widgets/live_lyrics_view.dart';
import '../widgets/playing_bars.dart';
import '../widgets/song_details_sheet.dart';
import '../widgets/track_menu.dart';
import 'player_sheet_controller.dart';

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
    fontFamily: urdu ? 'Noto Sans Arabic' : null,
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
  final bool playing;
  final Animation<double> progress;

  const SharedMorphArtwork({
    super.key,
    required this.artworkUrl,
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
  late final Animation<double> _playScaleAnim = CurvedAnimation(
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
    _playScaleCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final art = _HighResArt(url: widget.artworkUrl);
    return AnimatedBuilder(
      animation: Listenable.merge([widget.progress, _playScaleAnim]),
      child: art,
      builder: (context, child) {
        final t = widget.progress.value;
        final target = ui.lerpDouble(0.84, 1.0, _playScaleAnim.value)!;
        final scale = ui.lerpDouble(1.0, target, t)!;
        return scale == 1.0
            ? child!
            : Transform.scale(scale: scale, child: child);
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
  bool _lyricsFullscreen = false;
  double _volume = 0.72;
  ArtworkPalette _palette = ArtworkPalette.fallback;
  String _paletteUrl = '';
  bool _backdropAnimate = false;

  // Keeps the bottom Lyrics / Audio Output / Queue glow states alive across
  // Artwork <-> Lyrics <-> Queue layout switches so tap glows finish smoothly.
  final GlobalKey _bottomIconsKey = GlobalKey(debugLabel: 'npBottomIcons');

  late final AnimationController _artModeFadeCtrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 200),
    value: 1.0,
  );

  @override
  void initState() {
    super.initState();
    _artModeFadeCtrl.addListener(_syncSharedArtOpacity);
    widget.sheetController.setInnerBackHandler(_handleBack);
    widget.sheetController.isExpandedNotifier.addListener(_syncBackdropAnimate);
    widget.playerController.addListener(_syncBackdropAnimate);
    widget.progress.addListener(_onProgressChanged);
    _syncPalette(widget.track.images, notify: false);
    _syncSharedArtOpacity();
    _syncBackdropAnimate();
    unawaited(_loadVolume());
  }

  @override
  void didUpdateWidget(NowPlayingScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.sheetController != widget.sheetController) {
      oldWidget.sheetController.setInnerBackHandler(null);
      oldWidget.sheetController.isExpandedNotifier.removeListener(
        _syncBackdropAnimate,
      );
      widget.sheetController.setInnerBackHandler(_handleBack);
      widget.sheetController.isExpandedNotifier.addListener(
        _syncBackdropAnimate,
      );
      _syncSharedArtOpacity();
    }
    if (oldWidget.progress != widget.progress) {
      oldWidget.progress.removeListener(_onProgressChanged);
      widget.progress.addListener(_onProgressChanged);
    }
    if (oldWidget.track.images != widget.track.images) {
      _syncPalette(widget.track.images);
    }
    if (oldWidget.playerController != widget.playerController) {
      oldWidget.playerController.removeListener(_syncBackdropAnimate);
      widget.playerController.addListener(_syncBackdropAnimate);
      _syncBackdropAnimate();
    }
  }

  @override
  void dispose() {
    widget.progress.removeListener(_onProgressChanged);
    widget.playerController.removeListener(_syncBackdropAnimate);
    widget.sheetController.isExpandedNotifier.removeListener(
      _syncBackdropAnimate,
    );
    widget.sheetController.setInnerBackHandler(null);
    _artModeFadeCtrl.removeListener(_syncSharedArtOpacity);
    _artModeFadeCtrl.dispose();
    super.dispose();
  }

  void _syncSharedArtOpacity() {
    widget.sheetController.sharedArtworkOpacity.value = _artModeFadeCtrl.value;
  }

  void _syncBackdropAnimate() {
    final active = widget.sheetController.isExpandedNotifier.value &&
        widget.playerController.playing &&
        !widget.playerController.loading;
    if (active != _backdropAnimate && mounted) {
      setState(() => _backdropAnimate = active);
    }
  }

  void _onProgressChanged() {
    if (widget.progress.value <= 0.01 &&
        (_mode != _PlayerMode.artwork || _lyricsFullscreen)) {
      _mode = _PlayerMode.artwork;
      _lyricsFullscreen = false;
      _artModeFadeCtrl.value = 1.0;
      if (mounted) {
        setState(() {});
        widget.onArtworkSlotChanged?.call();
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
    if (next == _PlayerMode.artwork) {
      _artModeFadeCtrl.forward();
    } else {
      _artModeFadeCtrl.reverse();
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
    if (url.isEmpty) return;
    ArtworkPaletteExtractor.instance.extract(url).then((extracted) {
      if (!mounted || _paletteUrl != url) return;
      if (!extracted.sameAs(_palette)) {
        setState(() => _palette = extracted);
      }
    });
  }

  Future<void> _loadVolume() async {
    final vol = await getMediaVolume();
    if (!mounted || vol == null) return;
    setState(() => _volume = vol.clamp(0.0, 1.0));
  }

  Future<void> _setVolume(double value) async {
    final safe = value.clamp(0.0, 1.0);
    setState(() => _volume = safe);
    final applied = await setMediaVolume(safe);
    if (applied == null) {
      await widget.playerController.player.setVolume(safe);
    }
  }

  void _handleOverscrollDelta(double delta, double travelDistance) {
    widget.sheetController.handleDragUpdate(delta, travelDistance);
  }

  void _handleOverscrollEnd(double velocity) {
    widget.sheetController.handleDragEnd(velocity);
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
        // Keep _AppleMeshBackdrop permanently mounted (zero mid-drag state or
        // ticker allocation spike); painter early-exits when bgAlpha <= 0.005.
        AnimatedBuilder(
          animation: widget.progress,
          builder: (context, _) {
            final bgAlpha = PlayerSheetController.intervalOf(
              widget.progress.value,
              0.18,
              0.82,
            );
            return _AppleMeshBackdrop(
              artworkUrl: track.images,
              palette: _palette,
              darken: compact || _lyricsFullscreen,
              animate: _backdropAnimate,
              opacity: bgAlpha,
            );
          },
        ),

        // Controls fade in smoothly [0.42, 0.90] with a subtle 12dp -> 0dp lift
        // (well clear of the Mini Player, which finishes fading out by t = 0.16).
        AnimatedBuilder(
          animation: widget.progress,
          child: content,
          builder: (context, child) {
            final t = widget.progress.value;
            final ctrlT = PlayerSheetController.intervalOf(t, 0.42, 0.90);
            final slideY = ui.lerpDouble(12.0, 0.0, ctrlT)!;
            final shifted = slideY == 0.0
                ? child!
                : Transform.translate(offset: Offset(0, slideY), child: child);
            return IgnorePointer(
              ignoring: t < 0.72,
              child: ctrlT >= 0.999
                  ? shifted
                  : Opacity(opacity: ctrlT, child: shifted),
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
    if (compact) {
      return Column(
        children: [
          const SizedBox(height: 12),
          Expanded(
            child: Column(
              key: ValueKey('np-compact-${_mode.name}'),
              children: [
                Padding(
                  padding: EdgeInsets.fromLTRB(hPad, 2, hPad, 10),
                  child: _buildMiniHeader(context, track, controller),
                ),
                Expanded(
                  child: _mode == _PlayerMode.lyrics
                      ? Padding(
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
                            onOverscrollDragUpdate: (dy) =>
                                _handleOverscrollDelta(dy, travelDistance),
                            onOverscrollDragEnd: _handleOverscrollEnd,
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
                          onOverscrollDragUpdate: (dy) =>
                              _handleOverscrollDelta(dy, travelDistance),
                          onOverscrollDragEnd: _handleOverscrollEnd,
                        ),
                ),
              ],
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(hPad, 4, hPad, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (controller.error != null)
                  Padding(
                    key: const ValueKey('np-error-slot'),
                    padding: const EdgeInsets.only(bottom: 10),
                    child: _buildErrorStrip(controller),
                  ),
                _AppleScrubber(
                  key: const ValueKey('np-scrubber'),
                  controller: controller,
                ),
                const SizedBox(height: 10),
                KeyedSubtree(
                  key: const ValueKey('np-transport'),
                  child: _buildTransportRow(controller, compact: true),
                ),
                const SizedBox(height: 12),
                KeyedSubtree(
                  key: _bottomIconsKey,
                  child: _buildBottomIcons(context),
                ),
              ],
            ),
          ),
        ],
      );
    }

    // Balanced proportional rhythm for Artwork mode so extra vertical space on
    // tall 20:9 displays spreads evenly instead of pooling above the cover art.
    return LayoutBuilder(
      builder: (context, constraints) {
        final availW = math.max(1.0, constraints.maxWidth - hPad * 2);
        final availH = math.max(1.0, constraints.maxHeight);
        final errorReserve = controller.error != null ? 54.0 : 0.0;
        final textScale = MediaQuery.textScalerOf(
          context,
        ).scale(1.0).clamp(1.0, 1.35);
        final fixedControlsH = 266.0 + errorReserve + (textScale - 1.0) * 32.0;
        final maxArtH = math.max(140.0, availH - fixedControlsH);
        final artSide = math
            .min(availW, maxArtH)
            .clamp(math.min(140.0, maxArtH), 420.0)
            .toDouble();

        return Column(
          children: [
            const Spacer(flex: 10),
            _buildArtworkSlotStage(hPad, artSide, controller),
            const Spacer(flex: 16),
            Padding(
              key: const ValueKey('np-title-slot'),
              padding: EdgeInsets.symmetric(horizontal: hPad),
              child: _buildTrackInfoRow(context, track, controller),
            ),
            if (controller.error != null)
              Padding(
                key: const ValueKey('np-error-slot'),
                padding: EdgeInsets.fromLTRB(hPad, 10, hPad, 0),
                child: _buildErrorStrip(controller),
              ),
            const Spacer(flex: 10),
            Padding(
              key: const ValueKey('np-scrubber'),
              padding: EdgeInsets.symmetric(horizontal: hPad),
              child: _AppleScrubber(controller: controller),
            ),
            const Spacer(flex: 16),
            Padding(
              key: const ValueKey('np-transport'),
              padding: EdgeInsets.symmetric(horizontal: hPad),
              child: _buildTransportRow(controller, compact: false),
            ),
            const Spacer(flex: 15),
            Padding(
              padding: EdgeInsets.symmetric(horizontal: hPad),
              child: KeyedSubtree(
                key: _bottomIconsKey,
                child: _buildBottomIcons(context),
              ),
            ),
            const Spacer(flex: 6),
          ],
        );
      },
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
                controller.next();
              } else if (dx > 60 || v > 420) {
                HapticFeedback.lightImpact();
                controller.previous();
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
              isFullyExpanded: widget.sheetController.isExpandedNotifier,
              onOverscrollDragUpdate: (dy) =>
                  _handleOverscrollDelta(dy, travelDistance),
              onOverscrollDragEnd: _handleOverscrollEnd,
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
                          onOverscrollDragUpdate: (dy) =>
                              _handleOverscrollDelta(dy, travelDistance),
                          onOverscrollDragEnd: _handleOverscrollEnd,
                        )
                      : LiveLyricsView(
                          track: track,
                          palette: _palette,
                          fullscreen: false,
                          isFullyExpanded:
                              widget.sheetController.isExpandedNotifier,
                          onOverscrollDragUpdate: (dy) =>
                              _handleOverscrollDelta(dy, travelDistance),
                          onOverscrollDragEnd: _handleOverscrollEnd,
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
          CoverArt(
            url: track.images,
            size: 48,
            radius: 8,
            elevated: true,
            fallback: Icons.music_note_rounded,
          ),
          const SizedBox(width: 12),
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
                    size: 16,
                    weight: FontWeight.w700,
                    color: _kWhite,
                    letterSpacing: -0.2,
                  ),
                ),
                const SizedBox(height: 1),
                _MarqueeText(
                  text: artist,
                  textDirection:
                      artistRtl ? TextDirection.rtl : TextDirection.ltr,
                  style: _amStyle(
                    text: artist,
                    size: 14,
                    weight: FontWeight.w400,
                    color: _kWhite.withValues(alpha: 0.65),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          _buildFavoriteCircle(track),
        ],
      ),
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
  }) {
    final sideSize = compact ? 38.0 : 50.0;
    final playSize = compact ? 50.0 : 64.0;
    final boxH = compact ? 58.0 : 72.0;
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: [
        _BareGlyphButton(
          tooltip: 'Previous',
          icon: Icons.fast_rewind_rounded,
          iconSize: sideSize,
          hitSize: boxH,
          onPressed: controller.previous,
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
          onPressed: controller.next,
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
            label: 'Retry',
            color: _kWhite,
            glowColor: _kWhite,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            onPressed: controller.retryCurrent,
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
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: _kSheetBg,
      isScrollControlled: true,
      builder: (sheetCtx) => SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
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
                  ),
                  downloadActionLabel(
                    DownloadsManager.instance.entryForTrack(track),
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
    showModalBottomSheet<void>(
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
                'Audio Output',
                style: TextStyle(
                  color: _kWhite,
                  fontSize: 19,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 16),
              _AppleVolumeRow(volume: _volume, onChanged: _setVolume),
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
                  style: TextStyle(color: _kWhite, fontWeight: FontWeight.w600),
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
    );
  }

  void _showSpeedSheet(BuildContext context) {
    final controller = widget.playerController;
    const speeds = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0];
    showModalBottomSheet<void>(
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
    showModalBottomSheet<void>(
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
  final ValueChanged<double>? onOverscrollDragUpdate;
  final ValueChanged<double>? onOverscrollDragEnd;

  const _InlinePlayingNext({
    super.key,
    required this.controller,
    required this.palette,
    required this.horizontalPadding,
    this.isFullyExpanded,
    this.onOverscrollDragUpdate,
    this.onOverscrollDragEnd,
  });

  @override
  State<_InlinePlayingNext> createState() => _InlinePlayingNextState();
}

class _InlinePlayingNextState extends State<_InlinePlayingNext> {
  final ScrollController _scroll = ScrollController();
  final VelocityTracker _tracker =
      VelocityTracker.withKind(PointerDeviceKind.touch);
  bool _handingOffPullDown = false;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _onPointerDown(PointerDownEvent e) {
    _handingOffPullDown = false;
    _tracker.addPosition(e.timeStamp, e.position);
  }

  void _onPointerMove(PointerMoveEvent e) {
    final onUpdate = widget.onOverscrollDragUpdate;
    if (onUpdate == null) return;
    final expanded = widget.isFullyExpanded?.value ?? true;
    final atTop = _scroll.hasClients && _scroll.offset <= 0.5;
    if ((!_handingOffPullDown && expanded && atTop && e.delta.dy > 0) ||
        (_handingOffPullDown && e.delta.dy != 0)) {
      _handingOffPullDown = true;
      if (_scroll.hasClients && _scroll.offset < 0.0) _scroll.jumpTo(0.0);
      _tracker.addPosition(e.timeStamp, e.position);
      onUpdate(e.delta.dy);
    }
  }

  void _onPointerEnd(PointerEvent e) {
    if (!_handingOffPullDown) return;
    _handingOffPullDown = false;
    widget.onOverscrollDragEnd?.call(_tracker.getVelocity().pixelsPerSecond.dy);
  }

  @override
  Widget build(BuildContext context) {
    final messenger = ScaffoldMessenger.of(context);
    final controller = widget.controller;
    final queue = controller.queue;
    final activeIndex = controller.currentIndex;
    final radioStart = controller.radioStartIndex;
    final hPad = widget.horizontalPadding;

    Widget buildList(bool canScroll) {
      return ReorderableListView.builder(
        scrollController: _scroll,
        physics: canScroll
            ? const BouncingScrollPhysics(
                parent: AlwaysScrollableScrollPhysics(),
              )
            : const NeverScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(
          math.max(8.0, hPad - 12),
          0,
          math.max(8.0, hPad - 12),
          12,
        ),
        itemCount: queue.length,
        onReorderItem: (oldIndex, newIndex) {
          final adjusted = newIndex > oldIndex ? newIndex + 1 : newIndex;
          controller.moveQueueItem(oldIndex, adjusted);
        },
        buildDefaultDragHandles: false,
        proxyDecorator: (child, index, anim) => Material(
          color: _kSheetBg.withValues(alpha: 0.85),
          borderRadius: BorderRadius.circular(12),
          child: child,
        ),
        itemBuilder: (context, index) {
          final track = queue[index];
          var occ = 0;
          for (var i = 0; i < index; i++) {
            if (queue[i].id == track.id) occ++;
          }
          final stableId = '${track.id}#$occ';
          final active = index == activeIndex;
          final showAutoplayHeader = radioStart >= 0 && index == radioStart;
          final artist =
              track.artists.isEmpty ? 'Unknown artist' : track.artists;

          return Column(
            key: ValueKey('np-q-$stableId'),
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (showAutoplayHeader)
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
              Dismissible(
                key: ValueKey('np-d-$stableId'),
                direction: DismissDirection.endToStart,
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
                  final removedIndex = index;
                  final removed = controller.removeAt(removedIndex);
                  if (removed == null) return;
                  messenger
                    ..clearSnackBars()
                    ..showSnackBar(
                      SnackBar(
                        content: Text('Removed "${removed.name}"'),
                        action: SnackBarAction(
                          label: 'Undo',
                          onPressed: () =>
                              controller.insertTrack(removedIndex, removed),
                        ),
                      ),
                    );
                },
                child: ListTile(
                  dense: true,
                  contentPadding: const EdgeInsets.only(left: 10, right: 2),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                  tileColor: active ? _kWhite.withValues(alpha: 0.12) : null,
                  leading: CoverArt(url: track.images, size: 46, radius: 7),
                  title: Directionality(
                    textDirection: _isRtl(track.name)
                        ? TextDirection.rtl
                        : TextDirection.ltr,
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
                          padding: const EdgeInsets.only(right: 6),
                          child: PlayingBars(
                            playing: controller.playing,
                            size: 14,
                            color: _kWhite,
                          ),
                        ),
                      ReorderableDragStartListener(
                        index: index,
                        child: Padding(
                          padding: const EdgeInsets.all(10),
                          child: Icon(
                            Icons.drag_handle_rounded,
                            size: 20,
                            color: _kWhite.withValues(alpha: 0.48),
                          ),
                        ),
                      ),
                    ],
                  ),
                  onTap: () => controller.jumpToQueueIndex(index),
                ),
              ),
            ],
          );
        },
      );
    }

    return Column(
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
              : Listener(
                  onPointerDown: _onPointerDown,
                  onPointerMove: _onPointerMove,
                  onPointerUp: _onPointerEnd,
                  onPointerCancel: _onPointerEnd,
                  child: widget.isFullyExpanded == null
                      ? buildList(true)
                      : ValueListenableBuilder<bool>(
                          valueListenable: widget.isFullyExpanded!,
                          builder: (_, expanded, __) => buildList(expanded),
                        ),
                ),
        ),
      ],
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

/* ========================================================================== */
/* Flowing Mesh Backdrop (GPU-isolated layers)                                */
/* ========================================================================== */

class _AppleMeshBackdrop extends StatefulWidget {
  final String artworkUrl;
  final ArtworkPalette palette;
  final bool darken;
  final bool animate;
  final double opacity;

  const _AppleMeshBackdrop({
    required this.artworkUrl,
    required this.palette,
    required this.darken,
    required this.animate,
    required this.opacity,
  });

  @override
  State<_AppleMeshBackdrop> createState() => _AppleMeshBackdropState();
}

class _AppleMeshBackdropState extends State<_AppleMeshBackdrop>
    with TickerProviderStateMixin {
  late final AnimationController _drift = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 26),
  );
  late final AnimationController _palCtrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
    value: 1.0,
  );
  ArtworkPalette _from = ArtworkPalette.fallback;
  ArtworkPalette _to = ArtworkPalette.fallback;

  @override
  void initState() {
    super.initState();
    _from = widget.palette;
    _to = widget.palette;
    if (widget.animate) _drift.repeat();
  }

  @override
  void didUpdateWidget(_AppleMeshBackdrop oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.palette.sameAs(_to)) {
      _from = ArtworkPalette.lerp(_from, _to, _palCtrl.value);
      _to = widget.palette;
      _palCtrl.forward(from: 0.0);
    }
    if (widget.animate && !_drift.isAnimating) {
      _drift.repeat();
    } else if (!widget.animate && _drift.isAnimating) {
      _drift.stop();
    }
  }

  @override
  void dispose() {
    _drift.dispose();
    _palCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final alpha = widget.opacity.clamp(0.0, 1.0);
    return Stack(
      fit: StackFit.expand,
      children: [
        // Pure GPU multi-lobe Apple Music mesh gradient blur (no ImageFiltered,
        // no nested RepaintBoundary, 120Hz Impeller-safe).
        AnimatedBuilder(
          animation: Listenable.merge([_drift, _palCtrl]),
          builder: (context, _) {
            final pal = ArtworkPalette.lerp(
              _from,
              _to,
              Curves.easeInOutCubic.transform(_palCtrl.value),
            );
            return CustomPaint(
              painter: _MeshOrbPainter(
                phase: _drift.value,
                palette: pal,
                opacity: alpha,
              ),
            );
          },
        ),
        if (alpha > 0.005)
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: widget.darken
                    ? [
                        Colors.black.withValues(alpha: 0.34 * alpha),
                        Colors.black.withValues(alpha: 0.44 * alpha),
                        Colors.black.withValues(alpha: 0.62 * alpha),
                      ]
                    : [
                        Colors.black.withValues(alpha: 0.06 * alpha),
                        Colors.black.withValues(alpha: 0.14 * alpha),
                        Colors.black.withValues(alpha: 0.44 * alpha),
                      ],
                stops: const [0.0, 0.52, 1.0],
              ),
            ),
          ),
      ],
    );
  }
}

/// Paints a lush, seamlessly looping Apple Music-style fluid mesh gradient
/// using 4 spatially sampled artwork quadrant lobes, a diagonal atmospheric
/// base, and 2 softly pulsing luminous accent blooms with cubic falloff.
class _MeshOrbPainter extends CustomPainter {
  final double phase;
  final ArtworkPalette palette;
  final double opacity;

  const _MeshOrbPainter({
    required this.phase,
    required this.palette,
    required this.opacity,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (opacity <= 0.005 || size.isEmpty) return;
    final w = size.width;
    final h = size.height;
    final maxSide = math.max(w, h);
    final a = phase * math.pi * 2.0;
    final mesh = palette.resolvedMesh;

    // 1. Deep seamless base gradient across the full viewport.
    final baseRect = Offset.zero & size;
    canvas.drawRect(
      baseRect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment(-0.4 + 0.5 * math.sin(a), -1.0),
          end: Alignment(0.4 - 0.5 * math.cos(a), 1.0),
          colors: [
            mesh[0].withValues(alpha: opacity),
            palette.dominant.withValues(alpha: 0.94 * opacity),
            palette.secondary.withValues(alpha: opacity),
          ],
          stops: const [0.0, 0.48, 1.0],
        ).createShader(baseRect),
    );

    void drawLobe(
      Offset center,
      double rx,
      double ry,
      Color color,
      double alpha,
    ) {
      final rect = Rect.fromCenter(
        center: center,
        width: rx * 2.0,
        height: ry * 2.0,
      );
      final effective = (alpha * opacity).clamp(0.0, 1.0);
      final paint = Paint()
        ..shader = RadialGradient(
          colors: [
            color.withValues(alpha: effective),
            color.withValues(alpha: effective * 0.44),
            color.withValues(alpha: 0.0),
          ],
          stops: const [0.0, 0.48, 1.0],
        ).createShader(rect);
      canvas.drawOval(rect, paint);
    }

    // 2. Four overlapping quadrant mesh lobes drifting in seamless Lissajous
    //    orbits (integer frequency ratios => zero loop jump). Slightly
    //    tighter radii preserve distinct liquid-marble color pockets.
    drawLobe(
      Offset(
        w * (0.16 + 0.24 * math.sin(a)),
        h * (0.16 + 0.16 * math.cos(a * 2.0)),
      ),
      maxSide * (0.68 + 0.08 * math.sin(a)),
      maxSide * (0.58 + 0.07 * math.cos(a)),
      mesh[0],
      0.86,
    );
    drawLobe(
      Offset(
        w * (0.88 + 0.20 * math.cos(a)),
        h * (0.28 + 0.20 * math.sin(a * 2.0)),
      ),
      maxSide * (0.66 + 0.08 * math.cos(a * 2.0)),
      maxSide * (0.60 + 0.07 * math.sin(a)),
      mesh[1],
      0.82,
    );
    drawLobe(
      Offset(
        w * (0.18 + 0.26 * math.cos(a + 1.4)),
        h * (0.78 + 0.14 * math.sin(a)),
      ),
      maxSide * (0.74 + 0.08 * math.sin(a * 2.0)),
      maxSide * (0.60 + 0.06 * math.cos(a)),
      mesh[2],
      0.88,
    );
    drawLobe(
      Offset(
        w * (0.84 + 0.22 * math.sin(a + 0.9)),
        h * (0.84 + 0.12 * math.cos(a)),
      ),
      maxSide * (0.68 + 0.08 * math.cos(a)),
      maxSide * (0.62 + 0.08 * math.sin(a * 2.0)),
      mesh[3],
      0.84,
    );

    // 3. Two softly breathing blooms kept luminance-balanced for text contrast.
    final bloomPulse = 0.5 + 0.5 * math.sin(a * 2.0);
    drawLobe(
      Offset(
        w * (0.52 + 0.28 * math.sin(a + 0.6)),
        h * (0.36 + 0.18 * math.cos(a)),
      ),
      maxSide * (0.50 + 0.08 * bloomPulse),
      maxSide * (0.44 + 0.09 * (1.0 - bloomPulse)),
      Color.lerp(palette.dominant, palette.accent, 0.34) ?? palette.accent,
      0.34 + 0.10 * bloomPulse,
    );
    drawLobe(
      Offset(
        w * (0.44 + 0.26 * math.cos(a * 2.0 + 0.8)),
        h * (0.62 + 0.18 * math.sin(a + 2.1)),
      ),
      maxSide * (0.48 + 0.07 * (1.0 - bloomPulse)),
      maxSide * (0.42 + 0.08 * bloomPulse),
      Color.lerp(palette.accent, palette.dominant, 0.35) ?? palette.accent,
      0.18 + 0.08 * (1.0 - bloomPulse),
    );
  }

  @override
  bool shouldRepaint(_MeshOrbPainter oldDelegate) =>
      oldDelegate.phase != phase ||
      oldDelegate.palette != palette ||
      oldDelegate.opacity != opacity;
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

    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 260),
      child: Stack(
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
      ),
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
  double _dragRatio = 0;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<PlaybackProgress>(
      valueListenable: widget.controller.progress,
      builder: (context, prog, _) {
        final durationMs = prog.duration.inMilliseconds;
        final activeRatio = _dragging ? _dragRatio : prog.ratio;
        final elapsed = _dragging
            ? Duration(milliseconds: (durationMs * _dragRatio).round())
            : prog.position;
        final remaining = durationMs > 0
            ? Duration(
                milliseconds: math.max(0, durationMs - elapsed.inMilliseconds),
              )
            : Duration.zero;
        final textColor = _dragging ? _kWhite : _kWhite.withValues(alpha: 0.56);

        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _CapsuleBar(
              ratio: activeRatio,
              active: _dragging,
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
                        _dragRatio = r;
                      });
                    },
              onScrubUpdate: durationMs <= 0
                  ? null
                  : (r) => setState(() => _dragRatio = r),
              onScrubEnd: durationMs <= 0
                  ? null
                  : (r) {
                      final target = Duration(
                        milliseconds: (durationMs * r).round(),
                      );
                      setState(() => _dragging = false);
                      unawaited(widget.controller.seek(target));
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
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                        child: Text(rightLabel),
                      ),
                    );
                  },
                ),
              ],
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
  final ValueChanged<double>? onTapSeek;
  final ValueChanged<double>? onScrubStart;
  final ValueChanged<double>? onScrubUpdate;
  final ValueChanged<double>? onScrubEnd;

  const _CapsuleBar({
    required this.ratio,
    required this.active,
    this.onTapSeek,
    this.onScrubStart,
    this.onScrubUpdate,
    this.onScrubEnd,
  });

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = math.max(1.0, constraints.maxWidth);
        double ratioFor(double dx) => (dx / width).clamp(0.0, 1.0);
        final height = active ? 13.0 : 7.0;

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
          child: SizedBox(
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
                          color: active
                              ? _kWhite
                              : _kWhite.withValues(alpha: 0.80),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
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

  const _MarqueeText({
    required this.text,
    required this.style,
    required this.textDirection,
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
        oldWidget.textDirection != widget.textDirection) {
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
