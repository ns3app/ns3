import 'dart:async';

import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../backend.dart';
import '../paths.dart';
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
  static const double _miniHeight = 60.0;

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
  ArtworkPalette _palette = ArtworkPalette.fallback;
  String _paletteUrl = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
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
      SearchScreen(backend: widget.backend),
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

    final navBar = Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned.fill(
          child: ClipRRect(
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
            child: BackdropFilter.grouped(
              filter: ui.ImageFilter.blur(sigmaX: 18, sigmaY: 18),
              child: ColoredBox(
                color: scheme.surfaceContainerHigh.withValues(alpha: 0.55),
              ),
            ),
          ),
        ),
        Padding(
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
        ),
      ],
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
  final VoidCallback onTap;

  const _NavItem({
    required this.icon,
    required this.selectedIcon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  State<_NavItem> createState() => _NavItemState();
}

class _NavItemState extends State<_NavItem> with TickerProviderStateMixin {
  late final AnimationController _selectCtrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 280),
    reverseDuration: const Duration(milliseconds: 240),
    value: widget.selected ? 1.0 : 0.0,
  );
  late final Animation<double> _selectAnim = CurvedAnimation(
    parent: _selectCtrl,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeInOutCubic,
  );

  late final AnimationController _glowCtrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 110),
    reverseDuration: const Duration(milliseconds: 420),
  );
  late final Animation<double> _glowAnim = CurvedAnimation(
    parent: _glowCtrl,
    curve: Curves.easeOut,
    reverseCurve: Curves.easeOutCubic,
  );

  bool _hovered = false;
  bool _pressed = false;
  bool _pulsing = false;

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
    _selectCtrl.dispose();
    _glowCtrl.dispose();
    super.dispose();
  }

  void _handleTapDown(TapDownDetails _) {
    _pressed = true;
    _glowCtrl.forward();
  }

  void _handleTapCancel() {
    _pressed = false;
    if (!_hovered && !_pulsing) {
      _glowCtrl.reverse();
    } else if (_hovered && !_pulsing) {
      _glowCtrl.animateTo(0.75, curve: Curves.easeOut);
    }
  }

  Future<void> _handleTap() async {
    _pressed = false;
    widget.onTap();
    // Ensure quick taps still bloom the glow smoothly before fading out.
    _pulsing = true;
    if (_glowCtrl.value < 1.0) {
      await _glowCtrl.forward();
    }
    if (!mounted) return;
    _pulsing = false;
    if (!_pressed) {
      if (_hovered) {
        _glowCtrl.animateTo(0.75, curve: Curves.easeOut);
      } else {
        _glowCtrl.reverse();
      }
    }
  }

  void _setHovered(bool value) {
    if (_hovered == value) return;
    _hovered = value;
    if (value) {
      if (!_pressed && !_pulsing) {
        _glowCtrl.animateTo(0.75, curve: Curves.easeOut);
      }
    } else if (!_pressed && !_pulsing) {
      _glowCtrl.reverse();
    }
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
        child: MouseRegion(
          onEnter: (_) => _setHovered(true),
          onExit: (_) => _setHovered(false),
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: _handleTapDown,
            onTapCancel: _handleTapCancel,
            onTap: _handleTap,
            child: AnimatedBuilder(
              animation: Listenable.merge([_selectAnim, _glowAnim]),
              builder: (context, _) {
                final t = _selectAnim.value;
                final g = _glowAnim.value;
                final baseIconColor = Color.lerp(
                  inactiveColor,
                  activeColor,
                  t,
                )!;
                final iconColor = Color.lerp(
                  baseIconColor,
                  activeColor,
                  g * 0.6,
                )!;
                final iconScale = 1.0 + (t * 0.04) + (g * 0.05);

                return Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        width: 28,
                        height: 28,
                        child: Stack(
                          alignment: Alignment.center,
                          clipBehavior: Clip.none,
                          children: [
                            // Balanced radial glow drawn directly via CustomPaint
                            // (no OverflowBox) so Impeller never misplaces siblings.
                            Positioned.fill(
                              child: IgnorePointer(
                                child: CustomPaint(
                                  painter: _NavGlowPainter(
                                    color: activeColor,
                                    intensity: g,
                                    radius: 34.0 * (0.78 + 0.30 * g),
                                  ),
                                ),
                              ),
                            ),
                            Transform.scale(
                              scale: iconScale,
                              child: Stack(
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
                          ],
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
      ),
    );
  }
}

class _NavGlowPainter extends CustomPainter {
  final Color color;
  final double intensity;
  final double radius;

  const _NavGlowPainter({
    required this.color,
    required this.intensity,
    required this.radius,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (intensity <= 0.005 || radius <= 0.5) return;
    final center = size.center(Offset.zero);
    final paint = Paint()
      ..shader = RadialGradient(
        colors: [
          color.withValues(alpha: 0.50 * intensity),
          color.withValues(alpha: 0.24 * intensity),
          color.withValues(alpha: 0.0),
        ],
        stops: const [0.0, 0.52, 1.0],
      ).createShader(Rect.fromCircle(center: center, radius: radius));
    canvas.drawCircle(center, radius, paint);
  }

  @override
  bool shouldRepaint(_NavGlowPainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.intensity != intensity ||
      oldDelegate.radius != radius;
}
