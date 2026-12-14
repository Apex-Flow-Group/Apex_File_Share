@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// Android compiles Kotlin regexes with ICU, not the JVM engine: ICU rejects
// these, so a JVM unit test passes while the app dies on the phone. A file
// shared from Sinan Note crashed the app this way, on (?U) in SafeFileName.kt.
const _androidRejects = ['(?U)', 'UNICODE_CHARACTER_CLASS'];

void main() {
  test('no Kotlin regex uses a flag that Android cannot compile', () {
    final sources = Directory('android/app/src')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.kt'));
    expect(sources, isNotEmpty);

    final found = <String>[];
    for (final file in sources) {
      final lines = file.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final code = lines[i].split('//').first;
        for (final flag in _androidRejects) {
          if (code.contains(flag)) {
            found.add('${file.path}:${i + 1} $flag');
          }
        }
      }
    }
    expect(found, isEmpty);
  });
}
