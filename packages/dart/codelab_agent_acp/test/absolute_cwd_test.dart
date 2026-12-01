import 'package:test/test.dart';

import 'support/server_harness.dart';

/// Абсолютный `cwd` в `session/new` и `session/list`: ACP не ограничивает
/// путь POSIX-видом, а desktop на Windows присылает `C:\...`
/// (баг «cwd must be an absolute path» на Windows).
void main() {
  late ServerHarness h;

  setUp(() async {
    h = await ServerHarness.start();
    await h.initialize();
  });

  tearDown(() => h.dispose());

  for (final cwd in [
    '/work/demo',
    r'C:\Users\user\Projects\demo',
    'C:/Users/user/Projects/demo',
    r'\\server\share\demo',
  ]) {
    test('session/new accepts the absolute cwd $cwd', () async {
      final response = await h.client.request('session/new', {
        'cwd': cwd,
        'mcpServers': <Object?>[],
      });

      expect(response.errorCode, isNull);
    });

    test('session/list accepts the absolute cwd $cwd', () async {
      final response = await h.client.request('session/list', {'cwd': cwd});

      expect(response.errorCode, isNull);
    });
  }

  for (final cwd in ['demo', r'.\demo', '../demo', r'C:demo', '']) {
    test('session/new rejects the relative cwd "$cwd"', () async {
      final response = await h.client.request('session/new', {
        'cwd': cwd,
        'mcpServers': <Object?>[],
      });

      expect(response.errorCode, -32602);
      expect(response.error?.message, contains('absolute'));
    });
  }
}
