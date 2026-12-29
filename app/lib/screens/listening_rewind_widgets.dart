part of 'listening_rewind_screen.dart';

/// Slide content with a staggered rise + fade entrance.
class _Column extends StatelessWidget {
  final List<Widget> children;
  final bool center;

  const _Column({required this.children, this.center = false});

  @override
  Widget build(BuildContext context) => DefaultTextStyle.merge(
        textAlign: center ? TextAlign.center : TextAlign.start,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment:
              center ? CrossAxisAlignment.center : CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < children.length; i++)
              _Reveal(
                order: i,
                child: Padding(
                  padding: EdgeInsets.only(top: i == 0 ? 0 : 16),
                  child: children[i],
                ),
              ),
          ],
        ),
      );
}

class _Reveal extends StatelessWidget {
  final int order;
  final Widget child;

  const _Reveal({required this.order, required this.child});

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) return child;
    const riseMs = 460;
    const fadeMs = 300;
    const staggerMs = 90;
    final delayMs = staggerMs * order;
    final totalMs = delayMs + riseMs;
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: totalMs.toDouble()),
      duration: Duration(milliseconds: totalMs),
      builder: (context, time, content) {
        final elapsed = time - delayMs;
        final moveT = (elapsed / riseMs).clamp(0.0, 1.0);
        final fadeT = (elapsed / fadeMs).clamp(0.0, 1.0);
        final moved = const Cubic(0.22, 1.0, 0.36, 1.0).transform(moveT);
        final opacity = Curves.easeOutCubic.transform(fadeT);
        return Opacity(
          opacity: opacity.clamp(0.0, 1.0),
          child: Transform.translate(
            offset: Offset(0, 28 * (1 - moved)),
            child: content,
          ),
        );
      },
      child: child,
    );
  }
}

class _CountUp extends StatelessWidget {
  final int value;
  final double? fontSize;

  const _CountUp({required this.value, this.fontSize});

  @override
  Widget build(BuildContext context) {
    final reduced = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(
        begin: reduced ? value.toDouble() : 0,
        end: value.toDouble(),
      ),
      duration: reduced ? Duration.zero : const Duration(milliseconds: 1400),
      curve: Curves.easeOutCubic,
      builder: (context, current, _) => FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          _fmtNumber(current.round()),
          style: Theme.of(context).textTheme.displayLarge?.copyWith(
                fontSize: fontSize ?? 92,
                height: 1,
                fontWeight: FontWeight.w800,
                fontFeatures: const [FontFeature.tabularFigures()],
                color: DefaultTextStyle.of(context).style.color,
              ),
        ),
      ),
    );
  }
}

enum _Size { regular, large, huge }

class _Headline extends StatelessWidget {
  final String text;
  final _Size size;

  const _Headline(this.text, {this.size = _Size.regular});

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final style = switch (size) {
      _Size.regular => textTheme.headlineMedium,
      _Size.large => textTheme.headlineLarge,
      _Size.huge => textTheme.displayMedium,
    };
    return Text(
      text,
      maxLines: 3,
      overflow: TextOverflow.ellipsis,
      style: style?.copyWith(
        fontWeight: FontWeight.w800,
        letterSpacing: -0.4,
        color: DefaultTextStyle.of(context).style.color,
      ),
    );
  }
}

class _Eyebrow extends StatelessWidget {
  final String text;

  const _Eyebrow(this.text);

  @override
  Widget build(BuildContext context) => Text(
        text,
        style: Theme.of(context).textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w600,
              letterSpacing: 0.4,
              color: DefaultTextStyle.of(context)
                  .style
                  .color
                  ?.withValues(alpha: 0.8),
            ),
      );
}

class _Body extends StatelessWidget {
  final String text;

  const _Body(this.text);

  @override
  Widget build(BuildContext context) => Text(
        text,
        style: Theme.of(context).textTheme.bodyLarge?.copyWith(
              color: DefaultTextStyle.of(context)
                  .style
                  .color
                  ?.withValues(alpha: 0.85),
            ),
      );
}

class _Pill extends StatelessWidget {
  final String text;

  const _Pill(this.text);

  @override
  Widget build(BuildContext context) {
    final color = DefaultTextStyle.of(context).style.color ?? Colors.white;
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: color.withValues(alpha: 0.14),
        shape: const StadiumBorder(),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Text(
          text,
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.labelLarge?.copyWith(
                fontWeight: FontWeight.w600,
                color: color,
              ),
        ),
      ),
    );
  }
}

class _Artwork extends StatelessWidget {
  final String? uri;
  final double size;
  final bool artist;

  const _Artwork({
    required this.uri,
    required this.size,
    this.artist = false,
  });

  @override
  Widget build(BuildContext context) {
    final radius = artist ? size / 2 : (size >= 120 ? 18.0 : 10.0);
    return CoverArt(
      url: uri ?? '',
      size: size,
      radius: radius,
      elevated: size >= 120,
      fallback: artist ? Icons.person_rounded : Icons.music_note_rounded,
    );
  }
}

class _RankedRow extends StatelessWidget {
  final int? rank;
  final Widget artwork;
  final String title;
  final String subtitle;

  const _RankedRow({
    this.rank,
    required this.artwork,
    required this.title,
    required this.subtitle,
  });

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final color = DefaultTextStyle.of(context).style.color ?? Colors.white;
    return Row(
      children: [
        if (rank != null)
          SizedBox(
            width: 38,
            child: Text(
              '$rank',
              style: textTheme.headlineMedium?.copyWith(
                fontWeight: FontWeight.w800,
                color: color.withValues(alpha: 0.55),
              ),
            ),
          ),
        artwork,
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: color,
                ),
              ),
              Text(
                subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: textTheme.bodyMedium?.copyWith(
                  color: color.withValues(alpha: 0.78),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _StatGrid extends StatelessWidget {
  final List<(int, String)> stats;

  const _StatGrid({required this.stats});

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final color = DefaultTextStyle.of(context).style.color ?? Colors.white;

    Widget cell((int, String) entry) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _CountUp(value: entry.$1, fontSize: 54),
            Text(
              entry.$2,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
                color: color.withValues(alpha: 0.8),
              ),
            ),
          ],
        );

    return Column(
      children: [
        for (var i = 0; i < stats.length; i += 2) ...[
          if (i > 0) const SizedBox(height: 20),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: cell(stats[i])),
              const SizedBox(width: 16),
              Expanded(
                child: i + 1 < stats.length
                    ? cell(stats[i + 1])
                    : const SizedBox.shrink(),
              ),
            ],
          ),
        ],
      ],
    );
  }
}

class _MonthChart extends StatelessWidget {
  final Map<int, int> milliseconds;
  final int highlight;

  const _MonthChart({
    required this.milliseconds,
    required this.highlight,
  });

  @override
  Widget build(BuildContext context) {
    final peak = milliseconds.values.fold(0, math.max);
    final labelStyle = Theme.of(context).textTheme.labelMedium?.copyWith(
          fontWeight: FontWeight.w600,
          color: Colors.white.withValues(alpha: 0.8),
        );
    final reduced = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    const barGrowMs = 640;
    const barStaggerMs = 55;

    return ExcludeSemantics(
      child: SizedBox(
        height: 180,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            for (var month = 1; month <= 12; month++) ...[
              if (month > 1) const SizedBox(width: 6),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    Expanded(
                      child: Align(
                        alignment: Alignment.bottomCenter,
                        child: TweenAnimationBuilder<double>(
                          tween: Tween<double>(begin: reduced ? 1 : 0, end: 1),
                          duration: reduced
                              ? Duration.zero
                              : Duration(
                                  milliseconds: barStaggerMs * month + barGrowMs,
                                ),
                          curve: reduced
                              ? Curves.linear
                              : Interval(
                                  (barStaggerMs * month) /
                                      (barStaggerMs * month + barGrowMs),
                                  1.0,
                                  curve: const Cubic(0.22, 1.0, 0.36, 1.0),
                                ),
                          builder: (context, t, _) {
                            final value = milliseconds[month] ?? 0;
                            final factor = peak <= 0 || value <= 0
                                ? 0.0
                                : math.max(0.05, value / peak) * t;
                            return FractionallySizedBox(
                              heightFactor: factor,
                              child: DecoratedBox(
                                decoration: ShapeDecoration(
                                  color: month == highlight
                                      ? Colors.white
                                      : Colors.white.withValues(alpha: 0.32),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                ),
                                child: const SizedBox(width: double.infinity),
                              ),
                            );
                          },
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(_monthNarrow(month), style: labelStyle),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _MonthArtists extends StatelessWidget {
  final List<(String, String)> months;
  final Map<String, String> artwork;

  const _MonthArtists({required this.months, required this.artwork});

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final color = DefaultTextStyle.of(context).style.color ?? Colors.white;

    Widget row((String, String) entry) => Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Row(
            children: [
              _Artwork(uri: artwork[entry.$2], size: 36, artist: true),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      entry.$1,
                      style: textTheme.labelMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: color.withValues(alpha: 0.7),
                      ),
                    ),
                    Text(
                      entry.$2,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: color,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );

    final half = (months.length / 2).ceil();
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(children: [for (final e in months.take(half)) row(e)]),
        ),
        const SizedBox(width: 16),
        Expanded(
          child: Column(children: [for (final e in months.skip(half)) row(e)]),
        ),
      ],
    );
  }
}

class _Fact extends StatelessWidget {
  final String label;
  final String value;
  final String? detail;

  const _Fact({required this.label, required this.value, this.detail});

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final color = DefaultTextStyle.of(context).style.color ?? Colors.white;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: textTheme.labelLarge?.copyWith(
            color: color.withValues(alpha: 0.75),
          ),
        ),
        Text(
          detail == null ? value : '$value · $detail',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: textTheme.headlineSmall?.copyWith(
            fontWeight: FontWeight.w700,
            color: color,
          ),
        ),
      ],
    );
  }
}
