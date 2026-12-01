import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:test/test.dart';

import 'support/host_paths_harness.dart';
import 'support/server_harness.dart' show ResponseParts;

/// Абсолютный `cwd` в `session/new` и `session/list` зависит от стиля путей
/// хоста сервера (`AcpServerConfig.hostPaths`; design.md change
/// `unify-host-paths`, D6, D7).
///
/// Почему переписан: тест из `f24481a9` принимал `C:\…` и UNC без настройки,
/// угадывая стиль по виду строки. Теперь `C:\…` принимается только сервером с
/// `hostPaths: HostPaths.windows`, а без него (умолчание `HostPaths.posix`)
/// даёт `-32602`; UNC на Windows-хосте не поддерживается (Q1).
void main() {
  group('hostPaths: HostPaths.windows', () {
    late HostPathsHarness h;

    setUp(() async {
      h = await HostPathsHarness.start(hostPaths: HostPaths.windows);
      await h.initialize();
    });

    tearDown(() => h.dispose());

    for (final cwd in [
      r'C:\Users\user\Projects\demo',
      'C:/Users/user/Projects/demo',
    ]) {
      test('session/new accepts the absolute cwd $cwd', () async {
        final response = await h.sessionNew(cwd);

        expect(response.errorCode, isNull);
        expect(h.runtime.specs.single.cwd, '/c/Users/user/Projects/demo');
      });

      test('session/list accepts the absolute cwd $cwd', () async {
        final response = await h.client.request('session/list', {'cwd': cwd});

        expect(response.errorCode, isNull);
      });
    }

    for (final cwd in ['demo', r'.\demo', '../demo', r'C:demo', '']) {
      test('session/new rejects the relative cwd "$cwd"', () async {
        final response = await h.sessionNew(cwd);

        expect(response.errorCode, -32602);
        expect(response.error?.message, contains('absolute'));
      });
    }

    test('a POSIX path is not absolute on a Windows host', () async {
      final response = await h.sessionNew('/work/demo');

      expect(response.errorCode, -32602);
      expect(response.error?.message, 'cwd must be an absolute path');
    });

    test(r'a UNC path is not supported on a Windows host', () async {
      final response = await h.sessionNew(r'\\server\share\demo');

      expect(response.errorCode, -32602);
      expect(
        response.error?.message,
        'cwd is not supported: UNC and device paths',
      );
    });
  });

  group('without hostPaths (the default is POSIX)', () {
    late HostPathsHarness h;

    setUp(() async {
      h = await HostPathsHarness.start();
      await h.initialize();
    });

    tearDown(() => h.dispose());

    test('session/new accepts /work/demo', () async {
      final response = await h.sessionNew('/work/demo');

      expect(response.errorCode, isNull);
      expect(h.runtime.specs.single.cwd, '/work/demo');
    });

    test('session/list accepts /work/demo', () async {
      final response = await h.client.request('session/list', {
        'cwd': '/work/demo',
      });

      expect(response.errorCode, isNull);
    });

    for (final cwd in [
      r'C:\Users\user\Projects\demo',
      'C:/Users/user/Projects/demo',
      r'\\server\share\demo',
    ]) {
      test('session/new rejects $cwd: it is not a POSIX path', () async {
        final response = await h.sessionNew(cwd);

        expect(response.errorCode, -32602);
        expect(response.error?.message, 'cwd must be an absolute path');
        expect(h.runtime.specs, isEmpty);
      });

      test('session/list rejects $cwd', () async {
        final response = await h.client.request('session/list', {'cwd': cwd});

        expect(response.errorCode, -32602);
        expect(response.error?.message, 'cwd must be an absolute path');
      });
    }

    for (final cwd in ['demo', r'.\demo', '../demo', r'C:demo', '']) {
      test('session/new rejects the relative cwd "$cwd"', () async {
        final response = await h.sessionNew(cwd);

        expect(response.errorCode, -32602);
        expect(response.error?.message, contains('absolute'));
      });
    }
  });
}
