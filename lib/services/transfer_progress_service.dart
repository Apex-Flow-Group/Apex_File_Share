import 'dart:async';

import '../models/transfer_progress.dart';

/// A receiving that ended without all its files.
typedef BrokenOffReceive = ({String sender, int saved, int total});

/// One batch being sent or received, with its own count, cancel and end.
/// Several run at once (a send, the network, Nearby): what one does never
/// touches another.
class TransferBatch {
  TransferBatch._(this._service,
      {required this.isSending,
      required this.totalFiles,
      this.isZipping = false,
      this.targetDeviceId,
      this.senderDeviceName,
      this.idleLimit}) {
    _watchIdle();
  }

  final TransferProgressService _service;
  final bool isSending;

  /// Its folder is still being zipped: nothing is sent yet.
  final bool isZipping;
  final int totalFiles;

  /// Who it is sent to; null when receiving.
  final String? targetDeviceId;

  /// Who sends it; null when sending.
  final String? senderDeviceName;

  /// How long no file may move before the batch counts as broken off: a
  /// sender that vanishes between two files sends nothing that would end it.
  final Duration? idleLimit;

  TransferProgress? _progress;
  TransferProgress? get progress => _progress;

  /// Files already ended.
  int get currentFileIndex => _currentFileIndex;
  int _currentFileIndex = 0;
  bool get allFilesEnded => _currentFileIndex >= totalFiles;

  final _cancel = Completer<void>();

  /// The user here cancelled it. Holds after the batch has ended: a file
  /// still moving reads it then.
  bool get isCancelled => _cancel.isCompleted;
  Future<void> get whenCancelled => _cancel.future;

  bool get isOpen => _service._batches.contains(this);

  final _ended = Completer<void>();

  /// Ended for any reason: what still moves of it is wanted by nobody.
  Future<void> get whenEnded => _ended.future;

  int _moving = 0;
  bool get isMoving => _moving > 0;
  Timer? _idle;

  void _watchIdle() {
    final limit = idleLimit;
    if (limit != null) {
      _idle = Timer(limit, breakOff);
    }
  }

  void fileStarted() {
    _moving++;
    _idle?.cancel();
  }

  /// The file is no longer moving, whether it came whole or not.
  void fileStopped() {
    _moving--;
    if (_moving == 0 && isOpen) {
      _watchIdle();
    }
  }

  void update(TransferProgress progress) {
    if (isOpen) {
      _progress = progress;
      _service._changed();
    }
  }

  /// Files that are where the user finds them; one may come whole and still
  /// not be saved.
  int _saved = 0;

  void nextFile({bool saved = true}) {
    _currentFileIndex++;
    if (saved) {
      _saved++;
    }
  }

  void end() {
    _idle?.cancel();
    if (_service._batches.remove(this)) {
      _ended.complete();
      _service._changed();
    }
  }

  /// Ends a receiving whose files did not all come, and says so. Nothing is
  /// said of one that already ended: finished, or cancelled by the user here.
  void breakOff() {
    if (isOpen) {
      end();
      _service._brokenOff.add((sender: senderDeviceName ?? '', saved: _saved, total: totalFiles));
    }
  }

  static const _zoneKey = #transferBatch;

  /// Runs a send this batch prepares (zips, reads its sizes): a cancel of this
  /// one holds for the batch opened there, and for no other.
  Future<T> run<T>(Future<T> Function() send) => runZoned(send, zoneValues: {_zoneKey: this});

  void _cancelNow() {
    if (!isCancelled) {
      _cancel.complete();
    }
  }
}

class TransferProgressService {
  static final TransferProgressService _instance =
      TransferProgressService._internal();
  factory TransferProgressService() => _instance;
  TransferProgressService._internal();

  /// The open batches, oldest first.
  final _batches = <TransferBatch>[];

  final _progressController = StreamController<TransferProgress?>.broadcast();

  /// Fires on every change of any batch, with [currentProgress]. A widget that
  /// draws one direction reads [sending] or [receiving], not the event.
  Stream<TransferProgress?> get progressStream => _progressController.stream;

  final _brokenOff = StreamController<BrokenOffReceive>.broadcast();

  /// The sender's name of each receiving that ended without all its files.
  Stream<String> get receiveBrokenOff => brokenOffReceives.map((b) => b.sender);

  /// The same, with how many of its files are saved.
  Stream<BrokenOffReceive> get brokenOffReceives => _brokenOff.stream;

  void _changed() => _progressController.add(currentProgress);

  /// The latest batch with a file moving, else the latest one waiting.
  static TransferBatch? _shownOf(Iterable<TransferBatch> batches) =>
      batches.where((b) => b.progress != null).lastOrNull ?? batches.lastOrNull;

  TransferBatch? get _shown => _shownOf(_batches);
  TransferBatch? get sending => _shownOf(_batches.where((b) => b.isSending));
  TransferBatch? get receiving => _shownOf(_batches.where((b) => !b.isSending));

  TransferProgress? get currentProgress => _shown?.progress;
  int get totalFiles => _shown?.totalFiles ?? 1;
  int get currentFileIndex => _shown?.currentFileIndex ?? 0;
  String? get targetDeviceId => sending?.targetDeviceId;
  bool get isSending => _shown?.isSending ?? false;

  bool get isTransferring => _batches.isNotEmpty;

  /// Opened inside [TransferBatch.run] of a cancelled one, it is cancelled too.
  TransferBatch startBatch(int total, {String? targetDeviceId, bool isZipping = false}) {
    final before = Zone.current[TransferBatch._zoneKey] as TransferBatch?;
    final cancelled = before?.isCancelled ?? false;
    _isCancelled = cancelled;
    final batch = TransferBatch._(this,
        isSending: true, totalFiles: total, targetDeviceId: targetDeviceId, isZipping: isZipping);
    if (cancelled) {
      batch._cancelNow();
    }
    return _open(batch);
  }

  TransferBatch startReceive({String? senderDeviceName, int totalFiles = 1, Duration? idleLimit}) =>
      _open(TransferBatch._(this,
          isSending: false,
          totalFiles: totalFiles,
          senderDeviceName: senderDeviceName,
          idleLimit: idleLimit));

  TransferBatch _open(TransferBatch batch) {
    _batches.add(batch);
    _changed();
    return batch;
  }

  /// Progress of the batch shown now, or of an unnamed one.
  void updateProgress(TransferProgress progress) => (_shown ?? startReceive()).update(progress);

  void nextFile() => _shown?.nextFile();

  /// Ends every batch at once: the service is stopping.
  void clearProgress() {
    for (final b in _batches.toList()) {
      b.end();
    }
  }

  /// The last send was cancelled. Only a new send resets it.
  bool _isCancelled = false;
  bool get isCancelled => _isCancelled;

  /// The send stays open until its sender has read the cancel and stopped.
  /// [to] picks the devices whose sends are cancelled; every one without it.
  void cancelTransfer({bool Function(String deviceId)? to}) {
    final sends = _batches.where((b) {
      final id = b.targetDeviceId;
      return b.isSending && (to == null || id != null && to(id));
    }).toList();
    if (to != null && sends.isEmpty) {
      return;
    }
    _isCancelled = true;
    for (final b in sends) {
      b._cancelNow();
    }
    _changed();
  }

  /// The user sees one receiving, so one cancel ends every one of them, from
  /// the network and from Nearby.
  void cancelReceive() {
    for (final b in _batches.where((b) => !b.isSending).toList()) {
      b
        .._cancelNow()
        ..end();
    }
  }

  void dispose() {
    _progressController.close();
    _brokenOff.close();
  }
}
