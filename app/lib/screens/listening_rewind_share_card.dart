part of 'listening_rewind_screen.dart';

/// Fixed 360x640 layout captured at 3x -> 1080x1920 story image.
const Size rewindShareCardSize = Size(360, 640);
const double _shareCardPixelRatio = 3.0;
const double _shareCardRowHeight = 40.0;

class RewindShareCard extends StatelessWidget {
  final ListeningRewind rewind;
  final ListeningRewindPeriod period;
  final Color? coverColor;

  const RewindShareCard({
    super.key,
    required this.rewind,
    required this.period,
    this.coverColor,
  });

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final artwork = rewind.summary.artistArtwork;
    final artists = rewind.topArtists.take(5).toList(growable: false);
    final tracks = rewind.summary.tracks.take(5).toList(growable: false);
    final tint = coverColor ?? Theme.of(context).colorScheme.primary;
    return MediaQuery(
      data: MediaQuery.of(context).copyWith(
        devicePixelRatio: _shareCardPixelRatio,
        textScaler: TextScaler.noScaling,
      ),
      child: SizedBox.fromSize(
        size: rewindShareCardSize,
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Color.lerp(tint, Colors.black, 0.48)!,
                Color.lerp(tint, Colors.black, 0.86)!,
              ],
            ),
          ),
          child: DefaultTextStyle.merge(
            style: const TextStyle(color: Colors.white),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 24, 24, 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Rewind · ${listeningRewindPeriodLabel(period)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.labelLarge?.copyWith(
                      color: Colors.white.withValues(alpha: 0.8),
                    ),
                  ),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: AlignmentDirectional.centerStart,
                    child: Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(
                            text: _fmtNumber(rewind.minutes),
                            style: textTheme.displaySmall?.copyWith(
                              fontWeight: FontWeight.w800,
                              color: Colors.white,
                            ),
                          ),
                          TextSpan(
                            text: ' ${_minutesUnit(rewind.minutes)}',
                            style: textTheme.titleMedium?.copyWith(
                              color: Colors.white,
                            ),
                          ),
                        ],
                      ),
                      maxLines: 1,
                    ),
                  ),
                  if (artists.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    const _ShareCardHeading('Top artists'),
                    for (var i = 0; i < artists.length; i++)
                      _ShareCardRow(
                        rank: i + 1,
                        artwork: _Artwork(
                          uri: artwork[artists[i].key],
                          size: 32,
                          artist: true,
                        ),
                        title: artists[i].key,
                        subtitle: _minutesLabel(artists[i].value),
                      ),
                  ],
                  if (tracks.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    const _ShareCardHeading('Top songs'),
                    for (var i = 0; i < tracks.length; i++)
                      _ShareCardRow(
                        rank: i + 1,
                        artwork: _Artwork(
                          uri: tracks[i].track.artwork,
                          size: 32,
                        ),
                        title: tracks[i].track.title,
                        subtitle: tracks[i].track.artist,
                      ),
                  ],
                  const Spacer(),
                  Row(
                    children: [
                      Image.asset(
                        'assets/images/logo-transparent.png',
                        width: 22,
                        height: 22,
                        color: Colors.white,
                        errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        'ns3',
                        style: textTheme.labelLarge?.copyWith(
                          fontWeight: FontWeight.w800,
                          color: Colors.white,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ShareCardHeading extends StatelessWidget {
  final String text;

  const _ShareCardHeading(this.text);

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: Text(
          text,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
                color: Colors.white,
              ),
        ),
      );
}

class _ShareCardRow extends StatelessWidget {
  final int rank;
  final Widget artwork;
  final String title;
  final String subtitle;

  const _ShareCardRow({
    required this.rank,
    required this.artwork,
    required this.title,
    required this.subtitle,
  });

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final muted = Colors.white.withValues(alpha: 0.75);
    return SizedBox(
      height: _shareCardRowHeight,
      child: Row(
        children: [
          SizedBox(
            width: 20,
            child: Text(
              '$rank',
              style: textTheme.labelLarge?.copyWith(color: muted),
            ),
          ),
          artwork,
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.labelLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.labelSmall?.copyWith(color: muted),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _RewindShareSheet extends StatefulWidget {
  final ListeningRewind rewind;
  final ListeningRewindPeriod period;

  const _RewindShareSheet({
    required this.rewind,
    required this.period,
  });

  @override
  State<_RewindShareSheet> createState() => _RewindShareSheetState();
}

class _RewindShareSheetState extends State<_RewindShareSheet> {
  final GlobalKey _cardKey = GlobalKey();
  Color? _coverColor;
  bool _sharing = false;
  String? _notice;

  @override
  void initState() {
    super.initState();
    final url = widget.rewind.summary.tracks.firstOrNull?.track.artwork ?? '';
    if (url.isNotEmpty) {
      final cached = ArtworkPaletteExtractor.instance.peekCached(url);
      if (cached != null) _coverColor = cached.dominant;
      ArtworkPaletteExtractor.instance.extract(url).then((palette) {
        if (!mounted) return;
        setState(() => _coverColor = palette.dominant);
      });
    }
  }

  Future<void> _shareCard() async {
    if (_sharing) return;
    setState(() {
      _sharing = true;
      _notice = null;
    });
    try {
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
      final file = await _captureBoundaryToPng(
        _cardKey,
        pixelRatio: _shareCardPixelRatio,
        fileName: 'ns3_rewind_card.png',
      );
      if (file == null) throw StateError('Card capture failed');
      final ok = await shareImageFile(file.path, text: 'ns3 Rewind');
      if (!ok) throw StateError('Share failed');
    } catch (_) {
      if (mounted) setState(() => _notice = 'Could not share card.');
    } finally {
      if (mounted) setState(() => _sharing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final previewH = math.min(
      MediaQuery.sizeOf(context).height * 0.56,
      rewindShareCardSize.height,
    );
    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            height: previewH,
            width: previewH * rewindShareCardSize.aspectRatio,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(20),
              child: FittedBox(
                child: RepaintBoundary(
                  key: _cardKey,
                  child: RewindShareCard(
                    rewind: widget.rewind,
                    period: widget.period,
                    coverColor: _coverColor,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 16),
          if (_notice != null) ...[
            Text(
              _notice!,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: Theme.of(context).colorScheme.error,
                  ),
            ),
            const SizedBox(height: 8),
          ],
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: _sharing ? null : _shareCard,
              icon: const Icon(Icons.share_rounded),
              label: Text(_sharing ? 'Preparing...' : 'Share card'),
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: FilledButton.tonalIcon(
              onPressed: _sharing ? null : () => Navigator.of(context).pop(true),
              icon: const Icon(Icons.image_outlined),
              label: const Text('Share this slide'),
            ),
          ),
        ],
      ),
    );
  }
}
