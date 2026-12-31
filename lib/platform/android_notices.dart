import 'package:flutter/services.dart';

import '../services/system_notice.dart';

/// Android's notices, drawn by Notices.kt, and the service that keeps the
/// phone receiving while the app is not in front.
class AndroidNotices {
  static const _channel = MethodChannel('com.apex.core/notices');

  void listen(void Function(String id, NoticePress press) onPress) {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'pressed') {
        final args = call.arguments as Map;
        onPress(args['id'] as String, NoticePress.values.byName(args['action'] as String));
      }
    });
  }

  /// False when the user turned these notices off.
  Future<bool> show(SystemNotice n, {required String channelName, required bool silent}) async =>
      await _channel.invokeMethod<bool>('show', {
        'id': n.id,
        'channel': n.kind.name,
        'channelName': channelName,
        'silent': silent,
        'loud': n.kind != NoticeKind.transfers,
        'title': n.title,
        'body': n.body,
        'accept': n.accept,
        'reject': n.reject,
        'timeoutMs': n.timeout?.inMilliseconds,
      }) ??
      false;

  Future<void> cancel(String id) => _channel.invokeMethod('cancel', {'id': id});

  Future<bool> startReceiving(
          {required String title,
          required String body,
          required String channelName,
          String? stop}) async =>
      await _channel.invokeMethod<bool>('startReceiving', {
        'channel': 'receiving',
        'channelName': channelName,
        'title': title,
        'body': body,
        'stop': stop,
      }) ??
      false;

  Future<void> stopReceiving() => _channel.invokeMethod('stopReceiving');

  Future<void> transferring(bool on) => _channel.invokeMethod('transferring', on);
}
