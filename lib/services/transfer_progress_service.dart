import 'dart:async';
import '../models/transfer_progress.dart';

class TransferProgressService {
  static final TransferProgressService _instance =
      TransferProgressService._internal();
  factory TransferProgressService() => _instance;
  TransferProgressService._internal();

  final _progressController = StreamController<TransferProgress?>.broadcast();
  Stream<TransferProgress?> get progressStream => _progressController.stream;

  TransferProgress? _currentProgress;
  TransferProgress? get currentProgress => _currentProgress;

  /// The send was cancelled. Only a new send resets it: a receiving that
  /// starts or ends meanwhile must not bring back the cancelled files.
  bool _isCancelled = false;

  // Multi-file tracking
  int _totalFiles = 1;
  int _currentFileIndex = 0;
  int get totalFiles => _totalFiles;
  int get currentFileIndex => _currentFileIndex;

  // حماية أقوى: flag يبقى true طوال فترة الدفعة بما في ذلك الفراغات بين الملفات
  bool _isBatchActive = false;
  bool get isBatchActive => _isBatchActive;

  // تحديد اتجاه النقل: إرسال أم استقبال
  bool _isSending = false;
  bool get isSending => _isSending;

  /// معرّف الجهاز المُرسَل إليه (في حالة الإرسال)
  String? _targetDeviceId;
  String? get targetDeviceId => _targetDeviceId;

  /// اسم الجهاز المُرسِل (في حالة الاستقبال)
  String? _senderDeviceName;
  String? get senderDeviceName => _senderDeviceName;

  /// تهيئة دفعة إرسال مع تحديد الجهاز المستهدف
  void startBatch(int total, {String? targetDeviceId}) {
    _receiveOwner = null;
    _totalFiles = total;
    _currentFileIndex = 0;
    _isCancelled = false;
    _isBatchActive = true;
    _isSending = true;
    _targetDeviceId = targetDeviceId;
    _senderDeviceName = null;
  }

  /// تهيئة استقبال مع تحديد اسم الجهاز المُرسِل وعدد الملفات
  void startReceive({String? senderDeviceName, int totalFiles = 1, Object? owner}) {
    _receiveOwner = owner;
    _isBatchActive = true;
    _isSending = false;
    _senderDeviceName = senderDeviceName;
    _targetDeviceId = null;
    _totalFiles = totalFiles;
    _currentFileIndex = 0;
  }

  void nextFile() {
    _currentFileIndex++;
  }

  void updateProgress(TransferProgress progress) {
    _currentProgress = progress;
    _progressController.add(progress);
  }

  /// The batch whose receiving is shown now; null while sending.
  Object? _receiveOwner;

  /// Whether the receiving shown now is [owner]'s.
  bool isReceiving(Object owner) => identical(_receiveOwner, owner);

  /// Ends the receiving of [owner] that broke off. A send or another batch
  /// started since owns the progress, which is left alone. Progress without
  /// any batch is what a file still moving showed after its batch was cleared.
  void endReceive(Object owner) {
    if (isReceiving(owner) || !_isBatchActive) {
      clearProgress();
    }
  }

  void clearProgress() {
    _receiveOwner = null;
    _currentProgress = null;
    _isBatchActive = false;
    _isSending = false;
    _targetDeviceId = null;
    _senderDeviceName = null;
    _totalFiles = 1;
    _currentFileIndex = 0;
    _progressController.add(null);
  }

  /// يعيد true إذا كان هناك نقل جارٍ أو دفعة نشطة
  bool get isTransferring => _currentProgress != null || _isBatchActive;

  void cancelTransfer() {
    _isCancelled = true;
  }

  bool get isCancelled => _isCancelled;

  /// How many times the user cancelled receiving. A batch accepted at another
  /// count than this one is cancelled. Never reset: several batches, from the
  /// network and from Nearby, may each read a cancel long after it.
  int _receiveCancels = 0;
  int get receiveCancels => _receiveCancels;

  /// The user sees one receiving, so one cancel ends every batch.
  void cancelReceive() {
    _receiveCancels++;
    if (!_isSending) {
      clearProgress();
    }
  }

  void dispose() {
    _progressController.close();
  }
}
