/// Upload input and state models: [UploadSource], [UploadProgress], [UploadSession].
library;

import 'dart:typed_data';

/// Where the bytes of an upload come from.
///
/// Platform-neutral on purpose (no `dart:io`): build one with [UploadSource.bytes],
/// [UploadSource.fromStream], or - on dart:io platforms - `uploadSourceFromFile`
/// from `package:filenest_fs/io.dart`. Large files are streamed from disk, never
/// loaded into memory whole.
class UploadSource {
  /// [openRead] must return the bytes in `[start, end)` and may be called many
  /// times (once per part, and again on retries).
  UploadSource({
    required this.filename,
    required this.length,
    required this.openRead,
    String? mimeType,
  }) : mimeType = mimeType ?? guessMimeType(filename);

  /// Upload from memory.
  factory UploadSource.bytes(Uint8List bytes, {required String filename, String? mimeType}) {
    return UploadSource(
      filename: filename,
      length: bytes.length,
      mimeType: mimeType,
      openRead: (start, end) => Stream<List<int>>.fromIterable(
        _slices(bytes, start, end),
      ),
    );
  }

  /// Upload from any random-access source, e.g. Flutter's `XFile`:
  ///
  /// ```dart
  /// UploadSource.fromStream(
  ///   filename: xfile.name,
  ///   length: await xfile.length(),
  ///   openRead: (s, e) => xfile.openRead(s, e),
  /// )
  /// ```
  factory UploadSource.fromStream({
    required String filename,
    required int length,
    required Stream<List<int>> Function(int start, int end) openRead,
    String? mimeType,
  }) =>
      UploadSource(filename: filename, length: length, openRead: openRead, mimeType: mimeType);

  final String filename;
  final int length;
  final String mimeType;
  final Stream<List<int>> Function(int start, int end) openRead;

  static Iterable<Uint8List> _slices(Uint8List bytes, int start, int end) sync* {
    const chunk = 64 * 1024; // small chunks give smooth progress callbacks
    for (var i = start; i < end; i += chunk) {
      yield Uint8List.sublistView(bytes, i, i + chunk > end ? end : i + chunk);
    }
  }
}

/// Best-effort MIME type from a filename extension; falls back to
/// `application/octet-stream`. Pass `mimeType` explicitly when you know it.
String guessMimeType(String filename) {
  final dot = filename.lastIndexOf('.');
  if (dot < 0 || dot == filename.length - 1) return 'application/octet-stream';
  return _mimeByExtension[filename.substring(dot + 1).toLowerCase()] ??
      'application/octet-stream';
}

const Map<String, String> _mimeByExtension = {
  'jpg': 'image/jpeg',
  'jpeg': 'image/jpeg',
  'png': 'image/png',
  'gif': 'image/gif',
  'webp': 'image/webp',
  'heic': 'image/heic',
  'heif': 'image/heif',
  'svg': 'image/svg+xml',
  'pdf': 'application/pdf',
  'txt': 'text/plain',
  'csv': 'text/csv',
  'json': 'application/json',
  'zip': 'application/zip',
  'mp4': 'video/mp4',
  'mov': 'video/quicktime',
  'webm': 'video/webm',
  'mp3': 'audio/mpeg',
  'm4a': 'audio/mp4',
  'wav': 'audio/wav',
  'doc': 'application/msword',
  'docx': 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  'xls': 'application/vnd.ms-excel',
  'xlsx': 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  'ppt': 'application/vnd.ms-powerpoint',
  'pptx': 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
};

/// Progress of an in-flight upload.
class UploadProgress {
  const UploadProgress({
    required this.bytesUploaded,
    required this.totalBytes,
    required this.chunkNumber,
    required this.totalChunks,
  });

  final int bytesUploaded;
  final int totalBytes;

  /// 1-based part currently uploading (always 1 for single uploads).
  final int chunkNumber;
  final int totalChunks;

  /// 0.0 - 1.0, handy for `LinearProgressIndicator(value: ...)`.
  double get fraction {
    if (totalBytes == 0) return 1;
    final f = bytesUploaded / totalBytes;
    return f < 0 ? 0 : (f > 1 ? 1 : f);
  }

  /// 0 - 100.
  int get percentage => (fraction * 100).round();

  @override
  String toString() => 'UploadProgress($percentage%, part $chunkNumber/$totalChunks)';
}

/// A part that finished uploading, with the ETag the storage provider returned.
class CompletedPart {
  const CompletedPart({required this.partNumber, required this.etag});

  factory CompletedPart.fromJson(Map<String, Object?> json) => CompletedPart(
        partNumber: (json['partNumber'] as num).toInt(),
        etag: json['etag'] as String,
      );

  final int partNumber;
  final String etag;

  Map<String, Object?> toJson() => {'partNumber': partNumber, 'etag': etag};
}

/// A resumable multipart upload. Serialise it with [toJson] after every part
/// (via `onSessionUpdate`) and you can resume after the app is killed.
///
/// It contains no credentials - only ids, sizes and part ETags.
class UploadSession {
  const UploadSession({
    required this.uploadId,
    required this.fileId,
    required this.filename,
    required this.mimeType,
    required this.totalSize,
    required this.partSize,
    this.completedParts = const [],
  });

  factory UploadSession.fromJson(Map<String, Object?> json) => UploadSession(
        uploadId: json['uploadId'] as String,
        fileId: json['fileId'] as String,
        filename: json['filename'] as String,
        mimeType: json['mimeType'] as String,
        totalSize: (json['totalSize'] as num).toInt(),
        partSize: (json['partSize'] as num).toInt(),
        completedParts: [
          for (final p in (json['completedParts'] as List? ?? const []))
            CompletedPart.fromJson(Map<String, Object?>.from(p as Map)),
        ],
      );

  final String uploadId;
  final String fileId;
  final String filename;
  final String mimeType;
  final int totalSize;
  final int partSize;
  final List<CompletedPart> completedParts;

  int get totalParts => (totalSize / partSize).ceil();

  /// Byte length of 1-based part [partNumber].
  int partLength(int partNumber) {
    final start = (partNumber - 1) * partSize;
    final end = start + partSize > totalSize ? totalSize : start + partSize;
    return end - start;
  }

  UploadSession withPart(CompletedPart part) => UploadSession(
        uploadId: uploadId,
        fileId: fileId,
        filename: filename,
        mimeType: mimeType,
        totalSize: totalSize,
        partSize: partSize,
        completedParts: [
          for (final p in completedParts)
            if (p.partNumber != part.partNumber) p,
          part,
        ],
      );

  Map<String, Object?> toJson() => {
        'uploadId': uploadId,
        'fileId': fileId,
        'filename': filename,
        'mimeType': mimeType,
        'totalSize': totalSize,
        'partSize': partSize,
        'completedParts': [for (final p in completedParts) p.toJson()],
      };
}

/// Signature of progress callbacks.
typedef ProgressCallback = void Function(UploadProgress progress);

/// Signature of the session-persistence callback.
typedef SessionCallback = void Function(UploadSession session);
