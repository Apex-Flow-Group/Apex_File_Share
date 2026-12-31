@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:apex_file_share/platform/desktop_update_service.dart';
import 'package:apex_file_share/services/transfer_progress_service.dart';
import 'package:flutter_test/flutter_test.dart';

// SHA-256 of the three bytes "abc".
const _abc = 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad';

Map<String, Object?> _latest({Object? exe, String app = 'transfer'}) => {
      'app': app,
      'releases': {'exe': exe},
    };

Map<String, Object?> _exe({Object? sha = _abc, Object? build = 2022, Object? size = 3}) => {
      'version': '0.1.0',
      'build': build,
      'min_build': build,
      'sha256': sha,
      'size': size,
      'uploaded_at': '2026-12-14T13:47:20Z',
    };

void main() {
  group('the server reply', () {
    test('a Windows build is read', () {
      final r = DesktopRelease.fromLatest(_latest(exe: _exe()))!;
      expect(r.version, '0.1.0');
      expect(r.build, 2022);
      expect(r.sha256, _abc);
      expect(r.size, 3);
    });

    test('no Windows build uploaded: nothing to offer', () {
      expect(DesktopRelease.fromLatest(_latest()), isNull);
    });

    test('a reply for another app is not taken', () {
      expect(DesktopRelease.fromLatest(_latest(app: 'pdf', exe: _exe())), isNull);
    });

    test('a reply that is not understood is not taken', () {
      expect(DesktopRelease.fromLatest('not json'), isNull);
      expect(DesktopRelease.fromLatest(_latest(exe: _exe(sha: 'ABC'))), isNull);
      expect(DesktopRelease.fromLatest(_latest(exe: _exe(build: '2022'))), isNull);
      expect(DesktopRelease.fromLatest(_latest(exe: _exe(size: 0))), isNull);
    });

    test('a version that is not digits and dots is not taken', () {
      for (final v in [r'..\..\Startup\x', '0.1.0/../x', '', '0.1.0 beta']) {
        expect(DesktopRelease.fromLatest(_latest(exe: {..._exe(), 'version': v})), isNull, reason: v);
      }
    });
  });

  group('what the reply means for the check button', () {
    test('a newer build, or none uploaded, is an answer', () {
      expect(DesktopUpdateService.readLatest(_latest(exe: _exe())).reached, isTrue);
      final none = DesktopUpdateService.readLatest(_latest());
      expect(none.reached, isTrue);
      expect(none.release, isNull);
    });

    test('an unreadable build or another app is not: the check failed', () {
      expect(DesktopUpdateService.readLatest(_latest(exe: _exe(sha: 'x'))).reached, isFalse);
      expect(DesktopUpdateService.readLatest(_latest(app: 'pdf', exe: _exe())).reached, isFalse);
      expect(DesktopUpdateService.readLatest(null).reached, isFalse);
    });
  });

  group('this app\'s build', () {
    test('from the build number, or the version when it is empty', () {
      expect(DesktopUpdateService.parseBuild('2021', '0.1.0'), 2021);
      expect(DesktopUpdateService.parseBuild('', '0.1.0+2021'), 2021);
      expect(DesktopUpdateService.parseBuild('', '0.1.0.2021'), 2021);
      expect(DesktopUpdateService.parseBuild('', '0.1.0'), isNull);
    });
  });

  group('the downloaded installer', () {
    late Directory dir;
    setUp(() async => dir = await Directory.systemTemp.createTemp('apex_update'));
    tearDown(() async => dir.delete(recursive: true));

    Future<File> write(String text) async =>
        File('${dir.path}/setup.exe')..writeAsStringSync(text);

    const release = DesktopRelease(version: '0.1.0', build: 2022, sha256: _abc, size: 3);

    test('is kept when its size and SHA-256 match', () async {
      expect(await DesktopUpdateService.verifyFile(await write('abc'), release), isTrue);
    });

    test('is refused when its size differs', () async {
      expect(await DesktopUpdateService.verifyFile(await write('abcd'), release), isFalse);
    });

    test('is refused when its bytes differ', () async {
      expect(await DesktopUpdateService.verifyFile(await write('abd'), release), isFalse);
    });
  });

  group('restarting into the new build', () {
    late Directory dir;
    late File setup;
    const release = DesktopRelease(version: '0.1.0', build: 2022, sha256: _abc, size: 3);
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('apex_update');
      setup = File('${dir.path}/setup.exe')..writeAsStringSync('abc');
      TransferProgressService().clearProgress();
    });
    tearDown(() async {
      TransferProgressService().clearProgress();
      await dir.delete(recursive: true);
    });

    test('an installer that cannot start fails, and can be pressed again', () async {
      final svc = DesktopUpdateService.downloaded(release, setup,
          run: (_) async => throw const FileSystemException('blocked'),
          fetch: (_) async => null);
      expect(await svc.restartToUpdate(), DesktopRestartProblem.notStarted);
      expect(svc.state.value, DesktopUpdateState.ready);
    });

    test('an installer changed on disk is not run: it downloads again, without a failure',
        () async {
      setup.writeAsStringSync('abd');
      final again = Completer<File?>();
      final svc = DesktopUpdateService.downloaded(release, setup,
          run: (_) async => fail('a changed installer ran'), fetch: (_) => again.future);
      final downloading = Completer<void>();
      svc.state.addListener(() {
        if (svc.state.value == DesktopUpdateState.downloading) {
          downloading.complete();
        }
      });
      final restarted = svc.restartToUpdate();
      await downloading.future;
      again.complete(setup..writeAsStringSync('abc'));
      expect(await restarted, isNull);
      expect(svc.state.value, DesktopUpdateState.ready);
    });

    test('two quick presses are one restart', () async {
      setup.writeAsStringSync('abd');
      var downloads = 0;
      final svc = DesktopUpdateService.downloaded(release, setup,
          run: (_) async => fail('a changed installer ran'),
          fetch: (_) async {
            downloads++;
            return null;
          });
      expect(await Future.wait([svc.restartToUpdate(), svc.restartToUpdate()]),
          everyElement(DesktopRestartProblem.downloadFailed));
      expect(downloads, 1);
    });

    test('a failure after waiting for the transfer is reported too', () async {
      TransferProgressService().startBatch(1);
      final svc = DesktopUpdateService.downloaded(release, setup,
          run: (_) async => throw const FileSystemException('blocked'),
          fetch: (_) async => null);
      final restarted = svc.restartToUpdate();
      expect(svc.state.value, DesktopUpdateState.waitingForIdle);
      TransferProgressService().clearProgress();
      expect(await restarted, DesktopRestartProblem.notStarted);
      expect(svc.state.value, DesktopUpdateState.ready);
    });
  });

  test('the installer opens the app again after a silent install', () {
    final iss = File('windows/apex_file_share_setup.iss').readAsStringSync();
    expect(iss, contains('Flags: nowait; Check: WizardSilent'));
    expect(iss, contains('PrivilegesRequired=lowest'));
    expect(DesktopUpdateService.silentArgs, contains('/VERYSILENT'));
  });
}
