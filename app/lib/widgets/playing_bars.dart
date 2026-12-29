import 'package:flutter/material.dart';

/// Smooth animated 3-bar equalizer indicator for the currently playing track.
class PlayingBars extends StatefulWidget {
  final bool playing;
  final Color? color;
  final double size;

  const PlayingBars({
    super.key,
    required this.playing,
    this.color,
    this.size = 18,
  });

  @override
  State<PlayingBars> createState() => _PlayingBarsState();
}

class _PlayingBarsState extends State<PlayingBars>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );

  @override
  void initState() {
    super.initState();
    if (widget.playing) _controller.repeat();
  }

  @override
  void didUpdateWidget(PlayingBars oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.playing && !_controller.isAnimating) {
      _controller.repeat();
    } else if (!widget.playing && _controller.isAnimating) {
      _controller.stop();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  double _barHeight(double t, double phase) {
    if (!widget.playing) return 0.28;
    final v = ((t + phase) % 1.0);
    final wave = v < 0.5 ? v * 2 : (1 - v) * 2;
    return 0.25 + 0.75 * Curves.easeInOut.transform(wave);
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.color ?? Theme.of(context).colorScheme.primary;
    final barW = widget.size * 0.19;
    return SizedBox(
      width: widget.size,
      height: widget.size,
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          final t = _controller.value;
          return Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              _bar(barW, widget.size * _barHeight(t, 0.0), color),
              _bar(barW, widget.size * _barHeight(t, 0.37), color),
              _bar(barW, widget.size * _barHeight(t, 0.71), color),
            ],
          );
        },
      ),
    );
  }

  Widget _bar(double w, double h, Color color) => Container(
        width: w,
        height: h,
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(w),
        ),
      );
}
