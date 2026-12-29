part of 'listening_rewind_screen.dart';

enum _Slide {
  intro,
  minutes,
  yearNumbers,
  months,
  topArtist,
  artists,
  monthlyArtists,
  loyal,
  topTrack,
  tracks,
  album,
  firstSong,
  discoveries,
  rhythm,
  replay,
  outro,
}

/// Builds the Rewind slide sequence, skipping slides without data.
List<_Slide> _slidesFor(ListeningRewind rewind) {
  final year = rewind.year;
  return [
    _Slide.intro,
    _Slide.minutes,
    if (year != null) _Slide.yearNumbers,
    if (year != null && rewind.monthlyMilliseconds.length >= 2) _Slide.months,
    if (rewind.topArtists.isNotEmpty) _Slide.topArtist,
    if (rewind.topArtists.length >= 3) _Slide.artists,
    if (year != null && year.monthlyTopArtists.length >= 2)
      _Slide.monthlyArtists,
    if (year != null && year.loyalArtist != null && year.loyalArtistDays > 1)
      _Slide.loyal,
    if (rewind.summary.tracks.isNotEmpty) _Slide.topTrack,
    if (rewind.summary.tracks.length >= 3) _Slide.tracks,
    if (rewind.topAlbums.isNotEmpty) _Slide.album,
    if (year?.firstPlay != null) _Slide.firstSong,
    if (rewind.newArtists.isNotEmpty) _Slide.discoveries,
    if (rewind.peakDay != null) _Slide.rhythm,
    if (rewind.replay != null) _Slide.replay,
    _Slide.outro,
  ];
}

/// Full-screen Rewind story: 6s auto-advance per slide (respects reduced
/// motion, TickerMode & lifecycle), tap left 1/3 back / right 2/3 forward,
/// long-press to pause, swipe manually.
class _RewindStory extends StatefulWidget {
  final ListeningRewind rewind;
  final ListeningRewindPeriod period;

  const _RewindStory({required this.rewind, required this.period});

  @override
  State<_RewindStory> createState() => _RewindStoryState();
}

class _RewindStoryState extends State<_RewindStory>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  static const Duration _slideDuration = Duration(seconds: 6);

  late final List<_Slide> _slides = _slidesFor(widget.rewind);
  final PageController _pages = PageController();
  late final AnimationController _progressCtrl = AnimationController(
    vsync: this,
    duration: _slideDuration,
  )..addStatusListener(_onProgressStatus);
  final GlobalKey _captureKey = GlobalKey();

  int _index = 0;
  bool _autoAdvance = true;
  bool _tickersEnabled = true;
  bool _sharing = false;
  bool _holding = false;
  bool _lifecycleActive = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _tickersEnabled = TickerMode.valuesOf(context).enabled;
    final autoAdvance = !MediaQuery.disableAnimationsOf(context);
    if (autoAdvance != _autoAdvance) {
      _autoAdvance = autoAdvance;
      _restartProgress();
    } else {
      _syncProgress();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _lifecycleActive = state == AppLifecycleState.resumed;
    _syncProgress();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _progressCtrl.removeStatusListener(_onProgressStatus);
    _progressCtrl.dispose();
    _pages.dispose();
    super.dispose();
  }

  void _onProgressStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed &&
        _autoAdvance &&
        !_holding &&
        _index < _slides.length - 1) {
      _go(_index + 1);
    }
  }

  void _restartProgress() {
    _progressCtrl.stop();
    if (!_autoAdvance || _index >= _slides.length - 1) {
      _progressCtrl.value = 1.0;
      return;
    }
    _progressCtrl.value = 0.0;
    _syncProgress();
  }

  void _syncProgress() {
    if (!_autoAdvance ||
        _holding ||
        !_tickersEnabled ||
        !_lifecycleActive ||
        _index >= _slides.length - 1) {
      _progressCtrl.stop();
      return;
    }
    if (!_progressCtrl.isAnimating && _progressCtrl.value < 1.0) {
      _progressCtrl.forward();
    }
  }

  void _go(int index) {
    if (index < 0 || index >= _slides.length) return;
    final reduced = MediaQuery.disableAnimationsOf(context);
    if (reduced) {
      _pages.jumpToPage(index);
    } else {
      _pages.animateToPage(
        index,
        duration: const Duration(milliseconds: 340),
        curve: Curves.easeOutCubic,
      );
    }
  }

  Future<void> _chooseShare() async {
    _holding = true;
    _syncProgress();
    try {
      final shareSlide = await showFrostedPopup<bool>(
        context: context,
        builder: (_) => _RewindShareSheet(
          rewind: widget.rewind,
          period: widget.period,
        ),
      );
      if (shareSlide == true && mounted) {
        await _shareSlide();
      }
    } finally {
      _holding = false;
      _syncProgress();
    }
  }

  Future<void> _shareSlide() async {
    if (_sharing) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final pixelRatio = MediaQuery.devicePixelRatioOf(context);
    setState(() => _sharing = true);
    try {
      await WidgetsBinding.instance.endOfFrame;
      final file = await _captureBoundaryToPng(
        _captureKey,
        pixelRatio: pixelRatio,
        fileName: 'ns3_rewind_slide.png',
      );
      if (file == null) throw StateError('Slide capture failed');
      final ok = await shareImageFile(file.path, text: 'ns3 Rewind');
      if (!ok) throw StateError('Share failed');
    } catch (_) {
      messenger?.showSnackBar(
        const SnackBar(content: Text('Could not share slide.')),
      );
    } finally {
      if (mounted) setState(() => _sharing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final lastSlide = _index == _slides.length - 1;
    final cycle = RewindBackdropPalette.storyCycle(Theme.of(context).colorScheme);
    final palettes = [
      for (var i = 0; i < _slides.length; i++) cycle[i % cycle.length],
    ];

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Semantics(
        customSemanticsActions: {
          const CustomSemanticsAction(label: 'Next slide'): () =>
              _go(_index + 1),
          const CustomSemanticsAction(label: 'Previous slide'): () =>
              _go(_index - 1),
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (details) {
            final width = context.size?.width ?? 0;
            final rtl = Directionality.of(context) == TextDirection.rtl;
            final back = rtl
                ? details.localPosition.dx > width * 2 / 3
                : details.localPosition.dx < width / 3;
            _go(back ? _index - 1 : _index + 1);
          },
          onLongPressStart: (_) {
            _holding = true;
            _syncProgress();
          },
          onLongPressEnd: (_) {
            _holding = false;
            _syncProgress();
          },
          child: Stack(
            children: [
              RepaintBoundary(
                key: _captureKey,
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: RewindPagedShapesBackdrop(
                        pages: _pages,
                        palettes: palettes,
                      ),
                    ),
                    PageView.builder(
                      controller: _pages,
                      itemCount: _slides.length,
                      onPageChanged: (index) {
                        setState(() => _index = index);
                        _restartProgress();
                      },
                      itemBuilder: (context, index) => Semantics(
                        label: 'Slide ${index + 1} of ${_slides.length}',
                        child: _RewindSlide(
                          slide: _slides[index],
                          rewind: widget.rewind,
                          period: widget.period,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (lastSlide)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: SafeArea(
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 22),
                      child: Center(
                        child: _Reveal(
                          order: 4,
                          child: FilledButton.icon(
                            onPressed: _sharing ? null : _chooseShare,
                            style: FilledButton.styleFrom(
                              backgroundColor: Colors.white,
                              foregroundColor: Colors.black,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 24,
                                vertical: 14,
                              ),
                              shape: const StadiumBorder(),
                            ),
                            icon: const Icon(Icons.share_rounded, size: 20),
                            label: const Text(
                              'Share',
                              style: TextStyle(fontWeight: FontWeight.w700),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              SafeArea(
                child: Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 4, 0),
                  child: Row(
                    children: [
                      Expanded(
                        child: AnimatedBuilder(
                          animation: _progressCtrl,
                          builder: (context, _) => _StoryProgress(
                            count: _slides.length,
                            index: _index,
                            value: _autoAdvance ? _progressCtrl.value : 1.0,
                            color: Colors.white,
                          ),
                        ),
                      ),
                      const _CloseButton(color: Colors.white),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _StoryProgress extends StatelessWidget {
  final int count;
  final int index;
  final double value;
  final Color color;

  const _StoryProgress({
    required this.count,
    required this.index,
    required this.value,
    required this.color,
  });

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
        child: Row(
          children: [
            for (var i = 0; i < count; i++) ...[
              if (i > 0) const SizedBox(width: 4),
              Expanded(
                child: Container(
                  height: 4,
                  decoration: ShapeDecoration(
                    color: color.withValues(alpha: 0.28),
                    shape: const StadiumBorder(),
                  ),
                  alignment: AlignmentDirectional.centerStart,
                  child: FractionallySizedBox(
                    heightFactor: 1,
                    widthFactor: i < index
                        ? 1.0
                        : i == index
                            ? value.clamp(0.0, 1.0)
                            : 0.0,
                    child: DecoratedBox(
                      decoration: ShapeDecoration(
                        color: color,
                        shape: const StadiumBorder(),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      );
}
