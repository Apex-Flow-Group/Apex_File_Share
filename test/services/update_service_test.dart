import 'dart:async';

import 'package:apex_file_share/services/update_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:in_app_update/in_app_update.dart';

class _FakePlay extends PlayUpdate {
  _FakePlay({
    this.result = AppUpdateResult.success,
    this.available = true,
    this.allowed = true,
    this.status0 = InstallStatus.unknown,
    this.offline = false,
    this.hangs = false,
  });

  AppUpdateResult result;
  final bool available;
  final bool allowed;
  InstallStatus status0;
  final bool offline;
  final bool hangs;
  final statuses = StreamController<InstallStatus>.broadcast(sync: true);
  final calls = <String>[];

  @override
  bool get supported => true;

  @override
  Future<AppUpdateInfo> check() async {
    calls.add('check');
    if (offline) {
      throw Exception('offline');
    }
    return AppUpdateInfo(
      updateAvailability: available
          ? UpdateAvailability.updateAvailable
          : UpdateAvailability.updateNotAvailable,
      immediateUpdateAllowed: false,
      immediateAllowedPreconditions: null,
      flexibleUpdateAllowed: allowed,
      flexibleAllowedPreconditions: null,
      availableVersionCode: 2,
      installStatus: status0,
      packageName: 'x',
      clientVersionStalenessDays: null,
      updatePriority: 0,
    );
  }

  @override
  Future<AppUpdateResult> download() async {
    calls.add('download');
    if (hangs) {
      await Completer<void>().future;
    }
    return result;
  }

  @override
  Future<void> install() async => calls.add('install');

  @override
  Stream<InstallStatus> get status => statuses.stream;
}

void main() {
  test("opening the app with a new build goes straight to Google's sheet", () async {
    final play = _FakePlay();
    final service = UpdateService.withPlay(play);
    await service.checkAndOffer();
    expect(play.calls, contains('download'));
    expect(service.state, UpdateState.readyToInstall);
  });

  test("a refusal in Google's sheet is not a downloaded update", () async {
    final play = _FakePlay(result: AppUpdateResult.userDeniedUpdate);
    final service = UpdateService.withPlay(play);
    await service.checkAndOffer();
    expect(service.updateDownloaded, isFalse);
    expect(service.state, UpdateState.available, reason: 'the About screen still offers it');
    await service.completeUpdate();
    expect(play.calls, isNot(contains('install')));
  });

  test('every sheet has a check of its own, right before it', () async {
    final play = _FakePlay(result: AppUpdateResult.userDeniedUpdate);
    final service = UpdateService.withPlay(play);
    await service.checkAndOffer();
    play
      ..calls.clear()
      ..result = AppUpdateResult.success;
    await service.startFlexibleDownload();
    expect(play.calls, ['check', 'download']);
    expect(service.updateDownloaded, isTrue);
  });

  test('a second start while one runs opens no second sheet', () async {
    final play = _FakePlay();
    final service = UpdateService.withPlay(play);
    await service.checkForUpdate();
    await Future.wait([service.startFlexibleDownload(), service.startFlexibleDownload()]);
    expect(play.calls.where((c) => c == 'download'), hasLength(1));
  });

  test('downloaded before the app was closed: only the install is offered', () async {
    final play = _FakePlay(status0: InstallStatus.downloaded);
    final service = UpdateService.withPlay(play);
    await service.checkAndOffer();
    expect(play.calls, isNot(contains('download')));
    expect(service.state, UpdateState.readyToInstall);
  });

  test('no update: up to date, and no sheet', () async {
    final play = _FakePlay(available: false);
    final service = UpdateService.withPlay(play);
    await service.checkAndOffer();
    expect(play.calls, ['check']);
    expect(service.state, UpdateState.upToDate);
  });

  test('a check that failed never says up to date', () async {
    final service = UpdateService.withPlay(_FakePlay(offline: true));
    await service.checkAndOffer();
    expect(service.state, UpdateState.checkFailed);
  });

  test('an update Play does not allow now, or a failed download, is said', () async {
    for (final play in [_FakePlay(allowed: false), _FakePlay(result: AppUpdateResult.inAppUpdateFailed)]) {
      final service = UpdateService.withPlay(play);
      await service.checkAndOffer();
      expect(service.updateDownloaded, isFalse);
      expect(service.state, UpdateState.downloadFailed);
    }
  });

  test('downloading is said once Play downloads, and a cancel in its notification ends it', () async {
    final play = _FakePlay(hangs: true);
    final service = UpdateService.withPlay(play);
    final done = service.checkAndOffer();
    await pumpEventQueue();
    expect(service.state, UpdateState.asking);
    play.statuses.add(InstallStatus.downloading);
    expect(service.state, UpdateState.downloading);
    play.statuses.add(InstallStatus.canceled);
    await done;
    expect(service.state, UpdateState.available);
  });

  testWidgets('a download an earlier run started is followed to its end', (tester) async {
    final play = _FakePlay(status0: InstallStatus.downloading);
    final service = UpdateService.withPlay(play);
    await service.checkAndOffer();
    expect(service.state, UpdateState.downloading);
    await tester.pump(const Duration(seconds: 10));
    expect(service.state, UpdateState.downloading);
    play.status0 = InstallStatus.downloaded;
    await tester.pump(const Duration(seconds: 10));
    expect(service.state, UpdateState.readyToInstall);
    expect(play.calls, ['check', 'check', 'check'], reason: 'no second download');
  });
}
