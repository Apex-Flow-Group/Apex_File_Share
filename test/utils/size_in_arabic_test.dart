
import 'package:apex_file_share/models/transfer_progress.dart';
import 'package:apex_file_share/utils/file_utils.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

/// Whether [first] is drawn to the left of [second] in an Arabic line.
bool drawnBefore(String line, String first, String second) {
  final painter = TextPainter(text: TextSpan(text: line), textDirection: TextDirection.rtl)..layout();
  double left(String part) {
    final at = line.indexOf(part);
    return painter
        .getBoxesForSelection(TextSelection(baseOffset: at, extentOffset: at + part.length))
        .map((b) => b.left)
        .reduce((a, b) => a < b ? a : b);
  }

  return left(first) < left(second);
}

void main() {
  test('a size and a speed read number first in an Arabic line', () {
    expect(drawnBefore('38.1 MB', '38.1', 'MB'), isFalse, reason: 'the defect, so the check can see it');
    for (final bytes in [500, 40 * 1024, 40 * 1024 * 1024, 5 * 1024 * 1024 * 1024]) {
      final size = FileUtils.formatSize(bytes);
      final unit = RegExp('[KMG]?B').stringMatch(size)!;
      final number = RegExp(r'[\d.]+').stringMatch(size)!;
      expect(drawnBefore(size, number, unit), isTrue, reason: size);
      expect(drawnBefore('الحجم: $size', number, unit), isTrue, reason: size);
    }
    final speed = TransferProgress(
            fileName: 'a',
            totalBytes: 9,
            transferredBytes: 40 * 1024 * 1024,
            status: TransferStatus.transferring,
            startTime: DateTime.now().subtract(const Duration(seconds: 4)))
        .speedFormatted;
    expect(drawnBefore(speed, '10.0', 'MB'), isTrue);
    expect(drawnBefore(speed, 'MB', '/s'), isTrue);
  });
}
