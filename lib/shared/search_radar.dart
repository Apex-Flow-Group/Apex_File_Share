import 'dart:math';

import 'package:material_ui/material_ui.dart';

/// The turning radar of a send tab with no device to show.
///
/// Its controllers live here, not in the tab: a repeating controller redraws
/// the window on every frame even when nothing on screen listens to it.
class SearchRadar extends StatefulWidget {
  /// The search runs: the sweep turns.
  final bool searching;

  /// The search could not start: nothing moves.
  final bool failed;
  final double _slowRing;
  final double _fastRing;
  final double _disc;
  final double _icon;

  const SearchRadar({required this.searching, required this.failed, super.key})
      : _slowRing = 160,
        _fastRing = 120,
        _disc = 90,
        _icon = 36;

  const SearchRadar.tv({required this.searching, required this.failed, super.key})
      : _slowRing = 180,
        _fastRing = 130,
        _disc = 100,
        _icon = 42;

  bool get _moves => searching || !failed;

  @override
  State<SearchRadar> createState() => _SearchRadarState();
}

class _SearchRadarState extends State<SearchRadar>
    with TickerProviderStateMixin {
  static const _slowGrowth = 40.0;
  static const _fastGrowth = 30.0;

  late final _spin =
      AnimationController(vsync: this, duration: const Duration(seconds: 3));
  late final _fast = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 1200));
  late final _slow = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 1800));

  @override
  void initState() {
    super.initState();
    _follow();
  }

  @override
  void didUpdateWidget(SearchRadar old) {
    super.didUpdateWidget(old);
    if (old._moves != widget._moves) {
      _follow();
    }
  }

  void _follow() {
    if (widget._moves) {
      _spin.repeat();
      _fast.repeat(reverse: true);
      _slow.repeat(reverse: true);
    } else {
      _spin.stop();
      _fast.stop();
      _slow.stop();
    }
  }

  @override
  void dispose() {
    _spin.dispose();
    _fast.dispose();
    _slow.dispose();
    super.dispose();
  }

  Widget _ring(AnimationController pulse, Color color,
          {required double size,
          required double growth,
          required double alpha,
          required double fade}) =>
      AnimatedBuilder(
        animation: pulse,
        builder: (_, __) => Container(
          width: size + pulse.value * growth,
          height: size + pulse.value * growth,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
              color: color.withValues(alpha: alpha - pulse.value * fade),
              width: 1.5,
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.primary;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return SizedBox.square(
      dimension: widget._slowRing + _slowGrowth,
      child: Stack(alignment: Alignment.center, children: [
        _ring(_slow, color,
            size: widget._slowRing,
            growth: _slowGrowth,
            alpha: 0.15,
            fade: 0.12),
        _ring(_fast, color,
            size: widget._fastRing,
            growth: _fastGrowth,
            alpha: 0.25,
            fade: 0.2),
        Container(
          width: widget._disc,
          height: widget._disc,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: color.withValues(alpha: isDark ? 0.15 : 0.08),
          ),
        ),
        if (widget.searching)
          AnimatedBuilder(
            animation: _spin,
            builder: (_, __) => Transform.rotate(
              angle: _spin.value * 2 * pi,
              child: CustomPaint(
                size: Size.square(widget._disc),
                painter: _SweepPainter(color),
              ),
            ),
          ),
        Icon(
          widget._moves
              ? Icons.wifi_tethering_rounded
              : Icons.wifi_tethering_off_rounded,
          size: widget._icon,
          color: color,
        ),
      ]),
    );
  }
}

class _SweepPainter extends CustomPainter {
  final Color color;
  const _SweepPainter(this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = size.width / 2;
    final paint = Paint()
      ..shader = SweepGradient(
        colors: [color.withValues(alpha: 0.0), color.withValues(alpha: 0.5)],
        stops: const [0.7, 1.0],
      ).createShader(Rect.fromCircle(center: center, radius: radius));
    canvas.drawCircle(center, radius, paint);
  }

  @override
  bool shouldRepaint(_SweepPainter old) => old.color != color;
}
