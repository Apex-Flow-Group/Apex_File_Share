import 'package:apex_file_share/core/core_models.dart';
import 'package:apex_file_share/features/chat/logic/chat_key.dart';
import 'package:apex_file_share/features/send/data/send_http.dart' show SendOutcome;
import 'package:apex_file_share/l10n/generated/app_localizations.dart';
import 'package:apex_file_share/models/device.dart';
import 'package:apex_file_share/services/desktop_notification_service.dart';
import 'package:apex_file_share/services/system_notices.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_notifier/local_notifier.dart';

/// Told by the system while another window has the user, by the app's own
/// cards while it is in front, and never by both.
void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;
  const notifier = MethodChannel('local_notifier');
  final ar = lookupAppLocalizations(const Locale('ar'));
  final notices = SystemNotices.instance;
  final calls = <MethodCall>[];
  final presented = <String>[];

  List<Map> shown() =>
      [for (final c in calls) if (c.method == 'notify') c.arguments as Map];

  Future<void> native(String method, Map args) => messenger.handlePlatformMessage(
      'local_notifier', const StandardMethodCodec().encodeMethodCall(MethodCall(method, args)), (_) {});

  void state(AppLifecycleState s) {
    binding.handleAppLifecycleStateChanged(s);
  }

  /// Presses the button [text] of the last notice, as the system reports it.
  Future<void> press(String text) async {
    final n = shown().last;
    final i = (n['actions'] as List).indexWhere((a) => (a as Map)['text'] == text);
    expect(i, isNot(-1), reason: '$text is not on ${n['actions']}');
    await native('onLocalNotificationClickAction',
        {'notificationId': n['identifier'], 'actionIndex': i});
  }

  ConnectionRequest request(List<bool> answers, {bool keyChanged = false}) => ConnectionRequest(
        device: const Device(id: 'x', name: 'هاتف أحمد', type: 'phone', ip: '192.168.1.31'),
        fileName: 'a.pdf',
        fileCount: 3,
        keyChanged: keyChanged,
        onResponse: answers.add,
      );

  setUpAll(() async {
    messenger.setMockMethodCallHandler(notifier, (c) async {
      calls.add(c);
      return true;
    });
    messenger.setMockMethodCallHandler(const MethodChannel('com.apex.core/window'), (c) async {
      presented.add(c.method);
      return null;
    });
    await notices.initialize();
    expect(localNotifier, isNotNull);
  });

  setUp(() {
    state(AppLifecycleState.resumed);
    calls.clear();
    presented.clear();
  });

  test('in front: the system tells nothing', () async {
    await notices.message(const ChatKey('k'), 'PC');
    await notices.request(request([]));
    await notices.sendEnded(SendOutcome.sent, ['a.pdf']);
    expect(shown(), isEmpty);
  });

  test('another window has the user: the system tells it, without the words', () async {
    state(AppLifecycleState.inactive);
    await notices.message(const ChatKey('k'), 'PC');
    expect(shown().single['title'], ar.chatNewMessage('PC'));
    expect(shown().single['body'], ar.notifOpenToRead);
  });

  test('a second message rings no second time, and rings again after a visit to the app', () async {
    state(AppLifecycleState.inactive);
    await notices.message(const ChatKey('k'), 'PC');
    await notices.message(const ChatKey('k'), 'PC');
    expect(shown(), hasLength(1));
    state(AppLifecycleState.resumed);
    state(AppLifecycleState.inactive);
    await notices.message(const ChatKey('k'), 'PC');
    expect(shown(), hasLength(2));
  });

  test('back in the app, what was told goes', () async {
    state(AppLifecycleState.inactive);
    await notices.message(const ChatKey('k'), 'PC');
    state(AppLifecycleState.resumed);
    await pumpEventQueue();
    expect(calls.last.method, 'close');
    expect((calls.last.arguments as Map)['identifier'], shown().single['identifier']);
  });

  test('a press on a message opens its chat, in front', () async {
    final opened = <ChatKey>[];
    notices.openChat = opened.add;
    addTearDown(() => notices.openChat = null);
    state(AppLifecycleState.inactive);
    await notices.message(const ChatKey('k'), 'PC');
    await press('default');
    expect(opened, [const ChatKey('k')]);
    expect(presented, ['present']);
  }, testOn: 'linux');

  test('accept and reject answer the request, once each', () async {
    state(AppLifecycleState.inactive);
    for (final (word, answer) in [(ar.accept, true), (ar.reject, false)]) {
      final answers = <bool>[];
      await notices.request(request(answers));
      await press(word);
      await press(word);
      expect(answers, [answer]);
    }
  });

  test('the notice shows the real address, and the asker gone takes it away', () async {
    state(AppLifecycleState.inactive);
    final r = request([]);
    await notices.request(r);
    expect(shown().single['body'], startsWith('192.168.1.31'),
        reason: 'a folded notice shows one line, and a name may hold another address');
    r.close();
    await pumpEventQueue();
    expect(calls.last.method, 'close');
  });

  test('a device with a new key cannot be accepted from the notice', () async {
    state(AppLifecycleState.inactive);
    await notices.request(request([], keyChanged: true));
    final words = [for (final a in shown().single['actions'] as List) (a as Map)['text']];
    expect(words, isNot(contains(ar.accept)));
    expect(words, contains(ar.reject));
    expect(shown().single['body'], allOf(contains(ar.requestNewKey), contains(ar.notifOpenToAccept)));
  });

  test('an asker over Nearby, without an address, is accepted in the app only', () async {
    state(AppLifecycleState.inactive);
    await notices.request(ConnectionRequest(
        device: const Device(id: 'n', name: 'Phone', type: 'phone'), fileName: 'a', onResponse: (_) {}));
    final words = [for (final a in shown().single['actions'] as List) (a as Map)['text']];
    expect(words, isNot(contains(ar.accept)));
  });

  test('a device asking without pause rings once', () async {
    state(AppLifecycleState.inactive);
    for (var i = 0; i < 5; i++) {
      await notices.request(request([]));
    }
    expect(shown(), hasLength(5));
    expect(shown().skip(1).map((n) => n['silent']), everyElement(isTrue));
  });

  test('a send the user cancelled is not told', () async {
    state(AppLifecycleState.inactive);
    await notices.sendEnded(SendOutcome.cancelled, ['a.pdf']);
    expect(shown(), isEmpty);
    await notices.sendEnded(SendOutcome.unreachable, ['a.pdf', 'b.pdf']);
    expect(shown().single['title'], ar.notifSendFailedTitle);
    expect(shown().single['body'], ar.clipboardFileCount(2));
  });

  test('a transfer the system would not show is told by the app, once, on return', () async {
    final cards = <String>[];
    notices.showInApp = (n) => cards.add('${n.title} ${n.failed}');
    messenger.setMockMethodCallHandler(notifier, (c) async => throw PlatformException(code: 'off'));
    addTearDown(() {
      notices.showInApp = null;
      messenger.setMockMethodCallHandler(notifier, (c) async {
        calls.add(c);
        return true;
      });
    });
    state(AppLifecycleState.inactive);
    await notices.sendEnded(SendOutcome.unreachable, ['a.pdf']);
    await notices.message(const ChatKey('k'), 'PC');
    expect(cards, isEmpty);
    state(AppLifecycleState.resumed);
    expect(cards, ['${ar.notifSendFailedTitle} true'], reason: 'a message has its badge already');
    state(AppLifecycleState.inactive);
    state(AppLifecycleState.resumed);
    expect(cards, hasLength(1));
  });

  test('an upload to the shared folder is told in the app while it is in front', () async {
    final cards = <String>[];
    notices.showInApp = (n) => cards.add(n.body);
    addTearDown(() => notices.showInApp = null);
    await notices.shareUpload('a.pdf', 'PC');
    expect(cards, [ar.notifFromDevice('a.pdf', 'PC')]);
    expect(shown(), isEmpty);
  });

  test("a device's name is not read as markup on Linux", () {
    expect(DesktopNotificationService.linuxBody('<a href="x">PC</a> & co'),
        isNot(contains('<')));
  });
}
