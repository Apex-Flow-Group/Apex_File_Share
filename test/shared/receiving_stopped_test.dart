import 'package:apex_file_share/l10n/app_delegates.dart';
import 'package:apex_file_share/l10n/generated/app_localizations.dart';
import 'package:apex_file_share/mobile/widgets/tabs/receive_tab.dart';
import 'package:apex_file_share/mobile/widgets/tabs/send_tab.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// Stopped from the phone's notice over the open app: both tabs say it is
/// off, not that it is starting, and start it again.
void main() {
  final ar = lookupAppLocalizations(const Locale('ar'));

  final words = {
    'send': (ar.receivingAndSearchStopped, ar.startReceivingAndSearch),
    'receive': (ar.receivingStopped, ar.startReceiving),
  };
  final tabs = <String, Widget Function(VoidCallback)>{
    'send': (start) => SendTab(
        devices: const [],
        pinnedDevices: const [],
        isRunning: false,
        startFailed: false,
        stopped: true,
        onRetry: start,
        isPinned: (_) => false,
        onPin: (_) async {},
        onUnpin: (_) async {}),
    'receive': (start) => ReceiveTab(
        localDevice: null, isRunning: false, startFailed: false, stopped: true, onRetry: start),
  };

  for (final MapEntry(key: name, value: tab) in tabs.entries) {
    testWidgets('$name: says receiving is off, and starts it', (tester) async {
      var starts = 0;
      await tester.pumpWidget(MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: tab(() => starts++)),
      ));
      await tester.pump();
      expect(find.text(words[name]!.$1), findsOneWidget);
      expect(find.text(ar.starting), findsNothing);
      await tester.tap(find.text(words[name]!.$2));
      expect(starts, 1);
    });
  }
}
