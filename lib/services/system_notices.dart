import 'dart:async';

import 'package:flutter/widgets.dart';

import '../core/core_models.dart';
import '../core/protocol/transfer_rules.dart';
import '../features/chat/logic/chat_key.dart';
import '../features/send/data/send_http.dart' show SendOutcome;
import '../features/send/send_notice.dart';
import '../l10n/generated/app_localizations.dart';
import '../platform/android_notices.dart';
import '../platform/present_window.dart';
import '../utils/apex_logger.dart';
import '../utils/platform_detector.dart';
import 'desktop_notification_service.dart';
import 'system_notice.dart';
import 'transfer_progress_service.dart';

/// What happened while the user was not looking at the app, told by the
/// system itself: the phone's shade, or the desktop's notices. While the app
/// is in front its own cards and sheets tell the same, so nothing is told
/// twice (owner decision). The TV shows its own cards alone: Android TV has
/// no shade for an app's notices.
class SystemNotices with WidgetsBindingObserver {
  SystemNotices._();
  static final instance = SystemNotices._();

  final _android = AndroidNotices();
  final _shown = <String, SystemNotice>{};

  /// Transfers the system did not take (the user turned its notices off), told
  /// by the app when the user is back: a failed receive is never left unsaid.
  /// The last ones only, as many as the app shows at once.
  final _missed = <SystemNotice>[];
  static const _missedKept = 3;

  /// The app's own card, while it is in front.
  void Function(SystemNotice)? showInApp;

  /// Null until the first change: the app opens in front.
  AppLifecycleState? _state;

  bool get _onPhone => PlatformDetector.instance.isMobile;
  bool get _onDesktop => PlatformDetector.instance.isDesktop;

  /// Opens the chat a notice is about, set by the home screen.
  void Function(ChatKey key)? openChat;

  /// The user pressed "stop receiving" in the phone's shade.
  void Function()? onStopReceiving;

  Locale _locale = const Locale('ar');

  /// The language the app shows now; the app sets it (main.dart).
  set locale(Locale value) {
    if (value == _locale) {
      return;
    }
    _locale = value;
    if (_receiving) {
      unawaited(startReceiving());
    }
  }

  AppLocalizations get _l10n => lookupAppLocalizations(_locale);

  Future<void> initialize() async {
    WidgetsBinding.instance.addObserver(this);
    if (_onPhone) {
      _android.listen(_pressed);
      TransferProgressService()
          .progressStream
          .listen((_) => _keepAwake(TransferProgressService().isTransferring));
    }
    await DesktopNotificationService.instance.initialize();
  }

  DateTime? _awakeSince;

  /// The phone's processor stays up while files move, told again each minute:
  /// the lock ends by itself if the last word is lost.
  void _keepAwake(bool on) {
    final since = _awakeSince;
    if (on ? since != null && DateTime.now().difference(since) < const Duration(minutes: 1) : since == null) {
      return;
    }
    _awakeSince = on ? DateTime.now() : null;
    unawaited(_try(() => _android.transferring(on)));
  }

  /// The user is not looking at the app, on a system that has notices.
  bool get away {
    if (!(_onPhone || _onDesktop)) {
      return false;
    }
    return switch (_state) {
      null || AppLifecycleState.resumed => false,
      // A phone still shows the app under the pulled shade; on a desktop
      // another window has the user.
      AppLifecycleState.inactive => _onDesktop,
      _ => true,
    };
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _state = state;
    if (state == AppLifecycleState.resumed) {
      for (final n in _missed) {
        showInApp?.call(n);
      }
      _missed.clear();
      for (final id in [..._shown.keys]) {
        unawaited(_cancel(id));
      }
    }
  }

  // ─── What is told ──────────────────────────────────────────────────────────

  /// One notice per batch: the file's name, or how many came.
  Future<void> received(FileReceivedEvent e, {void Function()? onOpen}) => _tell(SystemNotice(
        // The sender's next batch takes its place: one line per device.
        id: 'received:${e.fromFingerprint ?? e.fromDevice}',
        kind: NoticeKind.transfers,
        title: _l10n.notifFileReceivedTitle,
        body: DesktopNotificationService.receivedBody(_l10n, e.fileName, e.batchTotal, e.fromDevice),
        onOpen: onOpen,
      ));

  Future<void> brokenOff(BrokenOffReceive b) => _tell(SystemNotice(
        id: 'broken:${b.sender}',
        kind: NoticeKind.transfers,
        title: _l10n.receiveBrokenOff,
        body: _l10n.receiveBrokenOffFrom(b.saved, b.total, b.sender),
        failed: true,
      ));

  /// Who wrote, never what: it may be a password, and others see the screen
  /// (owner decision).
  ///
  /// One that is still up says the same of the next message, so a device
  /// writing without pause rings once per [_ringEvery]. After that it rings
  /// again: the user may have swept the first one away.
  Future<void> message(ChatKey key, String name) async {
    final id = 'chat:${key.fingerprint}';
    final last = _rang[key];
    final now = DateTime.now();
    if (_shown.containsKey(id) && last != null && now.difference(last) < _ringEvery) {
      return;
    }
    if (away) {
      _rang[key] = now;
    }
    await _tell(SystemNotice(
      id: id,
      kind: NoticeKind.messages,
      title: _l10n.chatNewMessage(name),
      body: _l10n.notifOpenToRead,
      onOpen: () => openChat?.call(key),
    ));
  }

  static const _kindRingsEvery = Duration(seconds: 10);
  final _rangKind = <NoticeKind, DateTime>{};

  static const _ringEvery = Duration(seconds: 30);
  final _rang = <ChatKey, DateTime>{};

  /// How a send ended; nothing when the user cancelled it, who knows.
  Future<void> sendEnded(SendOutcome outcome, List<String> names, {ChatKey? chat}) async {
    final title = switch (sendNoticeFor(outcome)) {
      SendNotice.sent => _l10n.notifSentTitle,
      SendNotice.declined => _l10n.sendDeclined,
      SendNotice.failed => _l10n.notifSendFailedTitle,
      null => null,
    };
    if (title == null || names.isEmpty) {
      return;
    }
    await _tell(SystemNotice(
      id: 'sent:${chat?.fingerprint}:${names.first}',
      kind: NoticeKind.transfers,
      title: title,
      body: names.length == 1 ? names.first : _l10n.clipboardFileCount(names.length),
      failed: sendNoticeFor(outcome) != SendNotice.sent,
      onOpen: chat == null ? null : () => openChat?.call(chat),
    ));
  }

  Future<void> shareUpload(String fileName, String fromDevice) async {
    final n = SystemNotice(
      id: 'upload:$fileName',
      kind: NoticeKind.transfers,
      title: _l10n.notifShareUploadTitle,
      body: _l10n.notifFromDevice(fileName, fromDevice),
    );
    if (away) {
      await _tell(n);
    } else {
      showInApp?.call(n);
    }
  }

  /// The same question the app's sheet asks, and it goes when that one does.
  Future<void> request(ConnectionRequest r) async {
    if (r.isClosed || !away) {
      return;
    }
    final (title, question) = switch (r.kind) {
      RequestKind.connect => (_l10n.connectionRequest, _l10n.acceptConnection),
      RequestKind.shareFolder => (
          _l10n.shareAccessTitle,
          r.allowsUploads ? _l10n.shareAccessDownloadUpload : _l10n.shareAccessDownload
        ),
      RequestKind.files => (_l10n.incomingFilesTitle, _l10n.receiveFilesQuestion(r.fileCount)),
      RequestKind.chat => (_l10n.chatRequestTitle, _l10n.chatRequestQuestion),
    };
    final address = r.device.ip;
    // Over Nearby there is no address to know the asker by, and a new key has
    // its warning in the app; a folded notice may not show a second line.
    final inAppOnly = r.keyChanged || address.isEmpty;
    final id = 'request:${identityHashCode(r)}';
    unawaited(r.closed.then((_) => _cancel(id)));
    await _tell(SystemNotice(
      id: id,
      kind: NoticeKind.requests,
      title: title,
      // The connection's own address is first: a name may hold another one,
      // and be long enough to push the real one off the line.
      body: [
        [if (address.isNotEmpty) address, '${r.device.name}: $question'].join(' · '),
        if (r.kind == RequestKind.files && r.fileCount == 1) r.fileName,
        if (r.keyChanged) _l10n.requestNewKey,
        if (inAppOnly) _l10n.notifOpenToAccept,
      ].join('\n'),
      accept: inAppOnly ? null : _l10n.accept,
      reject: _l10n.reject,
      onAnswer: (accepted) => r.onResponse(accepted),
      timeout: TransferRules.decisionTimeout,
    ));
  }

  // ─── Receiving while the phone shows another app ───────────────────────────

  bool _receiving = false;

  /// Phone only; elsewhere the open window is enough.
  Future<void> startReceiving() async {
    if (!_onPhone) {
      return;
    }
    // One refused while the first is up leaves the first.
    _receiving |= await _try(() => _android.startReceiving(
              title: _l10n.notifReceivingTitle,
              body: _l10n.notifReceivingBody,
              stop: _l10n.notifReceivingStop,
              channelName: _l10n.notifReceivingChannel,
            )) ??
        false;
  }

  /// The user stopped receiving while a send of theirs goes on: the notice
  /// says so until it ends.
  Future<void> onlySending() async {
    _receiving = false;
    if (_onPhone) {
      await _try(() => _android.startReceiving(
          title: _l10n.notifOnlySendingTitle,
          body: _l10n.notifOnlySendingBody,
          channelName: _l10n.notifReceivingChannel));
    }
  }

  Future<void> stopReceiving() async {
    _receiving = false;
    if (_onPhone) {
      await _try(_android.stopReceiving);
    }
  }

  // ─── Showing ───────────────────────────────────────────────────────────────

  Future<void> _tell(SystemNotice n) async {
    if (!away) {
      return;
    }
    // A device asking or sending without pause shows, and rings but once in
    // a while, whatever names or keys it takes.
    final now = DateTime.now();
    final last = _rangKind[n.kind];
    final silent = last != null && now.difference(last) < _kindRingsEvery;
    if (!silent) {
      _rangKind[n.kind] = now;
    }
    _shown[n.id] = n;
    if (_onDesktop) {
      final shown = await _try(() async {
        await DesktopNotificationService.instance
            .show(n, (press) => _pressed(n.id, press), silent: silent);
        return true;
      });
      if (shown != true) {
        _miss(n);
        _shown.remove(n.id);
      }
      return;
    }
    final shown = await _try(() => _android.show(n,
        silent: silent,
        channelName: switch (n.kind) {
          NoticeKind.requests => _l10n.notifRequestsChannel,
          NoticeKind.messages => _l10n.notifMessagesChannel,
          NoticeKind.transfers => _l10n.notifTransfersChannel,
        }));
    if (shown != true) {
      _miss(n);
      _shown.remove(n.id);
    }
  }

  void _miss(SystemNotice n) {
    // A message has its badge, and a request its sheet.
    if (n.kind == NoticeKind.transfers) {
      _missed.add(n);
      if (_missed.length > _missedKept) {
        _missed.removeAt(0);
      }
    }
  }

  Future<void> _cancel(String id) async {
    if (_shown.remove(id) == null) {
      return;
    }
    await _try(() => _onDesktop
        ? DesktopNotificationService.instance.close(id)
        : _android.cancel(id));
  }

  void _pressed(String id, NoticePress press) {
    if (press == NoticePress.stop) {
      onStopReceiving?.call();
      return;
    }
    final n = _shown[id];
    if (press == NoticePress.accept || press == NoticePress.reject) {
      n?.onAnswer?.call(press == NoticePress.accept);
      unawaited(_cancel(id));
      return;
    }
    if (_onDesktop) {
      unawaited(presentWindow());
    }
    n?.onOpen?.call();
    unawaited(_cancel(id));
  }

  /// A notice that fails never stops the transfer it is about.
  Future<T?> _try<T>(Future<T> Function() call) async {
    try {
      return await call();
    } catch (e) {
      ApexLogger.instance.log('NOTICE', 'The system took no notice: $e', LogLevel.warning);
      return null;
    }
  }
}
