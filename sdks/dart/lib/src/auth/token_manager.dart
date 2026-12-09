/// In-memory token cache with proactive refresh and single-flight fetching.
///
/// Tokens are held in memory only - never written to disk. Concurrent callers
/// share one in-flight `tokenProvider` call, so a burst of requests after
/// expiry triggers exactly one refresh.
library;

import 'dart:async';

import '../errors.dart';
import '../observer.dart';
import 'token.dart';

class TokenManager {
  TokenManager(
    this._provider, {
    this.refreshBuffer = const Duration(seconds: 60),
    this.observer = const FileNestObserver(),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final FileNestTokenProvider _provider;
  final Duration refreshBuffer;
  final FileNestObserver observer;
  final DateTime Function() _now;

  FileNestToken? _cached;
  Future<FileNestToken>? _inFlight;

  /// Returns a valid token string, refreshing when it is within [refreshBuffer]
  /// of expiry.
  ///
  /// Pass the token the server just rejected as [rejected] to force a refresh -
  /// but only if it is still the cached one (another request may already have
  /// refreshed it, in which case the new token is returned without a second call).
  Future<String> getToken({String? rejected}) async {
    if (rejected != null && _cached?.token == rejected) _cached = null;

    final cached = _cached;
    if (cached != null && cached.expiresAt.difference(_now()) > refreshBuffer) {
      return cached.token;
    }
    return (await _refresh()).token;
  }

  /// Forget the cached token (call on user sign-out).
  void clear() => _cached = null;

  Future<FileNestToken> _refresh() {
    final existing = _inFlight;
    if (existing != null) return existing;
    final future = _fetch().whenComplete(() => _inFlight = null);
    _inFlight = future;
    return future;
  }

  Future<FileNestToken> _fetch() async {
    final FileNestToken fresh;
    try {
      fresh = await _provider();
    } on FileNestException {
      rethrow;
    } catch (e) {
      throw TokenProviderException('tokenProvider threw: ${e.runtimeType}', cause: e);
    }
    assertUploadToken(fresh.token);
    _cached = fresh;
    safeNotify(() => observer.onTokenRefresh(fresh.expiresAt));
    return fresh;
  }
}
