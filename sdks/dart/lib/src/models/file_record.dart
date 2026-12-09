/// File metadata models returned by the FileNest API.
library;

import '../errors.dart';

/// Lifecycle status of a file. Unknown future values map to [unknown].
enum FileStatus {
  pending,
  uploading,
  processing,
  ready,
  failed,
  quarantined,
  deleted,
  unknown;

  static FileStatus parse(String? value) {
    for (final s in FileStatus.values) {
      if (s.name == value) return s;
    }
    return FileStatus.unknown;
  }
}

/// A file stored in a FileNest project.
class FileRecord {
  const FileRecord({
    required this.id,
    required this.organizationId,
    required this.projectId,
    required this.filename,
    required this.contentType,
    required this.sizeBytes,
    required this.status,
    required this.storageKey,
    required this.folderId,
    required this.category,
    required this.versionCount,
    required this.tags,
    required this.metadata,
    required this.createdAt,
    required this.updatedAt,
  });

  /// Parses the backend's snake_case JSON.
  factory FileRecord.fromJson(Map<String, Object?> json) {
    try {
      return FileRecord(
        id: json['id'] as String,
        organizationId: json['organization_id'] as String,
        projectId: json['project_id'] as String,
        filename: json['filename'] as String,
        contentType: json['content_type'] as String,
        sizeBytes: (json['size_bytes'] as num).toInt(),
        status: FileStatus.parse(json['status'] as String?),
        storageKey: json['storage_key'] as String,
        folderId: json['folder_id'] as String?,
        category: json['category'] as String?,
        versionCount: (json['version_count'] as num?)?.toInt() ?? 1,
        tags: [for (final t in (json['tags'] as List?) ?? const []) t as String],
        metadata: Map<String, Object?>.from((json['metadata'] as Map?) ?? const {}),
        createdAt: DateTime.parse(json['created_at'] as String),
        updatedAt: DateTime.parse(json['updated_at'] as String),
      );
    } on TypeError catch (e) {
      throw ApiException('Unexpected file payload: $e', code: 'invalid_response');
    }
  }

  final String id;
  final String organizationId;
  final String projectId;
  final String filename;
  final String contentType;
  final int sizeBytes;
  final FileStatus status;
  final String storageKey;
  final String? folderId;
  final String? category;
  final int versionCount;
  final List<String> tags;
  final Map<String, Object?> metadata;
  final DateTime createdAt;
  final DateTime updatedAt;

  @override
  String toString() => 'FileRecord($id, $filename, ${status.name}, $sizeBytes bytes)';
}

/// One page of a list response. Use [nextCursor] for keyset pagination.
class ListResponse<T> {
  const ListResponse({
    required this.items,
    required this.total,
    required this.limit,
    required this.offset,
    required this.hasMore,
    required this.nextCursor,
  });

  factory ListResponse.fromJson(
    Map<String, Object?> json,
    T Function(Map<String, Object?>) parseItem,
  ) {
    try {
      return ListResponse<T>(
        items: [
          for (final item in (json['items'] as List))
            parseItem(Map<String, Object?>.from(item as Map)),
        ],
        total: (json['total'] as num).toInt(),
        limit: (json['limit'] as num).toInt(),
        offset: (json['offset'] as num).toInt(),
        hasMore: json['has_more'] as bool,
        nextCursor: json['next_cursor'] as String?,
      );
    } on TypeError catch (e) {
      throw ApiException('Unexpected list payload: $e', code: 'invalid_response');
    }
  }

  final List<T> items;
  final int total;
  final int limit;
  final int offset;
  final bool hasMore;
  final String? nextCursor;
}
