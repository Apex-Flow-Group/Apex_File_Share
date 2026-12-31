import 'dart:async';

import 'package:apex_file_share/shared/apex_bottom_sheet.dart';
import 'package:apex_file_share/shared/apex_snackbar.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// The app's message is a notification card: over an open sheet, the newest
/// above the ones before it, and it never takes the remote's focus.
void main() {
  late BuildContext page;

  Future<void> open(WidgetTester tester, {Size window = const Size(400, 860)}) {
    tester.view.physicalSize = window;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    return tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(builder: (context) {
          page = context;
          return Center(
              child: TextButton(
                  autofocus: true, onPressed: () {}, child: const Text('go')));
        }),
      ),
    ));
  }

  double top(WidgetTester tester, String text) =>
      tester.getTopLeft(find.text(text)).dy;

  testWidgets('it is seen over an open sheet', (tester) async {
    await open(tester);
    unawaited(ApexBottomSheet.show<void>(page,
        isScrollControlled: true, child: const SizedBox(height: 900)));
    await tester.pumpAndSettle();
    ApexSnackBar.info(page, 'Saved');
    await tester.pumpAndSettle();
    expect(find.text('Saved').hitTestable(), findsOneWidget);
  });

  testWidgets('a second message goes above the first, both seen',
      (tester) async {
    await open(tester);
    ApexSnackBar.success(page, 'first');
    await tester.pumpAndSettle();
    ApexSnackBar.error(page, 'second');
    await tester.pumpAndSettle();
    expect(top(tester, 'second'), lessThan(top(tester, 'first')));
  });

  testWidgets('no more than three, the oldest goes', (tester) async {
    await open(tester);
    for (final m in ['1', '2', '3', '4']) {
      ApexSnackBar.info(page, m);
    }
    await tester.pumpAndSettle();
    expect(find.text('1'), findsNothing);
    expect(find.text('4'), findsOneWidget);
  });

  testWidgets('the one pushed out goes with a movement, not at once',
      (tester) async {
    await open(tester);
    for (final m in ['1', '2', '3']) {
      ApexSnackBar.info(page, m);
    }
    await tester.pumpAndSettle();
    ApexSnackBar.info(page, '4');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('1'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.text('1'), findsNothing);
    expect(find.text('2'), findsOneWidget);
  });

  testWidgets('the same message again is one card that stays longer',
      (tester) async {
    await open(tester);
    ApexSnackBar.info(page, 'Copied');
    await tester.pump(const Duration(milliseconds: 1500));
    ApexSnackBar.info(page, 'Copied');
    await tester.pump(const Duration(milliseconds: 1500));
    expect(find.text('Copied'), findsOneWidget);
  });

  testWidgets('one shown again is the newest, and not the next to go',
      (tester) async {
    await open(tester);
    for (final m in ['1', '2', '3', '1', '4']) {
      ApexSnackBar.info(page, m);
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pumpAndSettle();
    expect(find.text('1'), findsOneWidget);
    expect(find.text('2'), findsNothing);
  });

  testWidgets('it goes by itself, and the next one still shows',
      (tester) async {
    await open(tester);
    ApexSnackBar.error(page, 'no');
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.text('no'), findsNothing);
    ApexSnackBar.error(page, 'again');
    await tester.pumpAndSettle();
    expect(find.text('again'), findsOneWidget);
  });

  testWidgets('a swipe up puts it away', (tester) async {
    await open(tester);
    ApexSnackBar.error(page, 'no');
    await tester.pumpAndSettle();
    await tester.fling(find.text('no'), const Offset(0, -80), 1000);
    await tester.pumpAndSettle();
    expect(find.text('no'), findsNothing);
  });

  testWidgets('the focus stays where the remote left it', (tester) async {
    await open(tester, window: const Size(960, 540));
    await tester.pumpAndSettle();
    final before = FocusManager.instance.primaryFocus;
    expect(before, isNotNull);
    ApexSnackBar.error(page, 'no');
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus, same(before));
  });

  testWidgets('the page under it is still pressed', (tester) async {
    await open(tester);
    ApexSnackBar.info(page, 'Saved');
    await tester.pumpAndSettle();
    expect(find.text('go').hitTestable(), findsOneWidget);
  });
}
