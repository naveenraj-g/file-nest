/// Upload-token types, the `tokenProvider` contract and the credential guard.
///
/// The SDK authenticates with short-lived `fn_upload_token_...` bearer tokens
/// that *your backend* mints (using its server-side API key). The SDK refuses
/// to operate with long-lived keys (`fn_live_`, `fn_test_`, `fn_sa_`) so that a
/// secret can never be shipped inside an app binary by accident.
library;

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../errors.dart';

/// A short-lived upload token plus its expiry.
class FileNestToken {
  const FileNestToken({required this.token, required this.expiresAt});

  /// Accepts `{token, expiresAt}` or `{token, expires_at}` (the raw shape the
  /// FileNest API returns), so your backend can pass the API response through.
  factory FileNestToken.fromJson(Map<String, Object?> json) {
    final token = json['token'];
    final expires = json['expiresAt'] ?? json['expires_at'];
    if (token is! String || token.isEmpty || expires is! String) {
      throw const TokenProviderException(
        'Token endpoint must return {"token": string, "expiresAt": ISO-8601 string}',
      );
    }
    final parsed = DateTime.tryParse(expires);
    if (parsed == null) {
      throw const TokenProviderException('Token "expiresAt" is not a valid ISO-8601 date');
    }
    return FileNestToken(token: token, expiresAt: parsed.toUtc());
  }

  final String token;
  final DateTime expiresAt;

  // Never print the secret, even by accident.
  @override
  String toString() => 'FileNestToken(token: <redacted>, expiresAt: $expiresAt)';
}

/// Supplies a fresh upload token. Implement this by calling *your* backend.
typedef FileNestTokenProvider = Future<FileNestToken> Function();

const String _uploadTokenPrefix = 'fn_upload_token_';
const List<String> _forbiddenPrefixes = ['fn_live_', 'fn_test_', 'fn_sa_'];

/// Throws [InvalidCredentialException] unless [token] looks like an upload token.
void assertUploadToken(String token) {
  for (final prefix in _forbiddenPrefixes) {
    if (token.startsWith(prefix)) {
      throw const InvalidCredentialException(
        'A long-lived FileNest API key (fn_live_/fn_test_/fn_sa_) must never be used in a '
        'client app. Mint a short-lived upload token on your backend instead.',
      );
    }
  }
  if (!token.startsWith(_uploadTokenPrefix)) {
    throw const InvalidCredentialException(
      'Unrecognised token format: expected a token starting with "fn_upload_token_".',
    );
  }
}

/// Builds a [FileNestTokenProvider] that calls your own backend endpoint.
///
/// [headers] is called before every request so you can attach the signed-in
/// user's own session credentials (e.g. `Authorization: Bearer <app session>`).
/// The endpoint must answer with JSON `{"token": "...", "expiresAt": "..."}`.
FileNestTokenProvider httpTokenProvider(
  Uri endpoint, {
  Future<Map<String, String>> Function()? headers,
  String method = 'POST',
  Duration timeout = const Duration(seconds: 15),
  http.Client? client,
}) {
  if (endpoint.scheme != 'https' && !_isLoopback(endpoint.host)) {
    throw ArgumentError.value(endpoint, 'endpoint', 'Token endpoint must use https');
  }
  return () async {
    final httpClient = client ?? http.Client();
    try {
      final request = http.Request(method, endpoint)
        ..headers['Accept'] = 'application/json'
        ..headers.addAll(headers == null ? const {} : await headers());
      final streamed = await httpClient.send(request).timeout(timeout);
      final response = await http.Response.fromStream(streamed).timeout(timeout);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw TokenProviderException(
          'Token endpoint responded with HTTP ${response.statusCode}',
        );
      }
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is! Map) {
        throw const TokenProviderException('Token endpoint returned a non-object body');
      }
      return FileNestToken.fromJson(Map<String, Object?>.from(decoded));
    } on FileNestException {
      rethrow;
    } on TimeoutException catch (e) {
      throw TokenProviderException('Token endpoint timed out', cause: e);
    } on Exception catch (e) {
      throw TokenProviderException('Could not reach token endpoint', cause: e);
    } finally {
      if (client == null) httpClient.close();
    }
  };
}

bool _isLoopback(String host) =>
    host == 'localhost' || host == '127.0.0.1' || host == '10.0.2.2' || host == '::1';

/// Whether [host] is a development loopback address (incl. the Android emulator alias).
bool isLoopbackHost(String host) => _isLoopback(host);
