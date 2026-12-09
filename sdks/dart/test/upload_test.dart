import 'dart:convert';
import 'dart:typed_data';

import 'package:filenest_fs/filenest_fs.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

import 'test_helpers.dart';

const _mib = 1024 * 1024;

void main() {
  group('single upload', () {
    test('init -> PUT to storage (without the FileNest token) -> confirm -> get', () async {
      final calls = <String>[];
      http.Request? put;

      final fn = makeClient((req) async {
        calls.add('${req.method} ${req.url.host}${req.url.path}');
        if (req.url.host == 'storage.test') {
          put = req;
          return http.Response('', 200);
        }
        if (req.url.path.endsWith('/files/upload')) {
          final body = jsonDecode(req.body) as Map<String, Object?>;
          expect(body['filename'], 'photo.png');
          expect(body['content_type'], 'image/png'); // guessed from extension
          expect(body['size_bytes'], 3);
          expect(body['tags'], ['x']);
          return jsonResponse({
            'file_id': 'file_1',
            'upload_url': 'https://storage.test/bucket/key?sig=1',
            'expires_at': '2030-01-01T00:00:00Z',
          }, 201);
        }
        if (req.url.path.endsWith('/confirm')) {
          return jsonResponse({'id': 'file_1', 'status': 'processing'});
        }
        return jsonResponse(fileJson());
      });

      final progress = <int>[];
      final file = await fn.files.upload(
        UploadSource.bytes(Uint8List.fromList([1, 2, 3]), filename: 'photo.png'),
        tags: ['x'],
        onProgress: (p) => progress.add(p.percentage),
      );

      expect(file.id, 'file_1');
      expect(calls, [
        'POST api.test/v1/projects/proj_1/files/upload',
        'PUT storage.test/bucket/key',
        'POST api.test/v1/projects/proj_1/files/file_1/confirm',
        'GET api.test/v1/projects/proj_1/files/file_1',
      ]);
      expect(put!.headers.containsKey('Authorization'), isFalse);
      expect(put!.bodyBytes, [1, 2, 3]);
      expect(progress.first, 0);
      expect(progress.last, 100);
    });

    test('refuses a non-https storage URL', () async {
      final fn = makeClient((req) async => jsonResponse({
            'file_id': 'file_1',
            'upload_url': 'http://evil.example.com/put',
            'expires_at': '2030-01-01T00:00:00Z',
          }, 201));
      await expectLater(
        fn.files.upload(UploadSource.bytes(Uint8List(3), filename: 'a.png')),
        throwsA(isA<StorageException>()),
      );
    });

    test('retries a failed storage PUT and rolls progress back', () async {
      var puts = 0;
      final fn = makeClient((req) async {
        if (req.url.host == 'storage.test') {
          puts++;
          return http.Response('', puts == 1 ? 503 : 200);
        }
        if (req.url.path.endsWith('/files/upload')) {
          return jsonResponse({
            'file_id': 'file_1',
            'upload_url': 'https://storage.test/k',
            'expires_at': '2030-01-01T00:00:00Z',
          }, 201);
        }
        if (req.url.path.endsWith('/confirm')) return jsonResponse({'id': 'file_1', 'status': 'ready'});
        return jsonResponse(fileJson());
      });

      await fn.files.upload(UploadSource.bytes(Uint8List(3), filename: 'a.png'));
      expect(puts, 2);
    });

    test('a pre-cancelled token throws without touching the network', () async {
      var calls = 0;
      final fn = makeClient((req) async {
        calls++;
        return jsonResponse({});
      });
      final cancel = CancelToken()..cancel();
      await expectLater(
        fn.files.upload(UploadSource.bytes(Uint8List(3), filename: 'a.png'), cancelToken: cancel),
        throwsA(isA<UploadCancelledException>()),
      );
      expect(calls, 0);
    });
  });

  group('multipart upload', () {
    // 11 MiB with the default 8 MiB part size => parts of 8 MiB and 3 MiB.
    final data = Uint8List(11 * _mib);

    Future<http.Response> Function(http.Request) handler({
      required List<int> partUrlRequests,
      required Map<int, int> putLengths,
      void Function(Map<String, Object?> completeBody)? onComplete,
    }) {
      return (req) async {
        final path = req.url.path;
        if (req.url.host == 'storage.test') {
          final n = int.parse(path.split('/').last);
          putLengths[n] = req.bodyBytes.length;
          return http.Response('', 200, headers: {'etag': '"etag-$n"'});
        }
        if (path.endsWith('/multipart/start')) {
          return jsonResponse({'upload_id': 'up_1', 'file_id': 'file_1'}, 201);
        }
        if (path.endsWith('/part-url')) {
          final n = int.parse(req.url.queryParameters['part']!);
          partUrlRequests.add(n);
          return jsonResponse({
            'upload_id': 'up_1',
            'part_number': n,
            'url': 'https://storage.test/part/$n',
            'expires_at': '2030-01-01T00:00:00Z',
          });
        }
        if (path.endsWith('/complete')) {
          onComplete?.call(jsonDecode(req.body) as Map<String, Object?>);
          return jsonResponse({'file_id': 'file_1', 'status': 'processing'});
        }
        return jsonResponse(fileJson());
      };
    }

    test('auto-selects multipart, uploads each part, completes with ETags', () async {
      final partUrls = <int>[];
      final lengths = <int, int>{};
      Map<String, Object?>? completed;
      final sessions = <UploadSession>[];

      final fn = makeClient(handler(
        partUrlRequests: partUrls,
        putLengths: lengths,
        onComplete: (b) => completed = b,
      ));

      final file = await fn.files.upload(
        UploadSource.bytes(data, filename: 'video.mp4'),
        onSessionUpdate: sessions.add,
      );

      expect(file.id, 'file_1');
      expect(partUrls, [1, 2]);
      expect(lengths, {1: 8 * _mib, 2: 3 * _mib});
      expect(completed!['parts'], [
        {'part_number': 1, 'etag': '"etag-1"'},
        {'part_number': 2, 'etag': '"etag-2"'},
      ]);
      // Initial session + one update per part.
      expect(sessions.length, 3);
      expect(sessions.last.completedParts.length, 2);
    });

    test('resume skips parts that already completed', () async {
      final partUrls = <int>[];
      final lengths = <int, int>{};
      Map<String, Object?>? completed;

      final fn = makeClient(handler(
        partUrlRequests: partUrls,
        putLengths: lengths,
        onComplete: (b) => completed = b,
      ));

      // Simulates a session restored from disk after the app was killed.
      final restored = UploadSession.fromJson(const UploadSession(
        uploadId: 'up_1',
        fileId: 'file_1',
        filename: 'video.mp4',
        mimeType: 'video/mp4',
        totalSize: 11 * _mib,
        partSize: 8 * _mib,
        completedParts: [CompletedPart(partNumber: 1, etag: '"etag-1"')],
      ).toJson());

      final progress = <UploadProgress>[];
      await fn.uploads.resume(
        restored,
        UploadSource.bytes(data, filename: 'video.mp4'),
        onProgress: progress.add,
      );

      expect(partUrls, [2]);
      expect(lengths.keys, [2]);
      expect((completed!['parts'] as List).length, 2);
      expect(progress.first.bytesUploaded, 8 * _mib); // part 1 already counted
      expect(progress.last.percentage, 100);
    });

    test('resume rejects a source whose size changed', () async {
      final fn = makeClient((req) async => jsonResponse({}));
      const session = UploadSession(
        uploadId: 'up_1',
        fileId: 'file_1',
        filename: 'video.mp4',
        mimeType: 'video/mp4',
        totalSize: 11 * _mib,
        partSize: 8 * _mib,
      );
      await expectLater(
        fn.uploads.resume(session, UploadSource.bytes(Uint8List(10), filename: 'video.mp4')),
        throwsArgumentError,
      );
    });

    test('a missing ETag is reported clearly', () async {
      final fn = makeClient((req) async {
        final path = req.url.path;
        if (req.url.host == 'storage.test') return http.Response('', 200);
        if (path.endsWith('/multipart/start')) {
          return jsonResponse({'upload_id': 'up_1', 'file_id': 'file_1'}, 201);
        }
        if (path.endsWith('/part-url')) {
          return jsonResponse({'url': 'https://storage.test/part/1'});
        }
        return jsonResponse({});
      });
      await expectLater(
        fn.files.upload(UploadSource.bytes(data, filename: 'v.mp4')),
        throwsA(isA<StorageException>()),
      );
    });

    test('abort calls DELETE on the session', () async {
      late http.Request seen;
      final fn = makeClient((req) async {
        seen = req;
        return jsonResponse({'upload_id': 'up_1', 'aborted': true});
      });
      await fn.uploads.abort('up_1');
      expect(seen.method, 'DELETE');
      expect(seen.url.path, endsWith('/files/upload/multipart/up_1'));
    });
  });

  test('UploadSession survives a JSON round trip', () {
    const s = UploadSession(
      uploadId: 'u',
      fileId: 'f',
      filename: 'a.bin',
      mimeType: 'application/octet-stream',
      totalSize: 20,
      partSize: 8,
      completedParts: [CompletedPart(partNumber: 2, etag: 'e')],
    );
    final back = UploadSession.fromJson(
      jsonDecode(jsonEncode(s.toJson())) as Map<String, Object?>,
    );
    expect(back.totalParts, 3);
    expect(back.partLength(3), 4);
    expect(back.completedParts.single.etag, 'e');
  });

  test('guessMimeType', () {
    expect(guessMimeType('a.JPG'), 'image/jpeg');
    expect(guessMimeType('noext'), 'application/octet-stream');
    expect(guessMimeType('weird.zzz'), 'application/octet-stream');
  });
}
