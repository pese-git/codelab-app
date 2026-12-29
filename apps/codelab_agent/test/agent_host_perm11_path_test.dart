import 'dart:io';

import 'package:codelab_agent/codelab_agent.dart';
import 'package:codelab_agent_core/codelab_agent_core.dart' show HostPaths;
import 'package:codelab_agent_core/testing.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

/// Непредставимый путь PERM-11 у бинаря (spec agent-configuration, сценарий
/// «Непредставимый путь PERM-11 у бинаря»; design.md change
/// `unify-host-paths`, D6 «Ошибка пути PERM-11 у хоста»; задача 3.6з).
///
/// Почему: `agentConfigPathsFor` бросает `ConfigUsageException`, если защищаемый
/// путь (здесь — абсолютный `skills.extra_roots` с недопустимым сегментом)
/// не переводится в путь ядра. Исключение, вышедшее из `AgentHost.build`
/// мимо `on UsageError`, ушло бы в `serve.failed` с кодом сбоя, а не в ошибку
/// использования `64`.
///
/// Стиль `HostPaths.windows` — шов теста: на Linux он проверяет ветку Windows.
void main() {
  late Directory temp;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('codelab_agent_perm11_');
    Directory('${temp.path}/home').createSync();
    File('${temp.path}/home/config.yaml').writeAsStringSync(r'''
providers:
  p:
    kind: openai-compatible
    base_url: https://llm.test/v1
    models:
      m: {}
agent:
  default_model: p/m
skills:
  extra_roots:
    - 'C:\skills\nul'
''');
  });

  tearDown(() => temp.deleteSync(recursive: true));

  ServeOptions options([List<String> extra = const []]) => parseServeArgs(
    ['serve', '--stdio', ...extra],
    environment: {'CODELAB_HOME': '${temp.path}/home'},
  );

  test(r'AgentHost.build: skills.extra_roots C:\skills\nul is a UsageError, '
      'not a raw ConfigUsageException', () async {
    final serve = options();
    final http.Client client = MockClient(
      (_) async => throw StateError('no network'),
    );

    await expectLater(
      AgentHost.build(
        serve,
        logger: RecordingLogger(),
        loaded: loadServeConfig(serve, cwd: temp.path),
        cwd: temp.path,
        httpClient: client,
        hostPaths: HostPaths.windows,
      ),
      throwsA(isA<UsageError>()),
    );
  });

  // Процессный кейс идёт только на Windows: на POSIX временная папка
  // (`/tmp/…`) при стиле `HostPaths.windows` — не абсолютный путь Windows,
  // и проверка рабочего каталога отвечает кодом 64 раньше, чем дело доходит
  // до PERM-11 и журнала. Преобразование в `UsageError` проверяет тест выше
  // на любой ОС.
  test(
    r'runCodelabAgent: code 64 and the serve.usage log, not serve.failed',
    skip: Platform.isWindows
        ? false
        : 'рабочий каталог POSIX не абсолютен для стиля Windows',
    () async {
      final logFile = '${temp.path}/agent.log';

      final code = await runCodelabAgent(
        ['serve', '--stdio', '--log-file', logFile],
        environment: {'CODELAB_HOME': '${temp.path}/home'},
        workingDirectory: temp.path,
        hostPaths: HostPaths.windows,
      );

      expect(code, 64);
      final logged = File(logFile).readAsStringSync();
      expect(logged, contains('serve.usage'));
      expect(logged, isNot(contains('serve.failed')));
    },
  );
}
