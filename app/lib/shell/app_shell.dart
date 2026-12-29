import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../backend.dart';
import '../paths.dart';
import '../routes/page_transitions.dart';
import '../screens/home_screen.dart';
import '../screens/library_screen.dart';
import '../player/artwork_rect_tracker.dart';
import '../player/mini_player_screen.dart';
import '../player/now_playing_screen.dart';
import '../player/player_morph_host.dart';
import '../player/player_sheet_controller.dart';
import '../screens/search_screen.dart';
import '../screens/settings_screen.dart';
import '../services/app_log.dart';
import '../services/artwork_palette.dart';
import '../services/downloads_manager.dart';
import '../services/listening_rewind.dart';
import '../services/player_controller.dart';

/// Root scaffold with bottom navigation, smooth tab fades & persistent mini player.
class AppShell extends StatefulWidget {
  final BackendClient backend;

  const AppShell({super.key, required this.backend});

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell>
    with WidgetsBindingObserver, TickerProviderStateMixin {
  static const double _miniHeight = 68.0;

  int _index = 0;
  final ValueNotifier<int> _libraryTab = ValueNotifier<int>(0);
  late final List<Widget> _pages;
  late final AnimationController _tabFade = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
    value: 1.0,
  );
  late final PlayerSheetController _sheetController = PlayerSheetController(
    vsync: this,
  );
  final ArtworkRectTracker _rectTracker = ArtworkRectTracker();
  final ValueNotifier<double> _miniDx = ValueNotifier<double>(0.0);
  final ValueNotifier<double> _fullDx = ValueNotifier<double>(0.0);
  late final AppBackSwipe _backSwipe = AppBackSwipe(
    () => [Navigator.maybeOf(context)],
  );
  ArtworkPalette _palette = ArtworkPalette.fallback;
  String _paletteUrl = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addObserver(_backSwipe);
    PlayerController.instance.attach(widget.backend);
    unawaited(DownloadsManager.instance.attach(widget.backend));
    PlayerController.instance.addListener(_onPlayerChanged);
    _syncPalette(PlayerController.instance.current?.images ?? '',
        notify: false);
    _pages = <Widget>[
      HomeScreen(backend: widget.backend),
      LibraryScreen(
        backend: widget.backend,
        tabIndex: _libraryTab,
        onOpenSearch: () => _selectTab(2),
      ),
      SearchScreen(
        backend: widget.backend,
        onOpenSettings: () => _selectTab(3),
      ),
      SettingsScreen(backend: widget.backend),
    ];
    AppLog.instance.info('app', 'UI ready');
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(
        requestNotificationPermission().then((status) {
          AppLog.instance.info(
            'app',
            'startup notification permission: granted=${status.granted} '
                'enabled=${status.enabled}',
          );
        }),
      );
    });
  }

  @override
  void dispose() {
    PlayerController.instance.removeListener(_onPlayerChanged);
    WidgetsBinding.instance.removeObserver(_backSwipe);
    WidgetsBinding.instance.removeObserver(this);
    _miniDx.dispose();
    _fullDx.dispose();
    _rectTracker.dispose();
    _sheetController.dispose();
    _libraryTab.dispose();
    _tabFade.dispose();
    super.dispose();
  }

  void _onPlayerChanged() {
    final player = PlayerController.instance;
    if (player.current == null) {
      if (_sheetController.value > 0) _sheetController.jumpTo(0.0);
      if (_sheetController.miniDismissProgress.value > 0) {
        _sheetController.miniDismissProgress.value = 0.0;
      }
    } else if (_sheetController.miniDismissProgress.value > 0.5 &&
        (player.playing || player.loading)) {
      _sheetController.miniDismissProgress.value = 0.0;
    }
    final url = player.current?.images ?? '';
    if (url != _paletteUrl) _syncPalette(url);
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

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    AppLog.instance.info('app', 'lifecycle: ${state.name}');
    if (state != AppLifecycleState.resumed) {
      unawaited(listeningRecorder.flush());
    }
  }

  void _selectTab(int next) {
    if (next == _index) return;
    setState(() => _index = next);
    _tabFade.forward(from: 0.72);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final double topInset = MediaQuery.viewPaddingOf(context).top;
    final double bottomInset = MediaQuery.viewPaddingOf(context).bottom;
    // Match the collapsed header height from the top screen edge (topInset + 56),
    // while keeping at least 56 dp of content height above the system nav bar.
    final double headerCollapsedHeight = topInset + 56.0;
    final double navBarHeight = (headerCollapsedHeight - bottomInset)
        .clamp(56.0, headerCollapsedHeight)
        .toDouble();
    final double navTotalHeight = navBarHeight + bottomInset;

    final mesh = _palette.resolvedMesh;
    final miniSurface = scheme.surfaceContainerHigh;
    final gradTop = Color.lerp(mesh[0], Colors.black, 0.14)!;
    final gradMid = Color.lerp(_palette.dominant, Colors.black, 0.24)!;
    final gradBottom = Color.lerp(_palette.secondary, Colors.black, 0.36)!;

    final navRow = Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: SizedBox(
        height: navBarHeight,
        child: Row(
          children: [
            _NavItem(
              icon: Icons.home_outlined,
              selectedIcon: Icons.home_rounded,
              label: 'Home',
              selected: _index == 0,
              onTap: () => _selectTab(0),
            ),
            _NavItem(
              icon: Icons.library_music_outlined,
              selectedIcon: Icons.library_music_rounded,
              label: 'Library',
              selected: _index == 1,
              onTap: () => _selectTab(1),
            ),
            _NavItem(
              icon: Icons.search_rounded,
              selectedIcon: Icons.search_rounded,
              label: 'Search',
              selected: _index == 2,
              isSearchFlip: true,
              onTap: () => _selectTab(2),
            ),
            _NavItem(
              icon: Icons.settings_outlined,
              selectedIcon: Icons.settings_rounded,
              label: 'Settings',
              selected: _index == 3,
              onTap: () => _selectTab(3),
            ),
          ],
        ),
      ),
    );

    // Fade tint, blur sigma, and icons separately as Now Playing opens
    // ([0.0, 0.22]) so the nav bar dissolves totally transparent without
    // wrapping BackdropFilter in an Opacity saveLayer.
    final navBar = AnimatedBuilder(
      animation: _sheetController.animation,
      child: navRow,
      builder: (context, itemsChild) {
        final t = _sheetController.animation.value;
        final navFade = Curves.easeOut.transform(
          PlayerSheetController.intervalOf(t, 0.0, 0.22),
        );
        final navAlpha = 1.0 - navFade;
        final navSigma = 18.0 * navAlpha;
        return Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned.fill(
              child: ClipRRect(
                borderRadius:
                    const BorderRadius.vertical(top: Radius.circular(24)),
                child: navSigma > 0.5
                    ? BackdropFilter.grouped(
                        filter: ui.ImageFilter.blur(
                          sigmaX: navSigma,
                          sigmaY: navSigma,
                        ),
                        child: ColoredBox(
                          color: scheme.surfaceContainerHigh
                              .withValues(alpha: 0.55 * navAlpha),
                        ),
                      )
                    : const SizedBox.expand(),
              ),
            ),
            navAlpha >= 0.999
                ? itemsChild!
                : Opacity(opacity: navAlpha, child: itemsChild),
          ],
        );
      },
    );

    // Only PopScope listens to the coarse open/closed boolean so dragging the
    // morphing sheet does NOT rebuild the 4 app tabs on every frame.
    return ValueListenableBuilder<bool>(
      valueListenable: _sheetController.isOpenNotifier,
      builder: (context, sheetOpen, child) {
        return PopScope(
          canPop: _index == 0 && !sheetOpen,
          onPopInvokedWithResult: (didPop, result) {
            if (didPop) return;
            if (_sheetController.handleBack()) return;
            _selectTab(0);
          },
          child: child!,
        );
      },
      child: Scaffold(
        extendBody: true,
        // Share a single backdrop snapshot across navBar + mini player pill so
        // Impeller runs half as many blur readbacks during vertical drags.
        body: BackdropGroup(
          child: Stack(
            fit: StackFit.expand,
            children: [
              SafeArea(
                top: false,
                bottom: false,
                child: FadeTransition(
                  opacity: CurvedAnimation(
                    parent: _tabFade,
                    curve: Curves.easeOutCubic,
                  ),
                  child: IndexedStack(index: _index, children: _pages),
                ),
              ),
              Positioned.fill(
                child: ListenableBuilder(
                  listenable: PlayerController.instance,
                  builder: (context, _) {
                    final player = PlayerController.instance;
                    final track = player.current;
                    if (track == null) {
                      return Align(
                        alignment: Alignment.bottomCenter,
                        child: navBar,
                      );
                    }
                    return PlayerMorphHost(
                      controller: _sheetController,
                      rectTracker: _rectTracker,
                      bottomNavigationBar: navBar,
                      miniHeight: _miniHeight,
                      navBarHeight: navTotalHeight,
                      collapsedBottomGap: 6.0,
                      collapsedHorizontalMargin: 10.0,
                      miniSurfaceColor: miniSurface,
                      miniSurfaceOpacity: 0.55,
                      miniBlurSigma: 18.0,
                      gradientTopColor: gradTop,
                      gradientMidColor: gradMid,
                      gradientBottomColor: gradBottom,
                      sharedArtworkOpacity:
                          _sheetController.sharedArtworkOpacity,
                      miniDismissProgress: _sheetController.miniDismissProgress,
                      onMiniDismissed: player.stop,
                      miniHorizontalOffset: _miniDx,
                      fullHorizontalOffset: _fullDx,
                      sharedArtwork: SharedMorphArtwork(
                        artworkUrl: track.images,
                        playing: player.playing && !player.loading,
                        progress: _sheetController.animation,
                      ),
                      miniPlayer: MiniPlayerScreen(
                        progress: _sheetController.animation,
                        artworkSlotKey: _rectTracker.miniArtworkKey,
                        onExpand: _sheetController.expand,
                        onSkipNext: player.next,
                        onSkipPrevious: player.previous,
                        track: track,
                        playing: player.playing,
                        loading: player.loading,
                        error: player.error,
                        onTogglePlay: player.toggle,
                        onRetry: player.retryCurrent,
                        miniHeight: _miniHeight,
                        horizontalOffset: _miniDx,
                      ),
                      nowPlaying: NowPlayingScreen(
                        progress: _sheetController.animation,
                        artworkSlotKey: _rectTracker.fullArtworkKey,
                        onCollapse: _sheetController.collapse,
                        sheetController: _sheetController,
                        track: track,
                        playerController: player,
                        onArtworkSlotChanged: _rectTracker.scheduleMeasure,
                        horizontalOffset: _fullDx,
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _NavItem extends StatefulWidget {
  final IconData icon;
  final IconData selectedIcon;
  final String label;
  final bool selected;
  final bool isSearchFlip;
  final VoidCallback onTap;

  const _NavItem({
    required this.icon,
    required this.selectedIcon,
    required this.label,
    required this.selected,
    this.isSearchFlip = false,
    required this.onTap,
  });

  @override
  State<_NavItem> createState() => _NavItemState();
}

class _NavItemState extends State<_NavItem> with SingleTickerProviderStateMixin {
  late final AnimationController _selectCtrl = AnimationController(
    vsync: this,
    duration: Duration(milliseconds: widget.isSearchFlip ? 340 : 280),
    reverseDuration: Duration(milliseconds: widget.isSearchFlip ? 320 : 240),
    value: widget.selected ? 1.0 : 0.0,
  );
  late final CurvedAnimation _selectAnim = CurvedAnimation(
    parent: _selectCtrl,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeInOutCubic,
  );
  late final CurvedAnimation _flipAnim = CurvedAnimation(
    parent: _selectCtrl,
    curve: Curves.easeInOutCubic,
    reverseCurve: Curves.easeInOutCubic,
  );

  @override
  void didUpdateWidget(covariant _NavItem oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selected != oldWidget.selected) {
      if (widget.selected) {
        _selectCtrl.forward();
      } else {
        _selectCtrl.reverse();
      }
    }
  }

  @override
  void dispose() {
    _selectAnim.dispose();
    _flipAnim.dispose();
    _selectCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final activeColor = scheme.primary;
    final inactiveColor = scheme.onSurfaceVariant;

    return Expanded(
      child: Semantics(
        selected: widget.selected,
        button: true,
        label: widget.label,
        excludeSemantics: true,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: AnimatedBuilder(
            animation: _selectAnim,
            builder: (context, _) {
              final t = _selectAnim.value;
              final iconColor = Color.lerp(inactiveColor, activeColor, t)!;
              final iconScale = 1.0 + (t * 0.04);

              return Center(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      width: 28,
                      height: 28,
                      child: Transform.scale(
                        scale: iconScale,
                        child: widget.isSearchFlip
                            ? Center(
                                child: CustomPaint(
                                  size: const Size.square(24),
                                  painter: _SearchFlipIconPainter(
                                    progress: _flipAnim.value,
                                    color: iconColor,
                                    strokeWidth: 2.0 + 0.55 * t,
                                  ),
                                ),
                              )
                            : Stack(
                                alignment: Alignment.center,
                                children: [
                                  if (t < 1.0)
                                    Opacity(
                                      opacity: (1.0 - t).clamp(0.0, 1.0),
                                      child: Icon(
                                        widget.icon,
                                        size: 24,
                                        color: iconColor,
                                      ),
                                    ),
                                  if (t > 0.0)
                                    Opacity(
                                      opacity: t.clamp(0.0, 1.0),
                                      child: Icon(
                                        widget.selectedIcon,
                                        size: 24,
                                        color: iconColor,
                                      ),
                                    ),
                                ],
                              ),
                      ),
                    ),
                    ClipRect(
                      child: Align(
                        alignment: Alignment.topCenter,
                        heightFactor: t.clamp(0.0, 1.0),
                        child: Opacity(
                          opacity: t.clamp(0.0, 1.0),
                          child: Transform.translate(
                            offset: Offset(0, (1.0 - t) * 4.0),
                            child: Padding(
                              padding: const EdgeInsets.only(top: 3),
                              child: Text(
                                widget.label,
                                maxLines: 1,
                                overflow: TextOverflow.fade,
                                softWrap: false,
                                textScaler: MediaQuery.textScalerOf(
                                  context,
                                ).clamp(maxScaleFactor: 1.2),
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  color: activeColor,
                                  height: 1.15,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

/// Play Store-style Search nav icon: flips 180° around its own 45° handle
/// diagonal axis whenever entering or leaving the Search tab, keeping stroke
/// thickness razor-uniform through the edge-on midpoint.
class _SearchFlipIconPainter extends CustomPainter {
  const _SearchFlipIconPainter({
    required this.progress,
    required this.color,
    required this.strokeWidth,
  });

  final double progress;
  final Color color;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true;

    final center = Offset(size.width / 2, size.height / 2);
    const lensRadius = 6.2;
    const lensY = -2.1;
    const handleStartY = lensY + lensRadius;
    const handleEndY = 9.4;

    canvas.save();
    canvas.translate(center.dx, center.dy);
    // Align handle diagonal (top-left -> bottom-right) along local +Y.
    canvas.rotate(-math.pi / 4);

    final widthFactor = math.cos(math.pi * progress.clamp(0.0, 1.0)).abs();
    final rx = lensRadius * widthFactor;
    if (rx < 0.12) {
      canvas.drawLine(
        const Offset(0, lensY - lensRadius),
        const Offset(0, handleStartY),
        paint,
      );
    } else {
      canvas.drawOval(
        Rect.fromCenter(
          center: const Offset(0, lensY),
          width: rx * 2,
          height: lensRadius * 2,
        ),
        paint,
      );
    }

    canvas.drawLine(
      const Offset(0, handleStartY),
      const Offset(0, handleEndY),
      paint,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_SearchFlipIconPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.color != color ||
      oldDelegate.strokeWidth != strokeWidth;
}
