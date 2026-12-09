import 'dart:convert';

import 'package:filenest_fs/filenest_fs.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const testToken = 'fn_upload_token_abc';

Map<String, Object?> fileJson([String id = 'file_1']) => {
      'id': id,
      'organization_id': 'org_1',
      'project_id': 'proj_1',
      'filename': 'photo.png',
      'content_type': 'image/png',
      'size_bytes': 3,
      'status': 'ready',
      'storage_key': 'org_1/proj_1/$id',
      'folder_id': null,
      'category': 'image',
      'version_count': 1,
      'tags': ['a'],
      'metadata': {'k': 'v'},
      'created_at': '2030-01-01T00:00:00Z',
      'updated_at': '2030-01-01T00:00:00Z',
    };

http.Response jsonResponse(Object? body, [int status = 200]) => http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json'},
    );

FileNestClient makeClient(
  MockClientHandler handler, {
  FileNestTokenProvider? provider,
  int maxRetries = 2,
}) {
  return FileNestClient(
    projectId: 'proj_1',
    tokenProvider: provider ??
        () async => FileNestToken(
              token: testToken,
              expiresAt: DateTime.now().add(const Duration(hours: 1)),
            ),
    httpClient: MockClient(handler),
    baseUrl: 'https://api.test',
    retryBaseDelay: Duration.zero,
    maxRetries: maxRetries,
  );
}
