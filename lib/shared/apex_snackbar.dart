import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'apex_colors.dart';
import 'apex_icons.dart';

/// The app's one short message, drawn like a system notification: a card at the
/// top with an icon and the text, the newest above the ones before it.
///
/// It is on the root overlay, not Material's snackbar: that one is drawn in
/// the page, so an open sheet covered it (the device name saved from the
/// settings sheet), and a second message waited for the first to end.
class ApexSnackBar {
  ApexSnackBar._();

  static void success(BuildContext context, String message,
          {Duration duration = const Duration(seconds: 2)}) =>
      _show(context, _Kind.success, message, duration);

  static void error(BuildContext context, String message) =>
      _show(context, _Kind.error, message, const Duration(seconds: 3));

  static void info(BuildContext context, String message) =>
      _show(context, _Kind.info, message, const Duration(seconds: 2));

  /// The outcome of an action, good or bad.
  static void result(
    BuildContext context, {
    required bool ok,
    required String successMessage,
    required String failMessage,
  }) {
    if (ok) {
      success(context, successMessage);
    } else {
      error(context, failMessage);
    }
  }

  static final _stacks = Expando<_NoticeStack>();

  static void _show(
      BuildContext context, _Kind kind, String message, Duration duration) {
    final overlay = Overlay.of(context, rootOverlay: true);
    (_stacks[overlay] ??= _NoticeStack(overlay)).add(kind, message, duration);
  }
}

enum _Kind { success, error, info }

class _Notice {
  _Notice(this.kind, this.message, this.duration);

  final _Kind kind;
  final String message;
  final Duration duration;

  /// How many times it was asked for while on screen: the same message again
  /// stays longer, it is not drawn twice.
  int times = 1;

  /// Pushed out by newer ones: it goes as it does when its time ends.
  bool leaving = false;
}

class _NoticeStack extends ChangeNotifier {
  _NoticeStack(this._overlay);

  /// More than this covers the page on a phone.
  static const _most = 3;

  final OverlayState _overlay;
  final List<_Notice> notices = [];
  OverlayEntry? _entry;

  void add(_Kind kind, String message, Duration duration) {
    final shown = notices
        .where((n) => !n.leaving && n.kind == kind && n.message == message)
        .firstOrNull;
    if (shown != null) {
      shown.times++;
      // The newest is on top, and the last to be pushed out.
      notices
        ..remove(shown)
        ..insert(0, shown);
    } else {
      notices.insert(0, _Notice(kind, message, duration));
      for (final old in notices.skip(_most)) {
        old.leaving = true;
      }
    }
    if (_entry == null) {
      _entry = OverlayEntry(builder: (_) => _NoticeColumn(this));
      _overlay.insert(_entry!);
    }
    notifyListeners();
  }

  void remove(_Notice notice) {
    notices.remove(notice);
    notifyListeners();
    if (notices.isEmpty) {
      _entry?.remove();
      _entry?.dispose();
      _entry = null;
    }
  }
}

class _NoticeColumn extends StatelessWidget {
  const _NoticeColumn(this.stack);

  final _NoticeStack stack;

  static const _margin = 12.0;
  static const _wideWidth = 440.0;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final wide = media.size.width >= 600;
    return Align(
      alignment: Alignment.topCenter,
      child: Padding(
        padding: EdgeInsets.only(
            top: media.viewPadding.top + (wide ? 2 * _margin : _margin)),
        // The remote and the keyboard stay where they are.
        child: ExcludeFocus(
          child: SizedBox(
            width: math.min(_wideWidth, media.size.width - 2 * _margin),
            child: ListenableBuilder(
              listenable: stack,
              builder: (context, _) => Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final n in stack.notices)
                    _NoticeCard(
                      key: ObjectKey(n),
                      notice: n,
                      times: n.times,
                      leaving: n.leaving,
                      onGone: () => stack.remove(n),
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

class _NoticeCard extends StatefulWidget {
  const _NoticeCard({
    required this.notice,
    required this.times,
    required this.leaving,
    required this.onGone,
    super.key,
  });

  final _Notice notice;
  final int times;
  final bool leaving;
  final VoidCallback onGone;

  @override
  State<_NoticeCard> createState() => _NoticeCardState();
}

class _NoticeCardState extends State<_NoticeCard>
    with SingleTickerProviderStateMixin {
  late final _motion =
      AnimationController(vsync: this, duration: Durations.medium2);
  late final _shown =
      CurvedAnimation(parent: _motion, curve: Easing.emphasizedDecelerate);
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _motion.addStatusListener((status) {
      if (status == AnimationStatus.dismissed) {
        widget.onGone();
      }
    });
    if (widget.leaving) {
      // Pushed out before it was ever drawn: four in one frame.
      scheduleMicrotask(widget.onGone);
    } else {
      _stay();
    }
  }

  @override
  void didUpdateWidget(_NoticeCard old) {
    super.didUpdateWidget(old);
    if (widget.leaving && !old.leaving) {
      _timer?.cancel();
      _motion.reverse();
    } else if (widget.times != old.times) {
      _stay();
    }
  }

  void _stay() {
    _motion.forward();
    _timer?.cancel();
    _timer = Timer(widget.notice.duration, _motion.reverse);
  }

  @override
  void dispose() {
    _timer?.cancel();
    _shown.dispose();
    _motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = ApexColors.of(context);
    final dark = c.brightness == Brightness.dark;
    // Each reads 3:1 on its circle: critical is too light for the light one.
    final (icon, tint, circle) = switch (widget.notice.kind) {
      _Kind.success => (ApexIcons.noticeSuccess, c.online, null),
      _Kind.error => (ApexIcons.noticeError, dark ? c.critical : c.danger, null),
      _Kind.info => (ApexIcons.noticeInfo, c.onCircle, c.circle),
    };
    // It opens its own room, so the cards under it move down with it.
    return AnimatedBuilder(
      animation: _shown,
      builder: (context, child) => Align(
        alignment: Alignment.bottomCenter,
        heightFactor: _shown.value,
        child: Opacity(opacity: _shown.value, child: child),
      ),
      child: Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Dismissible(
          key: ObjectKey(widget.notice),
          direction: DismissDirection.up,
          resizeDuration: null,
          onDismissed: (_) => widget.onGone(),
          child: Semantics(
            container: true,
            liveRegion: true,
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(20),
                boxShadow: [
                  BoxShadow(
                    color: c.shadow.withValues(alpha: dark ? 0.5 : 0.16),
                    blurRadius: 24,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              child: Material(
                color: c.floating,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(20),
                  side: BorderSide(color: c.capsuleBorder),
                ),
                child: Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(12, 12, 16, 12),
                  child: Row(children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                          color: circle ?? tint.withValues(alpha: 0.18),
                          shape: BoxShape.circle),
                      child: Icon(icon, size: 22, color: tint),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        widget.notice.message,
                        style: TextStyle(
                          color: c.text,
                          fontSize: MediaQuery.sizeOf(context).width < 600 ? 14 : 15,
                          height: 1.4,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ]),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
