/// Observability hooks.
///
/// Extend [FileNestObserver] and override what you need, then pass an instance
/// to `FileNestClient(observer: ...)` to forward events to your analytics or
/// crash reporter. Observers receive API *paths* only - never headers, token
/// values, query strings or presigned storage URLs - so they are safe to log.
library;

import 'errors.dart';

/// No-op base class; override the callbacks you care about.
class FileNestObserver {
  const FileNestObserver();

  /// An API request is about to be made (called once per logical request).
  void onRequest(String method, String path) {}

  /// A final (non-retried) response was received.
  void onResponse(String method, String path, int statusCode, Duration elapsed) {}

  /// A request is being retried. [reason] is e.g. `network`, `http_503`, `token_rejected`.
  void onRetry(String method, String path, int attempt, String reason) {}

  /// A request failed for good.
  void onError(String method, String path, FileNestException error) {}

  /// A fresh upload token was obtained from your `tokenProvider`.
  void onTokenRefresh(DateTime expiresAt) {}
}

/// Runs an observer callback, swallowing anything it throws so that a buggy
/// observer can never break an upload.
void safeNotify(void Function() callback) {
  try {
    callback();
  } catch (_) {
    // Intentionally ignored.
  }
}
