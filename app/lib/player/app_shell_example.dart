import 'package:flutter/material.dart';

import '../models.dart';
import '../services/player_controller.dart';
import 'artwork_rect_tracker.dart';
import 'mini_player_screen.dart';
import 'now_playing_screen.dart';
import 'player_morph_host.dart';
import 'player_sheet_controller.dart';

/// Complete integration example showing how to mount [PlayerMorphHost] inside
/// a root [Scaffold] body's [Stack] alongside tab pages, driving the floating
/// pill Mini Player <-> Now Playing vertical drag and bottom navigation bar.
class AppShellExample extends StatefulWidget {
  const AppShellExample({super.key});

  @override
  State<AppShellExample> createState() => _AppShellExampleState();
}

class _AppShellExampleState extends State<AppShellExample>
    with SingleTickerProviderStateMixin {
  static const double _miniHeight = 60.0;

  int _tabIndex = 0;
  late final PlayerSheetController _sheetController = PlayerSheetController(
    vsync: this,
  );
  final ArtworkRectTracker _rectTracker = ArtworkRectTracker();
  final ValueNotifier<double> _miniDx = ValueNotifier<double>(0.0);
  final ValueNotifier<double> _fullDx = ValueNotifier<double>(0.0);

  @override
  void dispose() {
    _miniDx.dispose();
    _fullDx.dispose();
    _rectTracker.dispose();
    _sheetController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final mediaPadding = MediaQuery.viewPaddingOf(context);
    final double navBarHeight = 56.0 + mediaPadding.bottom;
    final navBar = NavigationBar(
      selectedIndex: _tabIndex,
      onDestinationSelected: (i) => setState(() => _tabIndex = i),
      destinations: const [
        NavigationDestination(icon: Icon(Icons.home), label: 'Home'),
        NavigationDestination(
          icon: Icon(Icons.library_music),
          label: 'Library',
        ),
        NavigationDestination(icon: Icon(Icons.search), label: 'Search'),
        NavigationDestination(icon: Icon(Icons.settings), label: 'Settings'),
      ],
    );

    return Scaffold(
      extendBody: true,
      body: Stack(
        fit: StackFit.expand,
        children: [
          IndexedStack(
            index: _tabIndex,
            children: const [
              Center(child: Text('Home Tab')),
              Center(child: Text('Library Tab')),
              Center(child: Text('Search Tab')),
              Center(child: Text('Settings Tab')),
            ],
          ),
          ListenableBuilder(
            listenable: PlayerController.instance,
            builder: (context, _) {
              final player = PlayerController.instance;
              final Track? track = player.current;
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
                navBarHeight: navBarHeight,
                collapsedBottomGap: 6.0,
                collapsedHorizontalMargin: 10.0,
                miniSurfaceColor: const Color(0xFF2A2324),
                gradientTopColor: const Color(0xFF5A1214),
                gradientMidColor: const Color(0xFF2B281B),
                gradientBottomColor: const Color(0xFF0E0E0D),
                sharedArtworkOpacity: _sheetController.sharedArtworkOpacity,
                miniDismissProgress: _sheetController.miniDismissProgress,
                onMiniDismissed: player.stop,
                miniHorizontalOffset: _miniDx,
                fullHorizontalOffset: _fullDx,
                sharedArtwork: SharedMorphArtwork(
                  artworkUrl: track.images,
                  trackKey: track.id,
                  skipDirection: player.lastSkipDirection,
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
        ],
      ),
    );
  }
}
