import 'dart:ui';

import 'package:apex_file_share/l10n/generated/app_localizations.dart';
import 'package:apex_file_share/services/transfer_progress_service.dart';
import 'package:flutter_test/flutter_test.dart';

/// The notice says how many files are saved, so the user knows what to ask
/// for again (owner decision).
void main() {
  test('a file that came and was not saved is not counted', () async {
    final service = TransferProgressService();
    final notice = service.brokenOffReceives.first;
    service.startReceive(senderDeviceName: 'PC', totalFiles: 5)
      ..nextFile()
      ..nextFile(saved: false)
      ..nextFile()
      ..breakOff();
    expect(await notice, (sender: 'PC', saved: 2, total: 5));
  });

  test('the words fit the count', () async {
    final ar = await AppLocalizations.delegate.load(const Locale('ar'));
    expect(ar.receiveBrokenOffFrom(3, 5, 'هاتف أحمد'), 'حُفظ 3 من 5 ملفات من هاتف أحمد');
    expect(ar.receiveBrokenOffFrom(1, 2, 'هاتف أحمد'), 'حُفظ ملف واحد من ملفين من هاتف أحمد');
    expect(ar.receiveBrokenOffFrom(3, 12, 'هاتف أحمد'), 'حُفظ 3 من 12 ملفاً من هاتف أحمد');
    expect(ar.receiveBrokenOffFrom(0, 1, 'هاتف أحمد'), 'لم يُحفظ أي ملف من هاتف أحمد');
    final en = await AppLocalizations.delegate.load(const Locale('en'));
    expect(en.receiveBrokenOffFrom(3, 5, 'PC'), 'Saved 3 of 5 files from PC');
  });
}
