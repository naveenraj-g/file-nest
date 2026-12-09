/// `client.files` - upload, fetch and list files.
///
/// Available operations are limited to what an upload token may do:
/// `files:upload` and `files:read`. Deleting, downloading and tag edits need
/// broader scopes and belong on your backend (see the README).
library;

import 'dart:convert';
import 'dart:math';

import '../cancel_token.dart';
import '../errors.dart';
import '../http/api_client.dart';
import '../models/file_record.dart';
import '../models/upload.dart';
import 'uploads.dart';

class FilesNamespace {
  FilesNamespace(
    this._api,
    this._projectId,
    this._uploads, {
    required this.multipartThreshold,
  });

  final ApiClient _api;
  final String _projectId;
  final UploadsNamespace _uploads;

  /// Files at or above this size use multipart automatically.
  final int multipartThreshold;

  String get _base => '/v1/projects/${Uri.encodeComponent(_projectId)}';

  /// Uploads [source] and returns the confirmed file record.
  ///
  /// Small files use one presigned PUT; files of [multipartThreshold] bytes or
  /// more use multipart. For large files pass [onSessionUpdate] and persist the
  /// session if you want to resume after an app restart (see `client.uploads`).
  ///
  /// Throws a [FileNestException] subclass on failure, e.g.
  /// [FileTooLargeException], [ValidationException] (MIME type / metadata
  /// rejected by the token's constraints), [UploadCancelledException].
  Future<FileRecord> upload(
    UploadSource source, {
    String? folderId,
    Map<String, Object?>? metadata,
    List<String>? tags,
    ProgressCallback? onProgress,
    CancelToken? cancelToken,
    SessionCallback? onSessionUpdate,
  }) {
    if (source.length >= multipartThreshold) {
      return _uploads.upload(
        source,
        folderId: folderId,
        metadata: metadata,
        tags: tags,
        onProgress: onProgress,
        cancelToken: cancelToken,
        onSessionUpdate: onSessionUpdate,
      );
    }
    return _singleUpload(
      source,
      folderId: folderId,
      metadata: metadata,
      tags: tags,
      onProgress: onProgress,
      cancelToken: cancelToken,
    );
  }

  Future<FileRecord> _singleUpload(
    UploadSource source, {
    String? folderId,
    Map<String, Object?>? metadata,
    List<String>? tags,
    ProgressCallback? onProgress,
    CancelToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();

    // 1. Register the file; receive a presigned PUT URL.
    final init = await _api.requestMap(
      'POST',
      '$_base/files/upload',
      body: {
        'filename': source.filename,
        'content_type': source.mimeType,
        'size_bytes': source.length,
        'folder_id': folderId,
        'metadata': metadata ?? const {},
        'tags': tags ?? const [],
      },
    );
    final fileId = init['file_id'];
    final uploadUrl = init['upload_url'];
    if (fileId is! String || uploadUrl is! String) {
      throw const ApiException('Malformed upload init response', code: 'invalid_response');
    }

    var uploaded = 0;
    void report() => onProgress?.call(UploadProgress(
          bytesUploaded: max(0, min(uploaded, source.length)),
          totalBytes: source.length,
          chunkNumber: 1,
          totalChunks: 1,
        ));
    report();

    // 2. Stream the bytes straight to storage (no FileNest token attached).
    await _api.putToStorage(
      urlProvider: () async => uploadUrl,
      openBody: () => source.openRead(0, source.length),
      length: source.length,
      contentType: source.mimeType,
      cancelToken: cancelToken,
      onBytes: (delta) {
        uploaded += delta;
        report();
      },
    );

    // 3. Confirm - triggers server-side processing.
    await _api.request('POST', '$_base/files/${Uri.encodeComponent(fileId)}/confirm');
    return get(fileId);
  }

  /// Fetches one file by id.
  ///
  /// Throws [NotFoundException] if it does not exist or belongs to another project.
  Future<FileRecord> get(String fileId) async {
    final json = await _api.requestMap('GET', '$_base/files/${Uri.encodeComponent(fileId)}');
    return FileRecord.fromJson(json);
  }

  /// Lists files (newest first, as ordered by the server) with optional filters.
  ///
  /// Use [cursor] (the previous page's `nextCursor`) for infinite scroll, or
  /// [offset] for numbered pages.
  Future<ListResponse<FileRecord>> list({
    String? folderId,
    String? query,
    List<String>? tags,
    String? category,
    String? status,
    DateTime? createdAfter,
    DateTime? createdBefore,
    int? minSize,
    int? maxSize,
    Map<String, Object?>? metadata,
    int limit = 50,
    int offset = 0,
    String? cursor,
  }) async {
    final json = await _api.requestMap(
      'GET',
      '$_base/files',
      query: {
        'folder_id': folderId,
        'q': query,
        'tags': tags, // repeated key: file must have ALL tags
        'category': category,
        'status': status,
        'date_from': createdAfter?.toUtc().toIso8601String(),
        'date_to': createdBefore?.toUtc().toIso8601String(),
        'size_min': minSize,
        'size_max': maxSize,
        'metadata': metadata == null ? null : jsonEncode(metadata),
        'limit': limit,
        'offset': cursor == null ? offset : null,
        'cursor': cursor,
      },
    );
    return ListResponse<FileRecord>.fromJson(json, FileRecord.fromJson);
  }

  /// Lazily walks every matching file using cursor pagination.
  Stream<FileRecord> iterate({
    String? folderId,
    String? query,
    List<String>? tags,
    String? category,
    String? status,
    int pageSize = 50,
  }) async* {
    String? cursor;
    while (true) {
      final page = await list(
        folderId: folderId,
        query: query,
        tags: tags,
        category: category,
        status: status,
        limit: pageSize,
        cursor: cursor,
      );
      for (final file in page.items) {
        yield file;
      }
      cursor = page.nextCursor;
      if (!page.hasMore || cursor == null) return;
    }
  }
}
