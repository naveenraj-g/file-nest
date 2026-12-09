/// `dart:io` helpers (mobile, desktop, server). Not available on Flutter web.
///
/// ```dart
/// import 'package:filenest_fs/io.dart';
/// final source = await uploadSourceFromFile(File(path));
/// ```
library;

import 'dart:io';

import 'src/models/upload.dart';

/// Builds an [UploadSource] that streams from [file] - large files are never
/// read into memory whole. [filename] defaults to the file's basename.
Future<UploadSource> uploadSourceFromFile(
  File file, {
  String? filename,
  String? mimeType,
}) async {
  final length = await file.length();
  final name = filename ?? file.uri.pathSegments.last;
  return UploadSource(
    filename: name,
    length: length,
    mimeType: mimeType,
    openRead: (start, end) => file.openRead(start, end),
  );
}
