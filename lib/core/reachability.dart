import 'dart:async';

/// Devices heard on the network that a send could not reach (owner decision,
/// 2026-12-14): hearing a device is not reaching it. A device stays here
/// until a send reaches it, or a quiet connection to its port succeeds; the
/// check runs every [every] only while one device is here.
class Reachability {
  Reachability({
    required this.onChange,
    required this.address,
    required Future<bool> Function(String ip, int port) probe,
    this.every = const Duration(seconds: 10),
  }) : _probe = probe;

  final void Function() onChange;

  /// Where the device is heard now; null once it is gone from the list.
  final ({String ip, int port})? Function(String id) address;
  final Future<bool> Function(String ip, int port) _probe;
  final Duration every;

  final _lost = <String>{};
  Timer? _timer;

  /// A slow round (three seconds a device) does not overlap the next.
  bool _checking = false;

  bool isLost(String id) => _lost.contains(id);

  void lost(String id) {
    _lost.add(id);
    _timer ??= Timer.periodic(every, (_) => _checkAll());
    onChange();
  }

  void reached(String id) {
    if (_lost.remove(id)) {
      _stopIfEmpty();
      onChange();
    }
  }

  Future<void> _checkAll() async {
    if (_checking) {
      return;
    }
    _checking = true;
    for (final id in List.of(_lost)) {
      final at = address(id);
      if (at == null) {
        _lost.remove(id);
        continue;
      }
      if (await _probe(at.ip, at.port)) {
        _lost.remove(id);
        onChange();
      }
    }
    _checking = false;
    _stopIfEmpty();
  }

  void clear() {
    _lost.clear();
    _stopIfEmpty();
  }

  void _stopIfEmpty() {
    if (_lost.isEmpty) {
      _timer?.cancel();
      _timer = null;
    }
  }

}
