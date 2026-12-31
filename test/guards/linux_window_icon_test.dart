import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// On Wayland a window carries no icon of its own: the desktop finds it through
/// the .desktop file named after the window's application id. Under any other
/// name KDE shows the Wayland logo instead.
void main() {
  test('the Linux desktop file is named after the application id', () {
    final id = RegExp(r'set\(APPLICATION_ID "([^"]+)"\)')
        .firstMatch(File('linux/CMakeLists.txt').readAsStringSync())!
        .group(1)!;

    final desktop = File('packaging/fedora/$id.desktop');
    expect(desktop.existsSync(), isTrue, reason: '${desktop.path} is missing');

    // Git on Windows checks the file out with CRLF.
    final spec = File('packaging/fedora/apexsender.spec')
        .readAsStringSync()
        .replaceAll('\r\n', '\n');
    expect(spec, contains('%{buildroot}%{_datadir}/applications/$id.desktop'));
    expect(spec, contains('\n%{_datadir}/applications/$id.desktop\n'));

    final icon = RegExp(r'^Icon=(.+)$', multiLine: true)
        .firstMatch(desktop.readAsStringSync())!
        .group(1)!;
    expect(spec, contains('/apps/$icon.png\n'));
  });
}
