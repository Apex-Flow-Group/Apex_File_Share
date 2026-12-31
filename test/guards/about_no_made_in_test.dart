@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// The owner removed the "Made in the Arab World" line from every build
// (2026-12-14).
void main() {
  test('no "Made in the Arab World" line in the app or its translations', () {
    final files = [
      'lib/screens/about_screen.dart',
      'lib/l10n/app_ar.arb',
      'lib/l10n/app_en.arb',
    ];
    for (final path in files) {
      final src = File(path).readAsStringSync();
      expect(src, isNot(contains('madeInArabWorld')), reason: path);
      expect(src, isNot(contains('Arab World')), reason: path);
      expect(src, isNot(contains('العالم العربي')), reason: path);
    }
  });
}
