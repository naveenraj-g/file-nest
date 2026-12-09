import 'dart:typed_data';

import 'package:filenest_fs/filenest_fs.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

import 'test_helpers.dart';

void main() {
  group('construction', () {
    FileNestToken tokenFn() => FileNestToken(token: testToken, expiresAt: DateTime.now());

    test('rejects plain http for non-loopback hosts', () {
      expect(
        () => FileNestClient(
          projectId: 'p',
          tokenProvider: () async => tokenFn(),
          baseUrl: 'http://api.example.com',
        ),
        throwsArgumentError,
      );
    });

    test('allows http for the Android emulator / localhost', () {
      for (final url in ['http://10.0.2.2:8000', 'http://localhost:8000']) {
        FileNestClient(
          projectId: 'p',
          tokenProvider: () async => tokenFn(),
          baseUrl: url,
        ).close();
      }
    });

    test('rejects an empty project id', () {
      expect(
        () => FileNestClient(projectId: ' ', tokenProvider: () async => tokenFn()),
        throwsArgumentError,
      );
    });
  });

  group('requests', () {
    test('files.get sends the bearer token and parses the record', () async {
      late http.Request seen;
      final fn = makeClient((req) async {
        seen = req;
        return jsonResponse(fileJson());
      });

      final file = await fn.files.get('file_1');

      expect(seen.url.path, '/v1/projects/proj_1/files/file_1');
      expect(seen.headers['Authorization'], 'Bearer $testToken');
      expect(seen.headers['X-FileNest-SDK'], startsWith('dart/'));
      expect(file.id, 'file_1');
      expect(file.status, FileStatus.ready);
      expect(file.tags, ['a']);
      expect(file.metadata, {'k': 'v'});
      expect(file.createdAt.isUtc, isTrue);
    });

    test('a 401 triggers one token refresh and a retry', () async {
      var minted = 0;
      final seenAuth = <String?>[];
      final fn = makeClient(
        (req) async {
          seenAuth.add(req.headers['Authorization']);
          return req.headers['Authorization'] == 'Bearer fn_upload_token_1'
              ? jsonResponse({'error': {'message': 'expired'}}, 401)
              : jsonResponse(fileJson());
        },
        provider: () async {
          minted++;
          return FileNestToken(
            token: 'fn_upload_token_$minted',
            expiresAt: DateTime.now().add(const Duration(hours: 1)),
          );
        },
      );

      final file = await fn.files.get('file_1');

      expect(file.id, 'file_1');
      expect(minted, 2);
      expect(seenAuth, ['Bearer fn_upload_token_1', 'Bearer fn_upload_token_2']);
    });

    test('a second 401 surfaces AuthenticationException', () async {
      final fn = makeClient((req) async => jsonResponse({'error': {'message': 'nope'}}, 401));
      await expectLater(fn.files.get('x'), throwsA(isA<AuthenticationException>()));
    });

    test('403 maps to AuthorizationException with the required scope', () async {
      final fn = makeClient(
        (req) async => jsonResponse(
          {'error': {'message': 'denied', 'required_scope': 'files:read'}},
          403,
        ),
      );
      await expectLater(
        fn.files.get('x'),
        throwsA(
          isA<AuthorizationException>().having((e) => e.requiredScope, 'requiredScope', 'files:read'),
        ),
      );
    });

    test('FastAPI-style 422 detail lists become ValidationException.errors', () async {
      final fn = makeClient(
        (req) async => jsonResponse({
          'detail': [
            {'loc': ['body', 'filename'], 'msg': 'field required'},
          ],
        }, 422),
      );
      await expectLater(
        fn.files.get('x'),
        throwsA(
          isA<ValidationException>().having((e) => e.errors.single.field, 'field', 'body.filename'),
        ),
      );
    });

    test('429 maps to RateLimitException with Retry-After', () async {
      final fn = makeClient(
        (req) async => http.Response('{}', 429, headers: {'retry-after': '7'}),
      );
      await expectLater(
        fn.files.get('x'),
        throwsA(isA<RateLimitException>().having((e) => e.retryAfter, 'retryAfter', const Duration(seconds: 7))),
      );
    });

    test('GET retries 5xx then succeeds', () async {
      var calls = 0;
      final fn = makeClient((req) async {
        calls++;
        return calls < 3 ? http.Response('', 503) : jsonResponse(fileJson());
      });
      expect((await fn.files.get('file_1')).id, 'file_1');
      expect(calls, 3);
    });

    test('POST is not retried on a 500', () async {
      var calls = 0;
      final fn = makeClient((req) async {
        calls++;
        return jsonResponse({'error': {'message': 'boom'}}, 500);
      });
      await expectLater(
        fn.files.upload(UploadSource.bytes(_bytes(3), filename: 'a.png')),
        throwsA(isA<ApiException>()),
      );
      expect(calls, 1);
    });

    test('network failures become NetworkException after retries', () async {
      var calls = 0;
      final fn = makeClient((req) async {
        calls++;
        throw http.ClientException('no route');
      });
      await expectLater(fn.files.get('x'), throwsA(isA<NetworkException>()));
      expect(calls, 3); // 1 + maxRetries(2)
    });

    test('files.list repeats the tags key and encodes filters', () async {
      late Uri url;
      final fn = makeClient((req) async {
        url = req.url;
        return jsonResponse({
          'items': [fileJson()],
          'total': 1,
          'limit': 10,
          'offset': 0,
          'has_more': false,
          'next_cursor': null,
        });
      });

      final page = await fn.files.list(tags: ['a', 'b'], limit: 10, metadata: {'k': 'v'});

      expect(url.queryParametersAll['tags'], ['a', 'b']);
      expect(url.queryParameters['limit'], '10');
      expect(url.queryParameters['metadata'], '{"k":"v"}');
      expect(page.items.single.id, 'file_1');
      expect(page.hasMore, isFalse);
    });

    test('files.iterate follows cursors until exhausted', () async {
      final cursors = <String?>[];
      final fn = makeClient((req) async {
        final cursor = req.url.queryParameters['cursor'];
        cursors.add(cursor);
        final first = cursor == null;
        return jsonResponse({
          'items': [fileJson(first ? 'file_1' : 'file_2')],
          'total': 2,
          'limit': 1,
          'offset': 0,
          'has_more': first,
          'next_cursor': first ? 'file_1' : null,
        });
      });

      final ids = await fn.files.iterate(pageSize: 1).map((f) => f.id).toList();

      expect(ids, ['file_1', 'file_2']);
      expect(cursors, [null, 'file_1']);
    });

    test('refuses a long-lived key returned by the token provider', () async {
      final fn = makeClient(
        (req) async => jsonResponse(fileJson()),
        provider: () async => FileNestToken(
          token: 'fn_live_secret',
          expiresAt: DateTime.now().add(const Duration(hours: 1)),
        ),
      );
      await expectLater(fn.files.get('x'), throwsA(isA<InvalidCredentialException>()));
    });

    test('observer sees requests, retries and responses but no secrets', () async {
      final events = <String>[];
      var calls = 0;
      final fn = FileNestClient(
        projectId: 'proj_1',
        tokenProvider: () async => FileNestToken(
          token: testToken,
          expiresAt: DateTime.now().add(const Duration(hours: 1)),
        ),
        baseUrl: 'https://api.test',
        retryBaseDelay: Duration.zero,
        observer: _Recorder(events),
        httpClient: _mock((req) async {
          calls++;
          return calls == 1 ? http.Response('', 503) : jsonResponse(fileJson());
        }),
      );

      await fn.files.get('file_1');

      expect(events, [
        'request GET /v1/projects/proj_1/files/file_1',
        'token',
        'retry http_503',
        'response 200',
      ]);
      expect(events.join(), isNot(contains(testToken)));
    });
  });
}

Uint8List _bytes(int n) => Uint8List(n);

http.Client _mock(Future<http.Response> Function(http.Request) handler) =>
    _FnClient(handler);

class _FnClient extends http.BaseClient {
  _FnClient(this._handler);
  final Future<http.Response> Function(http.Request) _handler;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final req = request as http.Request;
    final res = await _handler(req);
    return http.StreamedResponse(
      Stream.value(res.bodyBytes),
      res.statusCode,
      headers: res.headers,
      request: request,
    );
  }
}

class _Recorder extends FileNestObserver {
  _Recorder(this.events);
  final List<String> events;

  @override
  void onTokenRefresh(DateTime expiresAt) => events.add('token');

  @override
  void onRequest(String method, String path) => events.add('request $method $path');

  @override
  void onRetry(String method, String path, int attempt, String reason) =>
      events.add('retry $reason');

  @override
  void onResponse(String method, String path, int statusCode, Duration elapsed) =>
      events.add('response $statusCode');
}
