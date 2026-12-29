import 'dart:convert';
import 'dart:io';

import 'package:codelab_agent/codelab_agent.dart';
import 'package:codelab_agent_core/testing.dart';
import 'package:codelab_agent_io/codelab_agent_io.dart'
    show LocalExecutionEnv, localHostPaths;
import 'package:test/test.dart';

import 'support/build_host.dart';

/// Один стиль путей на хост бинаря (design.md change `unify-host-paths`, D7
/// «Один стиль на хост»; аналог spec embedded-agent «Один стиль путей у
/// сервера и окружения»; задача 3.5).
///
/// Почему: если сервер (`windows`) и окружение (`posix`) разойдутся, сервер
/// передаст ядру `/c/proj`, а окружение отдаст его `dart:io` как `\c\proj`.
/// Хост берёт `localHostPaths` один раз и передаёт экземпляр явно. `HostPaths`
/// — константы без `==`, поэтому `same` фактически сравнивает вариант стиля
/// (`posix`/`windows`): именно его расхождение и ловит тест.
void main() {
  late Directory temp;

  setUp(() => temp = Directory.systemTemp.createTempSync('codelab_agent_hp_'));

  tearDown(() => temp.deleteSync(recursive: true));

  test('server, base env and the session env factory share one HostPaths '
      'instance', () async {
    final script = File('${temp.path}/script.json')
      ..writeAsStringSync(
        jsonEncode({
          'llm': {'steps': <Object?>[]},
        }),
      );
    final host = await buildHost(
      parseServeArgs(
        ['serve', '--stdio', '--llm-script', script.path],
        environment: {'CODELAB_HOME': '${temp.path}/home'},
      ),
      cwd: temp.path,
      logger: RecordingLogger(),
    );
    addTearDown(() => host.shutdown(grace: Duration.zero));

    final base = host.baseEnv as LocalExecutionEnv;
    final listing = host.serverConfig.localListing!('/') as LocalExecutionEnv;

    expect(host.serverConfig.hostPaths, same(localHostPaths));
    expect(base.hostPaths, same(host.serverConfig.hostPaths));
    expect(listing.hostPaths, same(host.serverConfig.hostPaths));
  });
}
