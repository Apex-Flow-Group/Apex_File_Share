import 'dart:async';
import 'dart:math';

import 'package:material_ui/material_ui.dart';

import 'apex_icons.dart';

/// The turning radar of a send tab with no device to show. One loop repaints
/// the rings and the sweep alone; nothing is rebuilt, and nothing around them
/// is painted again.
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

class _SearchRadarState extends State<SearchRadar> {
  /// Each frame costs the same however little of it changes: on Linux the
  /// whole window is copied, about 1% of a core for one frame a second. So
  /// the radar steps at its own slow rate, not at the screen's.
  static const _stepsPerSecond = 15;

  final _seconds = ValueNotifier<double>(0);
  Timer? _loop;
  late final AppLifecycleListener _lifecycle;
  bool _appShown = true;

  @override
  void initState() {
    super.initState();
    // A timer, unlike a ticker, does not stop by itself while unseen.
    _lifecycle = AppLifecycleListener(
      onHide: () => _show(false),
      onShow: () => _show(true),
    );
  }

  void _show(bool shown) {
    _appShown = shown;
    _follow();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _follow();
  }

  @override
  void didUpdateWidget(SearchRadar old) {
    super.didUpdateWidget(old);
    _follow();
  }

  void _follow() {
    if (!widget._moves || !_appShown || !TickerMode.valuesOf(context).enabled) {
      _loop?.cancel();
      _loop = null;
      return;
    }
    _loop ??= Timer.periodic(
      const Duration(microseconds: Duration.microsecondsPerSecond ~/ _stepsPerSecond),
      (_) => _seconds.value += 1 / _stepsPerSecond,
    );
  }

  @override
  void dispose() {
    _loop?.cancel();
    _lifecycle.dispose();
    _seconds.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.primary;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return SizedBox.square(
      dimension: widget._slowRing + _RadarPainter.slowGrowth,
      child: Stack(alignment: Alignment.center, children: [
        Positioned.fill(
          child: RepaintBoundary(
            child: CustomPaint(
              painter: _RadarPainter(_seconds,
                  color: color,
                  discAlpha: isDark ? 0.15 : 0.08,
                  slowRing: widget._slowRing,
                  fastRing: widget._fastRing,
                  disc: widget._disc,
                  sweeps: widget.searching),
            ),
          ),
        ),
        RepaintBoundary(
          child: Icon(
            widget._moves
                ? Icons.wifi_tethering_rounded
                : ApexIcons.startFailed,
            size: widget._icon,
            color: color,
          ),
        ),
      ]),
    );
  }
}

class _RadarPainter extends CustomPainter {
  _RadarPainter(this.seconds,
      {required this.color,
      required this.discAlpha,
      required this.slowRing,
      required this.fastRing,
      required this.disc,
      required this.sweeps})
      : super(repaint: seconds);

  static const slowGrowth = 40.0;
  static const _fastGrowth = 30.0;

  final ValueNotifier<double> seconds;
  final Color color;
  final double discAlpha;
  final double slowRing;
  final double fastRing;
  final double disc;
  final bool sweeps;

  late final _sweep = Paint()
    ..shader = SweepGradient(
      colors: [color.withValues(alpha: 0.0), color.withValues(alpha: 0.5)],
      stops: const [0.7, 1.0],
    ).createShader(Rect.fromCircle(center: Offset.zero, radius: disc / 2));

  /// 0 to 1 and back, [each] seconds a way.
  double _pulse(double each) {
    final t = seconds.value / each % 2;
    return t < 1 ? t : 2 - t;
  }

  void _ring(Canvas canvas, double pulse, double size, double growth,
          double alpha, double fade) =>
      canvas.drawCircle(
          Offset.zero,
          (size + pulse * growth) / 2 - 0.75,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5
            ..color = color.withValues(alpha: alpha - pulse * fade));

  @override
  void paint(Canvas canvas, Size size) {
    canvas.translate(size.width / 2, size.height / 2);
    _ring(canvas, _pulse(1.8), slowRing, slowGrowth, 0.15, 0.12);
    _ring(canvas, _pulse(1.2), fastRing, _fastGrowth, 0.25, 0.2);
    canvas.drawCircle(Offset.zero, disc / 2,
        Paint()..color = color.withValues(alpha: discAlpha));
    if (sweeps) {
      canvas
        ..rotate(seconds.value / 3 * 2 * pi)
        ..drawCircle(Offset.zero, disc / 2, _sweep);
    }
  }

  @override
  bool shouldRepaint(_RadarPainter old) =>
      old.color != color || old.discAlpha != discAlpha || old.sweeps != sweeps;
}
