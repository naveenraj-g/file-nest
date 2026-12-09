/// Typed error hierarchy for the FileNest Dart SDK.
///
/// Every failure surfaced by the SDK is a [FileNestException]. The hierarchy is
/// `sealed`, so a `switch` over it is checked for exhaustiveness by the compiler.
/// Messages never contain tokens or presigned URLs.
library;

/// A single field-level validation problem returned by the API.
class FieldError {
  const FieldError({required this.field, required this.message});

  final String field;
  final String message;

  @override
  String toString() => '$field: $message';
}

/// Base class of every error thrown by the SDK.
sealed class FileNestException implements Exception {
  const FileNestException(this.message, {required this.code, this.statusCode});

  /// Human-readable description. Safe to log.
  final String message;

  /// Stable machine-readable code (e.g. `authentication_required`).
  final String code;

  /// HTTP status when the error came from a response, otherwise `null`.
  final int? statusCode;

  @override
  String toString() =>
      '$runtimeType($code${statusCode != null ? ', HTTP $statusCode' : ''}): $message';
}

/// 401 - the upload token is missing, invalid or expired (and a refresh did not help).
final class AuthenticationException extends FileNestException {
  const AuthenticationException([super.message = 'Invalid or expired upload token'])
      : super(code: 'authentication_required', statusCode: 401);
}

/// 403 - the token lacks the scope required for the operation.
final class AuthorizationException extends FileNestException {
  const AuthorizationException([
    super.message = 'Insufficient scope',
    this.requiredScope,
  ]) : super(code: 'insufficient_scope', statusCode: 403);

  final String? requiredScope;
}

/// 404 - file or upload session not found.
final class NotFoundException extends FileNestException {
  const NotFoundException([super.message = 'Resource not found'])
      : super(code: 'not_found', statusCode: 404);
}

/// 409 - conflict (e.g. file quarantined). Inspect [code] for specifics.
final class ConflictException extends FileNestException {
  const ConflictException(super.message, {super.code = 'conflict'})
      : super(statusCode: 409);
}

/// 413 - file exceeds the size permitted by the token or project.
final class FileTooLargeException extends FileNestException {
  const FileTooLargeException([super.message = 'File is too large'])
      : super(code: 'file_too_large', statusCode: 413);
}

/// 422 - request or metadata failed validation.
final class ValidationException extends FileNestException {
  const ValidationException(
    super.message, {
    this.errors = const [],
    super.code = 'validation_error',
  }) : super(statusCode: 422);

  final List<FieldError> errors;
}

/// 429 - rate limit exceeded. [retryAfter] is a hint, when the server sent one.
final class RateLimitException extends FileNestException {
  const RateLimitException([super.message = 'Rate limit exceeded', this.retryAfter])
      : super(code: 'rate_limited', statusCode: 429);

  final Duration? retryAfter;
}

/// Any other non-2xx API response, or a malformed response body.
final class ApiException extends FileNestException {
  const ApiException(super.message, {super.code = 'server_error', super.statusCode});
}

/// Connectivity failure or timeout talking to the FileNest API or to storage.
final class NetworkException extends FileNestException {
  const NetworkException(super.message, {this.isTimeout = false, this.cause})
      : super(code: 'network_error');

  final bool isTimeout;
  final Object? cause;
}

/// The storage provider rejected an upload (presigned PUT failed).
final class StorageException extends FileNestException {
  const StorageException(super.message, {super.statusCode}) : super(code: 'storage_error');
}

/// The [CancelToken] passed to an operation was cancelled.
final class UploadCancelledException extends FileNestException {
  const UploadCancelledException([super.message = 'Upload cancelled'])
      : super(code: 'cancelled');
}

/// Your `tokenProvider` threw, or returned something unusable.
final class TokenProviderException extends FileNestException {
  const TokenProviderException(super.message, {this.cause})
      : super(code: 'token_provider_error');

  final Object? cause;
}

/// A credential that must never ship in a client app (e.g. `fn_live_...`) was
/// supplied, or the token has an unrecognised format.
final class InvalidCredentialException extends FileNestException {
  const InvalidCredentialException(super.message) : super(code: 'invalid_credential');
}
