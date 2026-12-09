/// `client.uploads` - resumable multipart uploads.
///
/// Use this when uploads must survive app restarts or flaky networks. Persist
/// the [UploadSession] handed to `onSessionUpdate` (it holds no credentials),
/// and call [UploadsNamespace.resume] later with the same file. Parts that
/// already completed are skipped.
///
/// The backend has no "list parts" endpoint, so the client-side session is the
/// source of truth for which parts are done.
library;

import 'dart:math';

import '../cancel_token.dart';
import '../errors.dart';
import '../http/api_client.dart';
import '../models/file_record.dart';
import '../models/upload.dart';

const int _minPartSize = 5 * 1024 * 1024; // S3 minimum for all but the last part
const int _maxParts = 10000; // S3 hard limit
const int defaultPartSize = 8 * 1024 * 1024;

class UploadsNamespace {
  UploadsNamespace(this._api, this._projectId, {int partSize = defaultPartSize})
      : _defaultPartSize = max(partSize, _minPartSize);

  final ApiClient _api;
  final String _projectId;
  final int _defaultPartSize;

  String get _base => '/v1/projects/${Uri.encodeComponent(_projectId)}';

  /// Starts a multipart session on the server. Nothing is uploaded yet.
  ///
  /// [partSize] is raised automatically if the file would otherwise need more
  /// than 10 000 parts.
  Future<UploadSession> create(
    UploadSource source, {
    String? folderId,
    Map<String, Object?>? metadata,
    List<String>? tags,
    int? partSize,
  }) async {
    var size = max(partSize ?? _defaultPartSize, _minPartSize);
    final minForLimit = (source.length / _maxParts).ceil();
    if (size < minForLimit) size = minForLimit;

    final res = await _api.requestMap(
      'POST',
      '$_base/files/upload/multipart/start',
      body: {
        'filename': source.filename,
        'content_type': source.mimeType,
        'total_size_bytes': source.length,
        'folder_id': folderId,
        'metadata': metadata ?? const {},
        'tags': tags ?? const [],
      },
    );
    final uploadId = res['upload_id'];
    final fileId = res['file_id'];
    if (uploadId is! String || fileId is! String) {
      throw const ApiException('Malformed multipart start response', code: 'invalid_response');
    }
    return UploadSession(
      uploadId: uploadId,
      fileId: fileId,
      filename: source.filename,
      mimeType: source.mimeType,
      totalSize: source.length,
      partSize: size,
    );
  }

  /// Uploads every part not yet in [session], completes the upload and returns
  /// the file record.
  ///
  /// On failure or cancellation the session stays valid on the server - call
  /// [resume] again (with the latest session from [onSessionUpdate]) or
  /// [abort] to discard it.
  ///
  /// Throws [ArgumentError] if [source] is not the file the session was created for.
  Future<FileRecord> resume(
    UploadSession session,
    UploadSource source, {
    ProgressCallback? onProgress,
    CancelToken? cancelToken,
    SessionCallback? onSessionUpdate,
  }) async {
    if (source.length != session.totalSize) {
      throw ArgumentError(
        'Source is ${source.length} bytes but the session was created for ${session.totalSize} bytes. '
        'The file changed - abort this session and start a new upload.',
      );
    }

    final done = {for (final p in session.completedParts) p.partNumber: p};
    var current = session;
    var uploaded = done.keys.fold<int>(0, (sum, n) => sum + session.partLength(n));
    final totalParts = session.totalParts;

    void report(int part) => onProgress?.call(UploadProgress(
          bytesUploaded: min(uploaded, session.totalSize),
          totalBytes: session.totalSize,
          chunkNumber: part,
          totalChunks: totalParts,
        ));

    report(min(max(done.length, 1), totalParts));

    for (var part = 1; part <= totalParts; part++) {
      if (done.containsKey(part)) continue;
      cancelToken?.throwIfCancelled();

      final start = (part - 1) * session.partSize;
      final end = start + session.partLength(part);

      final headers = await _api.putToStorage(
        urlProvider: () async {
          // A fresh presigned URL per attempt: an expired one is simply replaced.
          final res = await _api.requestMap(
            'GET',
            '$_base/files/upload/multipart/${Uri.encodeComponent(session.uploadId)}/part-url',
            query: {'part': part},
          );
          final url = res['url'];
          if (url is! String) {
            throw const ApiException('Malformed part-url response', code: 'invalid_response');
          }
          return url;
        },
        openBody: () => source.openRead(start, end),
        length: end - start,
        cancelToken: cancelToken,
        retryOnForbidden: true,
        onBytes: (delta) {
          uploaded += delta;
          report(part);
        },
      );

      final etag = headers['etag'];
      if (etag == null || etag.isEmpty) {
        throw const StorageException(
          'Storage did not return an ETag for the part. For browser/web builds the bucket CORS '
          'config must expose the ETag header.',
        );
      }
      current = current.withPart(CompletedPart(partNumber: part, etag: etag));
      onSessionUpdate?.call(current);
    }

    final parts = [...current.completedParts]..sort((a, b) => a.partNumber.compareTo(b.partNumber));
    final result = await _api.requestMap(
      'POST',
      '$_base/files/upload/multipart/${Uri.encodeComponent(session.uploadId)}/complete',
      body: {
        'parts': [
          for (final p in parts) {'part_number': p.partNumber, 'etag': p.etag},
        ],
      },
    );
    final fileId = result['file_id'];
    if (fileId is! String) {
      throw const ApiException('Malformed multipart complete response', code: 'invalid_response');
    }
    final file = await _api.requestMap(
      'GET',
      '$_base/files/${Uri.encodeComponent(fileId)}',
    );
    return FileRecord.fromJson(file);
  }

  /// Convenience: [create] then [resume] in one call.
  Future<FileRecord> upload(
    UploadSource source, {
    String? folderId,
    Map<String, Object?>? metadata,
    List<String>? tags,
    int? partSize,
    ProgressCallback? onProgress,
    CancelToken? cancelToken,
    SessionCallback? onSessionUpdate,
  }) async {
    final session = await create(
      source,
      folderId: folderId,
      metadata: metadata,
      tags: tags,
      partSize: partSize,
    );
    onSessionUpdate?.call(session);
    return resume(
      session,
      source,
      onProgress: onProgress,
      cancelToken: cancelToken,
      onSessionUpdate: onSessionUpdate,
    );
  }

  /// Aborts a session and asks storage to discard the uploaded parts.
  Future<void> abort(String uploadId) async {
    await _api.request(
      'DELETE',
      '$_base/files/upload/multipart/${Uri.encodeComponent(uploadId)}',
    );
  }
}
