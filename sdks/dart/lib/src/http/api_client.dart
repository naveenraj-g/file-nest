/// HTTP transport for the FileNest API and for presigned storage uploads.
///
/// Responsibilities: bearer-token injection, a single transparent token refresh
/// on 401, timeouts, bounded retry with exponential backoff + jitter, mapping
/// error responses to [FileNestException], and streaming PUTs to presigned URLs
/// *without* ever sending the FileNest token to the storage provider.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:http/http.dart' as http;

import '../auth/token.dart' show isLoopbackHost;
import '../auth/token_manager.dart';
import '../cancel_token.dart';
import '../errors.dart';
import '../observer.dart';
import '../version.dart';

const Set<String> _idempotent = {'GET', 'HEAD', 'PUT', 'DELETE'};

class ApiClient {
  ApiClient({
    required Uri baseUri,
    required TokenManager tokens,
    required http.Client client,
    required this.timeout,
    required this.storageTimeout,
    required this.maxRetries,
    required this.retryBaseDelay,
    required this.observer,
    required this.allowInsecureHttp,
    this.apiVersion,
  })  : _base = baseUri,
        _tokens = tokens,
        _client = client;

  final Uri _base;
  final TokenManager _tokens;
  final http.Client _client;
  final Duration timeout;
  final Duration storageTimeout;
  final int maxRetries;
  final Duration retryBaseDelay;
  final FileNestObserver observer;
  final bool allowInsecureHttp;
  final String? apiVersion;
  final Random _random = Random();

  Map<String, String> get _baseHeaders => {
        'Accept': 'application/json',
        'X-FileNest-SDK': 'dart/$sdkVersion',
        if (apiVersion != null) 'FileNest-Version': apiVersion!,
      };

  // ── JSON API ────────────────────────────────────────────────────────────

  /// Performs a JSON request and returns the decoded body (`null` when empty).
  ///
  /// [query] values may be `null` (skipped), scalars, or lists (repeated key).
  Future<Object?> request(
    String method,
    String path, {
    Map<String, Object?>? query,
    Object? body,
  }) async {
    final uri = _buildUri(path, query);
    final payload = body == null ? null : utf8.encode(jsonEncode(body));
    final watch = Stopwatch()..start();
    safeNotify(() => observer.onRequest(method, path));

    var attempt = 0;
    var tokenRefreshed = false;
    String? rejected;
    try {
      while (true) {
        final token = await _tokens.getToken(rejected: rejected);
        rejected = null;

        http.Response? response;
        NetworkException? networkError;
        try {
          response = await _sendOnce(method, uri, token, payload);
        } on NetworkException catch (e) {
          networkError = e;
        }

        if (networkError != null) {
          if (_idempotent.contains(method) && attempt < maxRetries) {
            attempt++;
            safeNotify(() => observer.onRetry(method, path, attempt, 'network'));
            await _backoff(attempt);
            continue;
          }
          throw networkError;
        }

        final res = response!;
        final status = res.statusCode;

        // One transparent refresh: the token may have been revoked or expired early.
        if (status == 401 && !tokenRefreshed) {
          tokenRefreshed = true;
          rejected = token;
          safeNotify(() => observer.onRetry(method, path, attempt, 'token_rejected'));
          continue;
        }

        if (_retryableStatus(method, status) && attempt < maxRetries) {
          attempt++;
          safeNotify(() => observer.onRetry(method, path, attempt, 'http_$status'));
          await _backoff(attempt, retryAfter: _retryAfter(res));
          continue;
        }

        safeNotify(() => observer.onResponse(method, path, status, watch.elapsed));
        if (status >= 200 && status < 300) return _decode(res);
        throw _mapError(res);
      }
    } on FileNestException catch (e) {
      safeNotify(() => observer.onError(method, path, e));
      rethrow;
    }
  }

  /// Like [request] but requires a JSON object response.
  Future<Map<String, Object?>> requestMap(
    String method,
    String path, {
    Map<String, Object?>? query,
    Object? body,
  }) async {
    final result = await request(method, path, query: query, body: body);
    if (result is Map) return Map<String, Object?>.from(result);
    throw const ApiException('Expected a JSON object response', code: 'invalid_response');
  }

  Future<http.Response> _sendOnce(
    String method,
    Uri uri,
    String token,
    List<int>? payload,
  ) async {
    final req = http.Request(method, uri)
      ..headers.addAll(_baseHeaders)
      ..headers['Authorization'] = 'Bearer $token';
    if (payload != null) {
      req.headers['Content-Type'] = 'application/json';
      req.bodyBytes = payload;
    }
    try {
      final streamed = await _client.send(req).timeout(timeout);
      return await http.Response.fromStream(streamed).timeout(timeout);
    } on TimeoutException catch (e) {
      throw NetworkException(
        'Request timed out after ${timeout.inSeconds}s',
        isTimeout: true,
        cause: e,
      );
    } on http.ClientException catch (e) {
      throw NetworkException('Network request failed: ${e.message}', cause: e);
    } on Exception catch (e) {
      throw NetworkException('Network request failed', cause: e);
    }
  }

  bool _retryableStatus(String method, int status) {
    if (_idempotent.contains(method)) return status >= 500;
    // Non-idempotent: only gateway errors, where the request was not processed.
    return status == 502 || status == 503 || status == 504;
  }

  Duration? _retryAfter(http.Response res) {
    final seconds = int.tryParse(res.headers['retry-after'] ?? '');
    if (seconds == null || seconds < 0) return null;
    return Duration(seconds: min(seconds, 30));
  }

  Future<void> _backoff(int attempt, {Duration? retryAfter}) {
    final exp = retryBaseDelay * pow(2, attempt - 1).toInt();
    final capped = exp > const Duration(seconds: 8) ? const Duration(seconds: 8) : exp;
    final jitter = Duration(milliseconds: _random.nextInt(retryBaseDelay.inMilliseconds ~/ 2 + 1));
    return Future<void>.delayed(retryAfter ?? capped + jitter);
  }

  Uri _buildUri(String path, Map<String, Object?>? query) {
    final all = <String, List<String>>{};
    query?.forEach((key, value) {
      if (value == null) return;
      all[key] = value is Iterable ? [for (final v in value) '$v'] : ['$value'];
    });
    final basePath = _base.path.endsWith('/')
        ? _base.path.substring(0, _base.path.length - 1)
        : _base.path;
    return _base.replace(
      path: '$basePath$path',
      // Iterable values produce repeated keys (?tags=a&tags=b).
      queryParameters: all.isEmpty ? null : all,
    );
  }

  Object? _decode(http.Response res) {
    if (res.bodyBytes.isEmpty) return null;
    try {
      return jsonDecode(utf8.decode(res.bodyBytes));
    } on FormatException {
      throw ApiException(
        'Response was not valid JSON',
        code: 'invalid_response',
        statusCode: res.statusCode,
      );
    }
  }

  FileNestException _mapError(http.Response res) {
    Map<String, Object?> body = const {};
    try {
      final decoded = jsonDecode(utf8.decode(res.bodyBytes));
      if (decoded is Map) body = Map<String, Object?>.from(decoded);
    } on Object {
      // Non-JSON error body - fall through to the status text.
    }

    // Support both `{error: {...}}` and FastAPI's `{detail: {...} | "..." | [...]}`.
    final error = body['error'];
    final detail = body['detail'];
    final info = error is Map
        ? Map<String, Object?>.from(error)
        : detail is Map
            ? Map<String, Object?>.from(detail)
            : <String, Object?>{};

    final message = (info['message'] as String?) ??
        (detail is String ? detail : null) ??
        res.reasonPhrase ??
        'Request failed (HTTP ${res.statusCode})';
    final code = info['code'] as String?;

    switch (res.statusCode) {
      case 401:
        return AuthenticationException(message);
      case 403:
        return AuthorizationException(message, info['required_scope'] as String?);
      case 404:
        return NotFoundException(message);
      case 409:
        return ConflictException(message, code: code ?? 'conflict');
      case 413:
        return FileTooLargeException(message);
      case 422:
        return ValidationException(
          message,
          errors: _fieldErrors(info['validation_errors'] ?? (detail is List ? detail : null)),
          code: code ?? 'validation_error',
        );
      case 429:
        final hint = info['retry_after'];
        return RateLimitException(
          message,
          hint is num ? Duration(seconds: hint.toInt()) : _retryAfter(res),
        );
      default:
        return ApiException(message, code: code ?? 'server_error', statusCode: res.statusCode);
    }
  }

  List<FieldError> _fieldErrors(Object? raw) {
    if (raw is! List) return const [];
    return [
      for (final e in raw)
        if (e is Map)
          FieldError(
            field: (e['field'] ?? (e['loc'] is List ? (e['loc'] as List).join('.') : '')).toString(),
            message: (e['message'] ?? e['msg'] ?? '').toString(),
          ),
    ];
  }

  // ── Presigned storage upload ────────────────────────────────────────────

  /// PUTs a stream to a presigned URL with retries. The FileNest bearer token
  /// is deliberately **not** attached. Returns the (lower-cased) response headers.
  ///
  /// [urlProvider] is called per attempt so multipart parts can fetch a fresh
  /// URL. [onBytes] receives positive deltas as bytes are handed to the
  /// transport and a negative delta to roll back a failed attempt.
  Future<Map<String, String>> putToStorage({
    required Future<String> Function() urlProvider,
    required Stream<List<int>> Function() openBody,
    required int length,
    String? contentType,
    CancelToken? cancelToken,
    void Function(int delta)? onBytes,
    bool retryOnForbidden = false,
  }) async {
    var attempt = 0;
    while (true) {
      cancelToken?.throwIfCancelled();
      var sent = 0;
      try {
        final url = _checkStorageUrl(await urlProvider());
        return await _putOnce(url, openBody(), length, contentType, cancelToken, (delta) {
          sent += delta;
          onBytes?.call(delta);
        });
      } on UploadCancelledException {
        rethrow;
      } on FileNestException catch (e) {
        if (sent > 0) onBytes?.call(-sent);
        final status = e.statusCode ?? 0;
        final retryable = e is NetworkException ||
            (e is StorageException &&
                (status >= 500 || status == 408 || (retryOnForbidden && status == 403)));
        if (!retryable || attempt >= maxRetries) rethrow;
        attempt++;
        safeNotify(() => observer.onRetry('PUT', 'storage', attempt, 'storage_${status == 0 ? 'network' : status}'));
        await _backoff(attempt);
      }
    }
  }

  Uri _checkStorageUrl(String raw) {
    final uri = Uri.tryParse(raw);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      throw const StorageException('Backend returned an invalid storage URL');
    }
    if (uri.scheme != 'https' && !allowInsecureHttp && !isLoopbackHost(uri.host)) {
      throw const StorageException('Refusing to upload over insecure http');
    }
    return uri;
  }

  Future<Map<String, String>> _putOnce(
    Uri url,
    Stream<List<int>> data,
    int length,
    String? contentType,
    CancelToken? cancelToken,
    void Function(int delta) onBytes,
  ) async {
    final watch = Stopwatch()..start();
    final req = http.StreamedRequest('PUT', url)..contentLength = length;
    if (contentType != null) req.headers['Content-Type'] = contentType;

    // Pump the body with back-pressure; errors surface through the send future.
    req.sink.addStream(_guard(data, cancelToken, onBytes)).then((_) => req.sink.close()).ignore();

    try {
      Future<(int, Map<String, String>)> run() async {
        final streamed = await _client.send(req);
        await streamed.stream.drain<void>();
        return (streamed.statusCode, streamed.headers);
      }

      final Future<(int, Map<String, String>)> work = cancelToken == null
          ? run()
          : Future.any([
              run(),
              cancelToken.whenCancelled.then<(int, Map<String, String>)>(
                (_) => throw const UploadCancelledException(),
              ),
            ]);

      final (status, headers) = await work.timeout(storageTimeout);
      safeNotify(() => observer.onResponse('PUT', 'storage', status, watch.elapsed));
      if (status < 200 || status >= 300) {
        throw StorageException('Storage rejected the upload (HTTP $status)', statusCode: status);
      }
      return headers;
    } on FileNestException {
      rethrow;
    } on TimeoutException catch (e) {
      throw NetworkException('Storage upload timed out', isTimeout: true, cause: e);
    } on http.ClientException catch (e) {
      // A cancel races with the transport erroring out on the truncated body.
      cancelToken?.throwIfCancelled();
      throw NetworkException('Storage upload failed: ${e.message}', cause: e);
    } on Exception catch (e) {
      cancelToken?.throwIfCancelled();
      throw NetworkException('Storage upload failed', cause: e);
    }
  }

  Stream<List<int>> _guard(
    Stream<List<int>> source,
    CancelToken? cancelToken,
    void Function(int delta) onBytes,
  ) async* {
    await for (final chunk in source) {
      if (cancelToken?.isCancelled ?? false) return;
      onBytes(chunk.length);
      yield chunk;
    }
  }
}
