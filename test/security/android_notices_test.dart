@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// MainActivity is exported: a press must be known by its random token, and
/// nothing else of the notices may be reached by another app.
void main() {
  const src = 'android/app/src/main';
  final manifest = File('$src/AndroidManifest.xml').readAsStringSync();
  final notices =
      File('$src/kotlin/com/apexflow/tools/transfer/Notices.kt').readAsStringSync();
  final activity =
      File('$src/kotlin/com/apexflow/tools/transfer/MainActivity.kt').readAsStringSync();

  for (final name in ['.ReceivingService', '.NoticeReceiver']) {
    test('$name is not exported', () {
      final tag = RegExp('<(service|receiver)\\s[^>]*android:name="${RegExp.escape(name)}"[^>]*>')
          .firstMatch(manifest)
          ?.group(0);
      expect(tag, isNotNull);
      expect(tag, contains('android:exported="false"'));
    });
  }

  test('the activity hands on a token, never an answer', () {
    final reads = RegExp(r'get\w*Extra\(([^,)]*)')
        .allMatches(activity)
        .map((m) => m.group(1)!.trim())
        .toSet();
    expect(reads, {'Notices.EXTRA_TOKEN', 'Intent.EXTRA_STREAM'});
  });

  test('tokens are random, and pending intents cannot be changed', () {
    expect(notices, contains('UUID.randomUUID()'));
    final intents = RegExp(r'PendingIntent\.get\w+\([^\n]*').allMatches(notices).toList();
    expect(intents, hasLength(2));
    for (final m in intents) {
      expect(m.group(0), contains('FLAG_IMMUTABLE'));
    }
  });

  test('accepting asks to unlock the phone', () {
    expect(notices, matches(RegExp(r'opens\(app, id, "accept"\)\)\s*\.setAuthenticationRequired\(true\)')));
  });

  test('Back leaves the app while it receives, and does not end it', () {
    expect(activity, matches(RegExp(r'popSystemNavigator\(\): Boolean \{\s*if \(!ReceivingService\.isOn\) return false\s*return moveTaskToBack\(true\)')));
    expect(activity, contains('registerOnBackInvokedCallback'));
  });
}
