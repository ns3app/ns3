import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../paths.dart';
import '../player/rewind_shapes_backdrop.dart';
import '../routes/page_transitions.dart';
import '../services/app_log.dart';
import '../services/artwork_palette.dart';
import '../services/listening_rewind.dart';
import '../widgets/cover_art.dart';
import '../widgets/frosted_popup.dart';

part 'listening_rewind_share_card.dart';
part 'listening_rewind_slides.dart';
part 'listening_rewind_story.dart';
part 'listening_rewind_widgets.dart';

const List<String> _kMonthsFull = [
  'January',
  'February',
  'March',
  'April',
  'May',
  'June',
  'July',
  'August',
  'September',
  'October',
  'November',
  'December',
];

const List<String> _kMonthsShort = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

const List<String> _kWeekdaysFull = [
  'Monday',
  'Tuesday',
  'Wednesday',
  'Thursday',
  'Friday',
  'Saturday',
  'Sunday',
];

String _fmtNumber(num value) {
  final n = value.round();
  final neg = n < 0;
  final digits = n.abs().toString();
  final out = StringBuffer();
  for (var i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 == 0) out.write(',');
    out.write(digits[i]);
  }
  return neg ? '-${out.toString()}' : out.toString();
}

String _shortDate(DateTime d) => '${_kMonthsShort[d.month - 1]} ${d.day}';
String _monthFull(int m) => _kMonthsFull[(m - 1).clamp(0, 11)];
String _monthShort(int m) => _kMonthsShort[(m - 1).clamp(0, 11)];
String _monthNarrow(int m) => _kMonthsShort[(m - 1).clamp(0, 11)][0];
String _weekdayFull(int wd) => _kWeekdaysFull[(wd - 1).clamp(0, 6)];
String _minutesLabel(int ms) {
  final mins = (ms / 60000).round();
  return mins == 1 ? '1 min' : '${_fmtNumber(mins)} min';
}

String _minutesUnit(int mins) => mins == 1 ? 'minute' : 'minutes';

String listeningRewindPeriodLabel(ListeningRewindPeriod period) =>
    switch (period) {
      ListeningRewindPeriod.weeks => 'Last 4 weeks',
      ListeningRewindPeriod.quarter => 'Last 3 months',
      ListeningRewindPeriod.halfYear => 'Last 6 months',
      ListeningRewindPeriod.year => 'This year (${DateTime.now().year})',
    };

/// Opens an iOS-style frosted popup to choose a Rewind window, then launches
/// the full-screen Rewind story.
Future<void> showListeningRewind(BuildContext context) async {
  const icons = {
    ListeningRewindPeriod.weeks: Icons.today_rounded,
    ListeningRewindPeriod.quarter: Icons.date_range_rounded,
    ListeningRewindPeriod.halfYear: Icons.event_outlined,
    ListeningRewindPeriod.year: Icons.auto_awesome_rounded,
  };
  final period = await showFrostedPopup<ListeningRewindPeriod>(
    context: context,
    builder: (sheetCtx) {
      final theme = Theme.of(sheetCtx);
      final scheme = theme.colorScheme;
      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 16, 12, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
              child: Text(
                'Choose a Rewind',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.2,
                ),
              ),
            ),
            for (final item in ListeningRewindPeriod.values) ...[
              ListTile(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
                leading: Icon(icons[item], color: scheme.primary),
                title: Text(
                  listeningRewindPeriodLabel(item),
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                trailing: Icon(
                  Icons.chevron_right_rounded,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                ),
                onTap: () => Navigator.of(sheetCtx).pop(item),
              ),
            ],
          ],
        ),
      );
    },
  );
  if (period == null || !context.mounted) return;
  await openListeningRewind(context, period);
}

/// Launches the full-screen Rewind story for [period] above the app shell.
Future<void> openListeningRewind(
  BuildContext context,
  ListeningRewindPeriod period,
) =>
    Navigator.of(context, rootNavigator: true).push(
      SteadyPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => ListeningRewindScreen(period: period),
      ),
    );

/// Permanent Rewind entry row placed on the Listening stats screen.
class ListeningRewindEntry extends StatelessWidget {
  const ListeningRewindEntry({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      margin: EdgeInsets.zero,
      elevation: 0,
      color: scheme.surfaceContainerHigh,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        splashFactory: NoSplash.splashFactory,
        onTap: () => showListeningRewind(context),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: scheme.primary,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(
                  Icons.auto_awesome_rounded,
                  color: scheme.onPrimary,
                  size: 22,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Rewind',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.2,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Story recap of your top songs, artists & rhythm',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              Icon(
                Icons.chevron_right_rounded,
                color: scheme.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Seasonal Library Rewind banner: shows only during spotlight days
/// (December -> yearly poster; first 7 days of each 28-day cycle -> monthly
/// card) AND only once the window has >= 1 min & >= 1 play.
class ListeningRewindBanner extends StatefulWidget {
  final EdgeInsetsGeometry? margin;

  const ListeningRewindBanner({super.key, this.margin});

  @override
  State<ListeningRewindBanner> createState() => _ListeningRewindBannerState();
}

class _ListeningRewindBannerState extends State<ListeningRewindBanner> {
  ListeningRewindSpotlight? _spotlight;
  Timer? _midnightTimer;
  int _checkToken = 0;

  @override
  void initState() {
    super.initState();
    ListeningStatisticsStore.instance.revision.addListener(_refresh);
    _scheduleMidnightRefresh();
    unawaited(_refresh());
  }

  @override
  void dispose() {
    _checkToken++;
    _midnightTimer?.cancel();
    ListeningStatisticsStore.instance.revision.removeListener(_refresh);
    super.dispose();
  }

  void _scheduleMidnightRefresh() {
    _midnightTimer?.cancel();
    final now = DateTime.now();
    final tomorrow = DateTime(now.year, now.month, now.day + 1);
    _midnightTimer = Timer(tomorrow.difference(now), () {
      if (!mounted) return;
      _scheduleMidnightRefresh();
      unawaited(_refresh());
    });
  }

  Future<void> _refresh() async {
    final token = ++_checkToken;
    final now = DateTime.now();
    final candidate = ListeningRewindSpotlight.at(now);
    if (candidate == null) {
      if (mounted && _spotlight != null) setState(() => _spotlight = null);
      return;
    }
    try {
      await listeningRecorder.flush();
      final range = ListeningRewindRange.of(candidate.period, now);
      final hasStory = await ListeningStatisticsStore.instance.hasStory(range);
      if (!mounted || token != _checkToken) return;
      final next = hasStory ? candidate : null;
      if (next != _spotlight) setState(() => _spotlight = next);
    } catch (error) {
      AppLog.instance.debug('rewind', 'spotlight check failed: $error');
    }
  }

  @override
  Widget build(BuildContext context) {
    final child = switch (_spotlight) {
      null => const SizedBox(width: double.infinity),
      ListeningRewindSpotlight.monthly => _MonthlyRewindBanner(
          margin: widget.margin,
        ),
      ListeningRewindSpotlight.yearly => _YearlyRewindBanner(
          margin: widget.margin,
        ),
    };
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) return child;
    return AnimatedSize(
      duration: const Duration(milliseconds: 320),
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: child,
    );
  }
}

class _MonthlyRewindBanner extends StatelessWidget {
  final EdgeInsetsGeometry? margin;

  const _MonthlyRewindBanner({this.margin});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: margin ?? EdgeInsets.zero,
      child: Material(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(22),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          splashFactory: NoSplash.splashFactory,
          onTap: () =>
              openListeningRewind(context, ListeningRewindPeriod.weeks),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(
                    color: scheme.primary,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Icon(
                    Icons.auto_awesome_rounded,
                    color: scheme.onPrimary,
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Rewind',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w800,
                          color: scheme.onSurface,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Your last 4 weeks are ready',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right_rounded, color: scheme.onSurface),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _YearlyRewindBanner extends StatelessWidget {
  final EdgeInsetsGeometry? margin;

  const _YearlyRewindBanner({this.margin});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final year = '${DateTime.now().year}';
    final fg = scheme.onPrimary;
    return Padding(
      padding: margin ?? EdgeInsets.zero,
      child: Material(
        borderRadius: BorderRadius.circular(28),
        clipBehavior: Clip.antiAlias,
        child: Ink(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [scheme.primary, scheme.tertiary],
            ),
          ),
          child: InkWell(
            splashFactory: NoSplash.splashFactory,
            onTap: () =>
                openListeningRewind(context, ListeningRewindPeriod.year),
            child: Stack(
              children: [
                PositionedDirectional(
                  end: -8,
                  bottom: -26,
                  child: ExcludeSemantics(
                    child: Text(
                      year,
                      style: theme.textTheme.displayLarge?.copyWith(
                        fontSize: 108,
                        height: 1,
                        fontWeight: FontWeight.w900,
                        color: fg.withValues(alpha: 0.16),
                      ),
                    ),
                  ),
                ),
                PositionedDirectional(
                  end: 94,
                  top: -18,
                  child: Container(
                    width: 64,
                    height: 64,
                    decoration: BoxDecoration(
                      color: fg.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(22),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(
                                  Icons.auto_awesome_rounded,
                                  size: 18,
                                  color: fg,
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  'YEAR IN REVIEW',
                                  style: theme.textTheme.labelLarge?.copyWith(
                                    fontWeight: FontWeight.w700,
                                    letterSpacing: 0.6,
                                    color: fg,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 10),
                            Text(
                              'Your $year Rewind',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.headlineSmall?.copyWith(
                                fontWeight: FontWeight.w800,
                                color: fg,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'Tap to replay the songs that defined your year',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: fg.withValues(alpha: 0.9),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 12),
                      DecoratedBox(
                        decoration: ShapeDecoration(
                          color: fg,
                          shape: const CircleBorder(),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Icon(
                            Icons.play_arrow_rounded,
                            color: scheme.primary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Full-screen Rewind story screen.
class ListeningRewindScreen extends StatefulWidget {
  final ListeningRewindPeriod period;

  const ListeningRewindScreen({super.key, required this.period});

  @override
  State<ListeningRewindScreen> createState() => _ListeningRewindScreenState();
}

class _ListeningRewindScreenState extends State<ListeningRewindScreen> {
  late Future<ListeningRewind> _future = _load();

  Future<ListeningRewind> _load() async {
    await listeningRecorder.flush();
    final range = ListeningRewindRange.of(widget.period, DateTime.now());
    return ListeningStatisticsStore.instance.readRewind(
      range,
      yearly: widget.period == ListeningRewindPeriod.year,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: FutureBuilder<ListeningRewind>(
        future: _future,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(
              child: CircularProgressIndicator(color: Colors.white),
            );
          }
          if (snapshot.hasError) {
            return _RewindMessage(
              text: 'Could not load your Rewind right now.',
              actionLabel: 'Retry',
              onAction: () => setState(() => _future = _load()),
            );
          }
          final rewind = snapshot.data;
          if (rewind == null || rewind.isEmpty) {
            return const _RewindMessage(
              text:
                  'Listen to at least 1 minute of music in this period to unlock your Rewind.',
            );
          }
          return _RewindStory(rewind: rewind, period: widget.period);
        },
      ),
    );
  }
}

class _RewindMessage extends StatelessWidget {
  final String text;
  final String? actionLabel;
  final VoidCallback? onAction;

  const _RewindMessage({
    required this.text,
    this.actionLabel,
    this.onAction,
  });

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Stack(
        children: [
          Center(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.auto_awesome_rounded,
                    size: 40,
                    color: Colors.white54,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    text,
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          color: Colors.white,
                          fontWeight: FontWeight.w600,
                        ),
                  ),
                  if (actionLabel != null && onAction != null) ...[
                    const SizedBox(height: 20),
                    FilledButton(
                      onPressed: onAction,
                      style: FilledButton.styleFrom(
                        backgroundColor: Colors.white,
                        foregroundColor: Colors.black,
                      ),
                      child: Text(actionLabel!),
                    ),
                  ],
                ],
              ),
            ),
          ),
          PositionedDirectional(
            top: 8,
            end: 8,
            child: _CloseButton(color: Colors.white),
          ),
        ],
      ),
    );
  }
}

class _CloseButton extends StatelessWidget {
  final Color color;

  const _CloseButton({required this.color});

  @override
  Widget build(BuildContext context) => IconButton(
        tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
        color: color,
        icon: Icon(Icons.close_rounded, color: color),
        onPressed: () => Navigator.of(context).maybePop(),
      );
}

Future<File?> _captureBoundaryToPng(
  GlobalKey key, {
  required double pixelRatio,
  required String fileName,
}) async {
  final ctx = key.currentContext;
  if (ctx == null) return null;
  final obj = ctx.findRenderObject();
  if (obj is! RenderRepaintBoundary) return null;
  final image = await obj.toImage(pixelRatio: pixelRatio);
  try {
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    if (byteData == null) return null;
    final dir = Directory('${await cacheDir()}/shared');
    await dir.create(recursive: true);
    final file = File('${dir.path}/$fileName');
    await file.writeAsBytes(byteData.buffer.asUint8List(), flush: true);
    return file;
  } finally {
    image.dispose();
  }
}
