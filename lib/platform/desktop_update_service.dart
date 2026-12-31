import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pointycastle/digests/sha256.dart';

import '../services/idle_wait.dart';
import '../services/transfer_progress_service.dart';
import '../utils/apex_logger.dart';

/// The Windows installer the company server holds for this app.
class DesktopRelease {
  const DesktopRelease({
    required this.version,
    required this.build,
    required this.sha256,
    required this.size,
  });

  final String version;
  final int build;
  final String sha256;
  final int size;

  /// The `exe` release in the server's `latest` reply, or null when there is
  /// none or the reply is not understood.
  static DesktopRelease? fromLatest(Object? json) {
    if (json is! Map || json['app'] != DesktopUpdateService.appId) {
      return null;
    }
    final releases = json['releases'];
    final exe = releases is Map ? releases['exe'] : null;
    if (exe is! Map) {
      return null;
    }
    final version = exe['version'];
    final build = exe['build'];
    final sha = exe['sha256'];
    final size = exe['size'];
    // The version is shown and was once part of a file name: digits and dots
    // only, so a reply cannot steer a path.
    if (version is! String ||
        !RegExp(r'^[0-9]{1,4}(\.[0-9]{1,4}){1,3}$').hasMatch(version) ||
        build is! int ||
        sha is! String ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(sha) ||
        size is! int ||
        size <= 0) {
      return null;
    }
    return DesktopRelease(version: version, build: build, sha256: sha, size: size);
  }
}

enum DesktopUpdateState {
  /// Nothing newer, or not looked yet.
  none,

  /// A newer build is on the server and is being downloaded.
  downloading,

  /// The installer is downloaded and checked: restarting installs it.
  ready,

  /// The user pressed restart during a transfer: it installs when it ends.
  waitingForIdle,
}

/// What a look at the server found.
enum DesktopCheckResult {
  /// The server has no newer build.
  upToDate,

  /// A newer build is downloading or downloaded.
  found,

  /// The server could not be reached, or its answer could not be read.
  failed,

  /// A newer build was found but its download failed or did not match.
  downloadFailed,
}

/// Why a restart into the new build did not happen.
enum DesktopRestartProblem {
  /// The installer could not start; it is still there to try again.
  notStarted,

  /// The installer had changed on disk, and downloading it again failed.
  downloadFailed,
}

/// Windows only (owner decision 2026-12-14): the app looks for a newer build
/// on the company server, downloads the installer itself and checks its size
/// and SHA-256, then the user restarts the app and the installer runs
/// silently and opens it again. No signature or device approval for this app.
class DesktopUpdateService {
  DesktopUpdateService._()
      : _run = _startAndExit,
        _fetchInstaller = _download;

  /// With an installer already downloaded.
  @visibleForTesting
  DesktopUpdateService.downloaded(DesktopRelease release, File installer,
      {required Future<void> Function(File) run,
      required Future<File?> Function(DesktopRelease) fetch})
      : _run = run,
        _fetchInstaller = fetch {
    _release = release;
    _installer = installer;
    state.value = DesktopUpdateState.ready;
  }

  /// Starts the installer and closes the app; throws when it cannot start.
  final Future<void> Function(File) _run;
  final Future<File?> Function(DesktopRelease) _fetchInstaller;

  static final DesktopUpdateService instance = DesktopUpdateService._();

  static const appId = 'transfer';
  static final Uri latestUri =
      Uri.parse('https://invoices.aljawal.me/app-releases/$appId/latest');
  static final Uri downloadUri =
      Uri.parse('https://invoices.aljawal.me/app-releases/$appId/download/exe');

  /// The installer shows no window, asks nothing, and closes this app if it
  /// is still open; its silent-only [Run] line opens the app again.
  static const silentArgs = <String>[
    '/VERYSILENT',
    '/SUPPRESSMSGBOXES',
    '/NORESTART',
    '/CLOSEAPPLICATIONS',
  ];

  static const _checkEvery = Duration(hours: 6);
  static const _timeout = Duration(seconds: 20);

  /// No chunk for this long and the download stops; it is tried again later.
  static const _stall = Duration(seconds: 60);

  /// The `latest` reply is a few hundred bytes; more is not read.
  static const _maxReply = 16 * 1024;

  final ValueNotifier<DesktopUpdateState> state =
      ValueNotifier(DesktopUpdateState.none);
  DesktopRelease? _release;
  File? _installer;
  Timer? _timer;
  Future<DesktopCheckResult>? _running;
  final _idle = IdleWait();

  DesktopRelease? get release => _release;

  /// Whether this system updates from the company server (Windows only).
  static bool get supported => !kIsWeb && Platform.isWindows;

  /// Looks now, then every few hours while the app is open.
  void start() {
    if (!supported || _timer != null) {
      return;
    }
    unawaited(check());
    _timer = Timer.periodic(_checkEvery, (_) => unawaited(check()));
  }

  /// Looks for a newer build and downloads it. A second call while one runs
  /// waits for the same answer instead of asking the server twice.
  Future<DesktopCheckResult> check() async {
    if (state.value != DesktopUpdateState.none) {
      return DesktopCheckResult.found;
    }
    final running = _running;
    if (running != null) {
      return running;
    }
    final next = _check();
    _running = next;
    try {
      return await next;
    } finally {
      _running = null;
    }
  }

  Future<DesktopCheckResult> _check() async {
    final current = await currentBuild();
    final reply = await _fetchLatest();
    if (current == null || !reply.reached) {
      return DesktopCheckResult.failed;
    }
    final latest = reply.release;
    if (latest == null || latest.build <= current) {
      return DesktopCheckResult.upToDate;
    }
    return _get(latest);
  }

  Future<DesktopCheckResult> _get(DesktopRelease latest) async {
    _release = latest;
    state.value = DesktopUpdateState.downloading;
    final file = await _fetchInstaller(latest);
    if (file == null) {
      _release = null;
      state.value = DesktopUpdateState.none;
      return DesktopCheckResult.downloadFailed;
    }
    _installer = file;
    state.value = DesktopUpdateState.ready;
    ApexLogger.instance.log('UPDATE',
        'Build ${latest.build} is downloaded and checked', LogLevel.success);
    return DesktopCheckResult.found;
  }

  /// This app's build number, from the Windows file version (x.y.z.BUILD).
  static Future<int?> currentBuild() async {
    try {
      final info = await PackageInfo.fromPlatform();
      return parseBuild(info.buildNumber, info.version);
    } catch (e) {
      ApexLogger.instance.log('UPDATE', 'Could not read the app build: $e', LogLevel.warning);
      return null;
    }
  }

  /// The build from package_info: its build number, else the last part of
  /// the version (x.y.z+BUILD or x.y.z.BUILD).
  static int? parseBuild(String buildNumber, String version) {
    final direct = int.tryParse(buildNumber.trim());
    if (direct != null) {
      return direct;
    }
    final plus = version.split('+');
    if (plus.length == 2) {
      return int.tryParse(plus[1]);
    }
    final parts = version.split('.');
    return parts.length == 4 ? int.tryParse(parts[3]) : null;
  }

  /// The `latest` reply read: no Windows build uploaded is an answer
  /// (nothing newer), while a build that cannot be read, or a reply for
  /// another app, is not.
  static ({bool reached, DesktopRelease? release}) readLatest(Object? json) {
    final release = DesktopRelease.fromLatest(json);
    final releases = json is Map && json['app'] == appId ? json['releases'] : null;
    final reached = releases is Map && (releases['exe'] == null || release != null);
    return (reached: reached, release: release);
  }

  /// [reached] is false when no understood answer came back.
  Future<({bool reached, DesktopRelease? release})> _fetchLatest() async {
    final client = HttpClient()..connectionTimeout = _timeout;
    try {
      final req = await client.getUrl(latestUri).timeout(_timeout);
      final res = await req.close().timeout(_timeout);
      final bytes = <int>[];
      await for (final chunk in res.timeout(_timeout)) {
        bytes.addAll(chunk);
        if (bytes.length > _maxReply) {
          ApexLogger.instance.log('UPDATE', 'The latest-build reply is too long', LogLevel.warning);
          return (reached: false, release: null);
        }
      }
      final body = utf8.decode(bytes, allowMalformed: true);
      if (res.statusCode != 200) {
        ApexLogger.instance.log('UPDATE',
            'The server answered ${res.statusCode} for the latest build: $body', LogLevel.warning);
        return (reached: false, release: null);
      }
      final answer = readLatest(jsonDecode(body));
      if (answer.release == null) {
        ApexLogger.instance.log('UPDATE', 'No Windows build in the reply: $body', LogLevel.info);
      }
      return answer;
    } catch (e) {
      ApexLogger.instance.log('UPDATE', 'Could not reach the update server: $e', LogLevel.warning);
      return (reached: false, release: null);
    } finally {
      client.close(force: true);
    }
  }

  /// Downloads into a folder of its own and keeps the file only when its size
  /// and SHA-256 match the release; an earlier download that matches is kept.
  static Future<File?> _download(DesktopRelease r) async {
    final dir = Directory(
        '${(await getTemporaryDirectory()).path}${Platform.pathSeparator}ApexTransferUpdate');
    final file = File(
        '${dir.path}${Platform.pathSeparator}ApexTransfer_Setup_${r.build}.exe');
    try {
      await dir.create(recursive: true);
      await for (final old in dir.list()) {
        if (old is File && old.path != file.path) {
          await old.delete();
        }
      }
      if (await file.exists() && await verifyFile(file, r)) {
        return file;
      }
      final part = File('${file.path}.part');
      final client = HttpClient()..connectionTimeout = _timeout;
      try {
        final req = await client.getUrl(downloadUri).timeout(_timeout);
        final res = await req.close().timeout(_timeout);
        if (res.statusCode != 200) {
          ApexLogger.instance.log('UPDATE',
              'The server answered ${res.statusCode} for the installer', LogLevel.warning);
          return null;
        }
        // Stops at the first byte past the release's size, so a wrong reply
        // cannot fill the disk.
        final sink = part.openWrite();
        var written = 0;
        try {
          await for (final chunk in res.timeout(_stall)) {
            written += chunk.length;
            if (written > r.size) {
              throw const FileSystemException('The installer is longer than the release');
            }
            sink.add(chunk);
          }
        } finally {
          await sink.close();
        }
      } finally {
        client.close(force: true);
      }
      if (!await verifyFile(part, r)) {
        await part.delete();
        ApexLogger.instance.log('UPDATE',
            'The installer does not match build ${r.build}; it was deleted', LogLevel.warning);
        return null;
      }
      return await part.rename(file.path);
    } catch (e) {
      ApexLogger.instance.log('UPDATE', 'Could not download the installer: $e', LogLevel.warning);
      final part = File('${file.path}.part');
      try {
        if (await part.exists()) {
          await part.delete();
        }
      } catch (e2) {
        ApexLogger.instance.log('UPDATE', 'Could not delete the partial installer: $e2', LogLevel.warning);
      }
      return null;
    }
  }

  /// True when [file] has the release's size and SHA-256.
  static Future<bool> verifyFile(File file, DesktopRelease r) async {
    if (await file.length() != r.size) {
      return false;
    }
    final digest = SHA256Digest();
    await for (final chunk in file.openRead()) {
      final bytes = chunk is Uint8List ? chunk : Uint8List.fromList(chunk);
      digest.update(bytes, 0, bytes.length);
    }
    final out = Uint8List(digest.digestSize);
    digest.doFinal(out, 0);
    final hex = out.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return hex == r.sha256;
  }

  /// Runs the installer and closes the app; during a transfer it waits for
  /// the transfer to end first. Null when there is nothing to report.
  /// A press while one is under way gets the same answer.
  Future<DesktopRestartProblem?> restartToUpdate() =>
      _restarting ??= _restart().whenComplete(() => _restarting = null);

  Future<DesktopRestartProblem?>? _restarting;

  Future<DesktopRestartProblem?> _restart() async {
    final file = _installer;
    final r = _release;
    if (file == null || r == null) {
      return null;
    }
    if (TransferProgressService().isTransferring) {
      state.value = DesktopUpdateState.waitingForIdle;
      final done = Completer<DesktopRestartProblem?>();
      _idle.start(() => TransferProgressService().isTransferring,
          () => done.complete(_install(file, r)));
      return done.future;
    }
    return _install(file, r);
  }

  Future<DesktopRestartProblem?> _install(File file, DesktopRelease r) async {
    try {
      // Checked again just before it runs: the file sat in a temp folder.
      if (await file.exists() && await verifyFile(file, r)) {
        await _run(file);
        return null;
      }
    } catch (e) {
      ApexLogger.instance.log('UPDATE', 'Could not start the installer: $e', LogLevel.error);
      state.value = DesktopUpdateState.ready;
      return DesktopRestartProblem.notStarted;
    }
    ApexLogger.instance.log('UPDATE', 'The installer changed on disk; downloading again', LogLevel.warning);
    _installer = null;
    return await _get(r) == DesktopCheckResult.found ? null : DesktopRestartProblem.downloadFailed;
  }

  static Future<void> _startAndExit(File installer) async {
    await Process.start(installer.path, silentArgs, mode: ProcessStartMode.detached);
    // A moment for the installer to start, then the app closes so its files
    // can be replaced.
    await Future<void>.delayed(const Duration(milliseconds: 800));
    exit(0);
  }
}
