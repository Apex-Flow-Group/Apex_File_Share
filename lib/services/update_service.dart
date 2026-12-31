import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:in_app_update/in_app_update.dart';

import '../utils/apex_logger.dart';
import 'idle_wait.dart';
import 'transfer_progress_service.dart';

/// Google Play's in-app update, replaced by a fake in tests.
class PlayUpdate {
  const PlayUpdate();

  bool get supported => !kIsWeb && Platform.isAndroid;
  Future<AppUpdateInfo> check() => InAppUpdate.checkForUpdate();

  /// Google's own sheet, then the download. Ends when the file is there or the
  /// user refuses; a refusal is a result, not an exception.
  Future<AppUpdateResult> download() => InAppUpdate.startFlexibleUpdate();
  Future<void> install() => InAppUpdate.completeFlexibleUpdate();
  Stream<InstallStatus> get status => InAppUpdate.installUpdateListener;
}

/// يدير دورة حياة In-App Update مع مراعاة حالة الإرسال/الاستقبال
class UpdateService {
  static final UpdateService instance = UpdateService._();
  UpdateService._() : _play = const PlayUpdate();

  @visibleForTesting
  UpdateService.withPlay(this._play);

  final PlayUpdate _play;

  // هل التحديث جُمِّع وجاهز للتثبيت؟
  bool _updateDownloaded = false;
  bool get updateDownloaded => _updateDownloaded;

  // هل يوجد تحديث متاح للتحميل؟
  bool _updateAvailable = false;
  bool get updateAvailable => _updateAvailable;

  // Stream لإخطار الـ UI بالتغييرات
  final _stateController = StreamController<UpdateState>.broadcast();
  Stream<UpdateState> get stateStream => _stateController.stream;

  UpdateState _state = UpdateState.idle;
  UpdateState get state => _state;

  // هل التطبيق مشغول بإرسال أو استقبال؟
  bool get _isBusy => TransferProgressService().isTransferring;

  /// A check or a download of this run is under way: one at a time.
  bool _running = false;

  static const _askAgain = Duration(seconds: 10);
  Timer? _askAgainTimer;

  /// On opening the app: Google's sheet asks, so the app shows none of its own
  /// (two sheets asked the same question, one over the other).
  Future<void> checkAndOffer() async {
    await checkForUpdate();
    if (_state == UpdateState.available) {
      await startFlexibleDownload();
    }
  }

  /// يتحقق من وجود تحديث
  Future<void> checkForUpdate() async {
    if (!_play.supported || _running) {
      return;
    }
    _running = true;
    _askAgainTimer?.cancel();
    if (_state != UpdateState.downloading) {
      _emit(UpdateState.checking);
    }
    try {
      final info = await _play.check();
      _updateAvailable = false;
      switch (info.installStatus) {
        case InstallStatus.downloaded:
          // Downloaded before the app was closed: only the install is left.
          _updateDownloaded = true;
          offerWhenIdle();
        case InstallStatus.pending:
        case InstallStatus.downloading:
        case InstallStatus.installing:
          // Started before the app was closed: the package reports only the
          // downloads of this run, so Play is asked until this one ends.
          _emit(UpdateState.downloading);
          _askAgainTimer = Timer(_askAgain, checkForUpdate);
        case InstallStatus.unknown:
        case InstallStatus.installed:
        case InstallStatus.failed:
        case InstallStatus.canceled:
          switch (info.updateAvailability) {
            case UpdateAvailability.updateAvailable:
              _updateAvailable = true;
              _emit(UpdateState.available);
            case UpdateAvailability.updateNotAvailable:
              _emit(UpdateState.upToDate);
            case UpdateAvailability.unknown:
            case UpdateAvailability.developerTriggeredUpdateInProgress:
              _emit(UpdateState.checkFailed);
          }
      }
    } catch (e) {
      // Play Store غير متاح أو لا يوجد اتصال
      ApexLogger.instance.log('UPDATE', 'The update check failed: $e', LogLevel.warning);
      _emit(UpdateState.checkFailed);
    } finally {
      _running = false;
    }
  }

  /// Opens Google's sheet; its download runs in the background (Flexible).
  Future<void> startFlexibleDownload() async {
    if (!_updateAvailable || _running) {
      return;
    }
    _running = true;
    StreamSubscription<InstallStatus>? status;
    try {
      _emit(UpdateState.asking);
      // Play accepts each check's answer for one sheet only, so a second try
      // after a refusal needs a new one.
      final info = await _play.check();
      if (!info.flexibleUpdateAllowed) {
        ApexLogger.instance.log('UPDATE', 'Play does not allow the background update now', LogLevel.warning);
        _emit(UpdateState.downloadFailed);
        return;
      }
      // The package never ends the call when the download is cancelled from
      // Play's notification, so its status ends it here.
      final stopped = Completer<AppUpdateResult>();
      status = _play.status.listen((s) {
        if (s == InstallStatus.pending || s == InstallStatus.downloading) {
          if (_state == UpdateState.asking) {
            _emit(UpdateState.downloading);
          }
        } else if (s == InstallStatus.canceled && !stopped.isCompleted) {
          stopped.complete(AppUpdateResult.userDeniedUpdate);
        }
      });
      switch (await Future.any([_play.download(), stopped.future])) {
        case AppUpdateResult.success:
          _updateDownloaded = true;
          _updateAvailable = false;
          offerWhenIdle();
        case AppUpdateResult.userDeniedUpdate:
          _emit(UpdateState.available);
        case AppUpdateResult.inAppUpdateFailed:
          _emit(UpdateState.downloadFailed);
      }
    } catch (e) {
      ApexLogger.instance.log('UPDATE', 'The update download failed: $e', LogLevel.warning);
      _emit(UpdateState.downloadFailed);
    } finally {
      _running = false;
      unawaited(status?.cancel());
    }
  }

  final _idleWait = IdleWait();

  /// ينتظر انتهاء الإرسال/الاستقبال ثم يُخطر الـ UI
  void _waitForIdle() {
    _idleWait.start(() => _isBusy, () {
      if (_updateDownloaded) {
        _emit(UpdateState.readyToInstall);
      }
    });
  }

  /// يُثبّت التحديث — يُستدعى فقط عند موافقة المستخدم وعدم الانشغال
  Future<void> completeUpdate() async {
    if (!_updateDownloaded) {
      return;
    }
    // حماية إضافية: لا تُثبّت أثناء إرسال
    if (_isBusy) {
      _emit(UpdateState.waitingForIdle);
      _waitForIdle();
      return;
    }
    try {
      await _play.install();
      _updateDownloaded = false;
      _emit(UpdateState.idle);
    } catch (e) {
      ApexLogger.instance.log('UPDATE', 'Completing the update failed: $e', LogLevel.warning);
      _emit(UpdateState.idle);
    }
  }

  /// Offers the install sheet once no transfer runs; never installs. On
  /// return to the app, and when a busy install sheet closes.
  void offerWhenIdle() {
    if (!_updateDownloaded) {
      return;
    }
    if (_isBusy) {
      _emit(UpdateState.waitingForIdle);
      _waitForIdle();
    } else {
      _emit(UpdateState.readyToInstall);
    }
  }

  void _emit(UpdateState s) {
    _state = s;
    _stateController.add(s);
  }

  void dispose() {
    _askAgainTimer?.cancel();
    _stateController.close();
  }
}

enum UpdateState {
  idle, // لا شيء
  checking,
  upToDate,
  checkFailed,
  available, // يوجد تحديث — انتظر أمر التحميل
  asking, // Google's sheet is opening or open
  downloading, // يُحمَّل الآن
  downloadFailed,
  waitingForIdle, // جاهز لكن التطبيق مشغول
  readyToInstall, // جاهز للتثبيت
}
