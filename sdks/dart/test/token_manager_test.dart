import 'package:filenest_fs/filenest_fs.dart';
import 'package:filenest_fs/src/auth/token_manager.dart';
import 'package:test/test.dart';

FileNestToken _token(String value, DateTime expires) =>
    FileNestToken(token: value, expiresAt: expires);

void main() {
  late DateTime clock;
  setUp(() => clock = DateTime.utc(2030, 1, 1));

  test('caches the token until it is within the refresh buffer', () async {
    var calls = 0;
    final manager = TokenManager(
      () async {
        calls++;
        return _token('fn_upload_token_$calls', clock.add(const Duration(minutes: 10)));
      },
      now: () => clock,
    );

    expect(await manager.getToken(), 'fn_upload_token_1');
    expect(await manager.getToken(), 'fn_upload_token_1');
    expect(calls, 1);

    clock = clock.add(const Duration(minutes: 9, seconds: 30)); // < 60s left
    expect(await manager.getToken(), 'fn_upload_token_2');
    expect(calls, 2);
  });

  test('concurrent callers share a single provider call', () async {
    var calls = 0;
    final manager = TokenManager(
      () async {
        calls++;
        await Future<void>.delayed(const Duration(milliseconds: 20));
        return _token('fn_upload_token_x', clock.add(const Duration(hours: 1)));
      },
      now: () => clock,
    );

    final results = await Future.wait([
      manager.getToken(),
      manager.getToken(),
      manager.getToken(),
    ]);
    expect(results, everyElement('fn_upload_token_x'));
    expect(calls, 1);
  });

  test('a rejected token is refreshed once, not once per caller', () async {
    var calls = 0;
    final manager = TokenManager(
      () async {
        calls++;
        return _token('fn_upload_token_$calls', clock.add(const Duration(hours: 1)));
      },
      now: () => clock,
    );

    final first = await manager.getToken();
    final a = await manager.getToken(rejected: first);
    final b = await manager.getToken(rejected: first); // already replaced
    expect(a, 'fn_upload_token_2');
    expect(b, 'fn_upload_token_2');
    expect(calls, 2);
  });

  test('refuses long-lived API keys', () async {
    for (final key in ['fn_live_abc', 'fn_test_abc', 'fn_sa_abc']) {
      final manager = TokenManager(
        () async => _token(key, clock.add(const Duration(hours: 1))),
        now: () => clock,
      );
      await expectLater(manager.getToken(), throwsA(isA<InvalidCredentialException>()));
    }
  });

  test('refuses unrecognised token formats', () async {
    final manager = TokenManager(
      () async => _token('garbage', clock.add(const Duration(hours: 1))),
      now: () => clock,
    );
    await expectLater(manager.getToken(), throwsA(isA<InvalidCredentialException>()));
  });

  test('wraps provider failures in TokenProviderException', () async {
    final manager = TokenManager(() async => throw StateError('boom'), now: () => clock);
    await expectLater(manager.getToken(), throwsA(isA<TokenProviderException>()));
  });

  test('a failed fetch does not poison later attempts', () async {
    var fail = true;
    final manager = TokenManager(
      () async {
        if (fail) throw StateError('offline');
        return _token('fn_upload_token_ok', clock.add(const Duration(hours: 1)));
      },
      now: () => clock,
    );
    await expectLater(manager.getToken(), throwsA(isA<TokenProviderException>()));
    fail = false;
    expect(await manager.getToken(), 'fn_upload_token_ok');
  });

  test('toString never reveals the token', () {
    final t = _token('fn_upload_token_secret', clock);
    expect(t.toString(), isNot(contains('secret')));
  });

  test('FileNestToken.fromJson accepts camelCase and snake_case', () {
    final a = FileNestToken.fromJson({
      'token': 'fn_upload_token_a',
      'expiresAt': '2030-01-01T00:00:00Z',
    });
    final b = FileNestToken.fromJson({
      'token': 'fn_upload_token_a',
      'expires_at': '2030-01-01T00:00:00Z',
    });
    expect(a.expiresAt, b.expiresAt);
    expect(
      () => FileNestToken.fromJson({'token': 'x'}),
      throwsA(isA<TokenProviderException>()),
    );
  });
}
