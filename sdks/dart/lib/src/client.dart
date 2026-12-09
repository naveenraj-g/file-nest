/// [FileNestClient] - the SDK entry point.
///
/// ```dart
/// final fn = FileNestClient(
///   projectId: 'proj_123',
///   tokenProvider: httpTokenProvider(
///     Uri.parse('https://api.myapp.com/filenest-token'),
///     headers: () async => {'Authorization': 'Bearer ${await auth.idToken()}'},
///   ),
/// );
/// final file = await fn.files.upload(UploadSource.bytes(bytes, filename: 'a.png'));
/// ```
library;

import 'package:http/http.dart' as http;

import 'auth/token.dart';
import 'auth/token_manager.dart';
import 'http/api_client.dart';
import 'namespaces/files.dart';
import 'namespaces/uploads.dart';
import 'observer.dart';

class FileNestClient {
  /// Creates a client.
  ///
  /// * [projectId] - the FileNest project. It is an identifier, not a secret.
  /// * [tokenProvider] - returns a fresh upload token from *your* backend; see
  ///   [httpTokenProvider]. There is deliberately no `apiKey` parameter.
  /// * [baseUrl] - must be `https`, except loopback hosts (`localhost`,
  ///   `127.0.0.1`, Android emulator `10.0.2.2`) or when [allowInsecureHttp] is set.
  /// * [multipartThreshold] - files at/above this size use multipart (default 5 MiB).
  /// * [partSize] - multipart part size (default 8 MiB, minimum 5 MiB).
  /// * [httpClient] - inject your own `http.Client` (e.g. for certificate
  ///   pinning or tests). The SDK will not close a client it did not create.
  factory FileNestClient({
    required String projectId,
    required FileNestTokenProvider tokenProvider,
    String baseUrl = 'https://api.filenest.io',
    Duration timeout = const Duration(seconds: 30),
    Duration storageTimeout = const Duration(minutes: 10),
    int maxRetries = 3,
    Duration retryBaseDelay = const Duration(milliseconds: 500),
    Duration tokenRefreshBuffer = const Duration(seconds: 60),
    int multipartThreshold = 5 * 1024 * 1024,
    int partSize = defaultPartSize,
    bool allowInsecureHttp = false,
    String? apiVersion,
    FileNestObserver observer = const FileNestObserver(),
    http.Client? httpClient,
  }) {
    if (projectId.trim().isEmpty) {
      throw ArgumentError.value(projectId, 'projectId', 'must not be empty');
    }
    final baseUri = _validateBaseUrl(baseUrl, allowInsecureHttp);
    final ownsClient = httpClient == null;
    final client = httpClient ?? http.Client();

    final tokens = TokenManager(
      tokenProvider,
      refreshBuffer: tokenRefreshBuffer,
      observer: observer,
    );
    final api = ApiClient(
      baseUri: baseUri,
      tokens: tokens,
      client: client,
      timeout: timeout,
      storageTimeout: storageTimeout,
      maxRetries: maxRetries,
      retryBaseDelay: retryBaseDelay,
      observer: observer,
      allowInsecureHttp: allowInsecureHttp,
      apiVersion: apiVersion,
    );
    final uploads = UploadsNamespace(api, projectId, partSize: partSize);
    final files = FilesNamespace(
      api,
      projectId,
      uploads,
      multipartThreshold: multipartThreshold,
    );
    return FileNestClient._(projectId, files, uploads, tokens, ownsClient ? client : null);
  }

  FileNestClient._(this.projectId, this.files, this.uploads, this._tokens, this._ownedClient);

  final String projectId;

  /// Upload, get and list files.
  final FilesNamespace files;

  /// Resumable multipart sessions.
  final UploadsNamespace uploads;

  final TokenManager _tokens;
  final http.Client? _ownedClient;

  /// Drops the cached upload token. Call when the user signs out so the next
  /// request fetches a token for the new user.
  void clearToken() => _tokens.clear();

  /// Releases the underlying HTTP client (only if the SDK created it).
  void close() => _ownedClient?.close();
}

Uri _validateBaseUrl(String baseUrl, bool allowInsecureHttp) {
  final uri = Uri.tryParse(baseUrl);
  if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
    throw ArgumentError.value(baseUrl, 'baseUrl', 'must be an absolute URL');
  }
  final secure = uri.scheme == 'https';
  final insecureAllowed =
      uri.scheme == 'http' && (allowInsecureHttp || isLoopbackHost(uri.host));
  if (!secure && !insecureAllowed) {
    throw ArgumentError.value(
      baseUrl,
      'baseUrl',
      'must use https (http is only allowed for localhost/10.0.2.2 or with allowInsecureHttp)',
    );
  }
  return uri;
}
