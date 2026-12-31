/// One question to the user at a time, shared by every door (files, chat,
/// shared folder). Others are refused as busy, so dialogs never pile up and a
/// new one cannot appear under the finger that is about to press Accept.
class OneQuestion {
  bool _busy = false;
  String? _asking;

  final _clock = Stopwatch()..start();

  /// From a withdrawal: the finger may already be on its way.
  static const _pause = Duration(seconds: 1);
  Duration? _withdrawnAt;

  /// A device that keeps asking and taking it back would keep the others from
  /// being asked. Counted for each, so that two cannot take turns.
  final _withdrawals = <String, ({int inARow, Duration last})>{};
  static const _withdrawalsAllowed = 3;
  static const _refusedFor = Duration(minutes: 1);

  /// False when another question is already waiting for the user. [from] is
  /// the device that asks, by what it cannot choose freely.
  bool take([String? from]) {
    final now = _clock.elapsed;
    final withdrawnAt = _withdrawnAt;
    if (_busy || withdrawnAt != null && now - withdrawnAt < _pause) {
      return false;
    }
    _withdrawals.removeWhere((_, w) => now - w.last >= _refusedFor);
    if ((_withdrawals[from]?.inARow ?? 0) >= _withdrawalsAllowed) {
      return false;
    }
    _asking = from;
    _busy = true;
    return true;
  }

  /// [withdrawn] when the asking device took it back, not the user answered.
  void release({bool withdrawn = false}) {
    _busy = false;
    final from = _asking;
    if (!withdrawn) {
      _withdrawals.remove(from);
      return;
    }
    final now = _withdrawnAt = _clock.elapsed;
    if (from != null) {
      _withdrawals[from] = (inARow: (_withdrawals[from]?.inARow ?? 0) + 1, last: now);
    }
  }
}
