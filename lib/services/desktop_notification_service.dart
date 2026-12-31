import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:local_notifier/local_notifier.dart';

import '../l10n/generated/app_localizations.dart';
import 'system_notice.dart';

/// The notices of Windows and Linux; [SystemNotices] decides what is told.
class DesktopNotificationService {
  static final DesktopNotificationService _instance =
      DesktopNotificationService._();
  static DesktopNotificationService get instance => _instance;
  DesktopNotificationService._();

  static bool get _isDesktop =>
      !kIsWeb && (Platform.isWindows || Platform.isLinux);

  final _shown = <String, LocalNotification>{};

  Future<void> initialize() async {
    if (_isDesktop) {
      await localNotifier.setup(appName: 'Apex Transfer');
    }
  }

  /// One notice per batch: the file's name, or how many came.
  static String receivedBody(
          AppLocalizations l10n, String fileName, int count, String fromDevice) =>
      l10n.notifFromDevice(count > 1 ? l10n.clipboardFileCount(count) : fileName, fromDevice);

  /// Linux reads the body as markup, and names in it come from other devices.
  @visibleForTesting
  static String linuxBody(String body) =>
      const HtmlEscape(HtmlEscapeMode.element).convert(body);

  Future<void> show(SystemNotice n, void Function(NoticePress) onPress, {bool silent = false}) async {
    final linux = Platform.isLinux;
    final buttons = [
      // On Linux a press on the notice itself is the action named "default",
      // which is not drawn as a button.
      if (linux) (NoticePress.open, 'default'),
      if (n.reject != null) (NoticePress.reject, n.reject!),
      if (n.accept != null) (NoticePress.accept, n.accept!),
    ];
    final notice = LocalNotification(
      title: n.title,
      body: linux ? linuxBody(n.body) : n.body,
      silent: silent,
      actions: [for (final (_, text) in buttons) LocalNotificationAction(text: text)],
    )
      ..onClick = (() => onPress(NoticePress.open))
      ..onClickAction = ((i) => onPress(buttons[i].$1));
    await close(n.id);
    _shown[n.id] = notice;
    await notice.show();
  }

  Future<void> close(String id) async {
    await _shown.remove(id)?.close();
  }
}
