/// Cooperative cancellation for uploads.
library;

import 'dart:async';

import 'errors.dart';

/// Pass the same token to one or more operations, call [cancel] to stop them.
///
/// Cancelling stops sending bytes and makes the operation throw
/// [UploadCancelledException]. A multipart upload that was cancelled can still
/// be resumed later from its `UploadSession`.
class CancelToken {
  final Completer<void> _completer = Completer<void>();

  bool get isCancelled => _completer.isCompleted;

  /// Completes when [cancel] is called.
  Future<void> get whenCancelled => _completer.future;

  void cancel() {
    if (!_completer.isCompleted) _completer.complete();
  }

  /// Throws [UploadCancelledException] if already cancelled.
  void throwIfCancelled() {
    if (isCancelled) throw const UploadCancelledException();
  }
}
