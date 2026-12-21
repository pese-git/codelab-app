import 'dart:io';

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_core/testing.dart';
import 'package:codelab_agent_io/codelab_agent_io.dart'
    show LocalExecutionEnv, localHostPaths;
import 'package:codelab_embedded/codelab_embedded.dart';
import 'package:codelab_embedded/io.dart';
import 'package:codelab_embedded/testing.dart';
import 'package:http/http.dart' as web;
import 'package:http/testing.dart';
import 'package:test/test.dart';

/// Папка запуска и стиль путей открывателей встроенного агента (spec
/// embedded-agent «Папка запуска встроенного агента вне модели путей»,
/// сценарии «Папка запуска на UNC» и «Один стиль путей у сервера и
/// окружения»; design.md change `unify-host-paths`, D6 «Рабочий каталог
/// хоста», D7 «Один стиль на хост»; задача 3.5).
///
/// Швы теста: `hostPaths` открывателя (на Linux `HostPaths.windows` проверяет
/// ветку Windows) и `onAssembled` — наблюдатель за конфигурацией и службами,
/// которые открыватель передал сборке агента.
void main() {
  late Directory temp;
  late String home;
  late RecordingLogger logger;
  EmbeddedAgent? agent;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('codelab_opener_hp_');
    home = '${temp.path}/home';
    Directory(home).createSync();
    logger = RecordingLogger();
  });

  tearDown(() async {
    await agent?.dispose();
    agent = null;
    temp.deleteSync(recursive: true);
  });

  web.Client noNetwork() =>
      MockClient((_) async => throw StateError('no network'));

  test(r'cwd \\server\share\proj: EmbeddedAgentConfigException with the cwd '
      'source and the reason, ConfigLoader is not called', () async {
    // Битый конфиг: вызови открыватель `ConfigLoader`, в проблемах был бы его
    // источник, а не только `cwd`.
    File('$home/config.yaml').writeAsStringSync('budget: [\n');
    final opener = localEmbeddedAgentOpener(
      environment: {'CODELAB_HOME': home},
      logger: logger,
      httpClient: noNetwork(),
      hostPaths: HostPaths.windows,
    );

    Object? thrown;
    try {
      agent = await opener(
        cwd: r'\\server\share\proj',
        hostProfile: 'embedded-cli',
      );
    } on Object catch (error) {
      thrown = error;
    }

    expect(thrown, isA<EmbeddedAgentConfigException>());
    final error = thrown! as EmbeddedAgentConfigException;
    expect(error.issues, hasLength(1));
    expect(error.issues.single.source, 'cwd');
    expect(
      error.issues.single.message,
      'the working directory is not supported: UNC and device paths',
    );
    // Путь не попадает ни в проблему, ни в текст для баннера и stderr.
    expect(error.message, isNot(contains('server')));
    expect(error.message, isNot(contains('config.yaml:')));
    // Журнал пуст: загрузка конфига не начиналась.
    expect(logger.records, isEmpty);
  });

  test(r'cwd C:\work\proj passes the check: the config is loaded next (the '
      'broken config is reported, not the directory)', () async {
    File('$home/config.yaml').writeAsStringSync('budget: [\n');
    final opener = localEmbeddedAgentOpener(
      environment: {'CODELAB_HOME': home},
      logger: logger,
      httpClient: noNetwork(),
      hostPaths: HostPaths.windows,
    );

    Object? thrown;
    try {
      agent = await opener(cwd: r'C:\work\proj', hostProfile: 'embedded-cli');
    } on Object catch (error) {
      thrown = error;
    }

    expect(thrown, isA<EmbeddedAgentConfigException>());
    final issues = (thrown! as EmbeddedAgentConfigException).issues;
    expect(issues.map((i) => i.source), isNot(contains('cwd')));
  });

  // Задача 3.6з; spec agent-configuration «Непредставимый путь PERM-11 у
  // встроенного агента»; design.md change `unify-host-paths`, D6 «Ошибка пути
  // PERM-11 у хоста».
  //
  // Только на Windows: на POSIX временная папка (`/tmp/…`) при стиле
  // `HostPaths.windows` — не абсолютный путь Windows, и проверка папки запуска
  // отказывает раньше (источник `cwd`), до корней навыков. Преобразование
  // ошибки PERM-11 в `UsageError` на любой ОС проверяет тест бинаря.
  test(
    r'skills.extra_roots C:\skills\nul: EmbeddedAgentConfigException with '
    'the source, nothing is assembled and no resource is opened',
    skip: Platform.isWindows
        ? false
        : 'рабочий каталог POSIX не абсолютен для стиля Windows',
    () async {
      File('$home/config.yaml').writeAsStringSync(r'''
providers:
  p:
    kind: openai-compatible
    base_url: https://p.test/v1
    api_key_secret: codelab/p
    models:
      m: {}
agent:
  default_model: p/m
skills:
  extra_roots:
    - 'C:\skills\nul'
''');
      var assembled = 0;
      final opener = localEmbeddedAgentOpener(
        environment: {'CODELAB_HOME': home},
        logger: logger,
        httpClient: noNetwork(),
        hostPaths: HostPaths.windows,
        onAssembled: (_, _) => assembled++,
      );

      Object? thrown;
      try {
        agent = await opener(cwd: temp.path, hostProfile: 'embedded-cli');
      } on Object catch (error) {
        thrown = error;
      }

      expect(thrown, isA<EmbeddedAgentConfigException>());
      final issues = (thrown! as EmbeddedAgentConfigException).issues;
      expect(issues, hasLength(1));
      expect(issues.single.source, 'skills.extra_roots');
      expect(assembled, 0);
      // Хранилище секретов и журналы не открывались (ресурсов ещё нет).
      expect(logger.eventsOf('secrets.backend.selected'), isEmpty);
    },
  );

  group('one HostPaths instance for the server, the base env and the '
      'session env factory (scenario "Один стиль путей у сервера и '
      'окружения")', () {
    void expectOneStyle(
      EmbeddedAgentConfig config,
      EmbeddedHostServices services,
    ) {
      final base = services.baseEnv as LocalExecutionEnv;
      final session = services.localEnv('/') as LocalExecutionEnv;

      expect(config.hostPaths, same(localHostPaths));
      expect(base.hostPaths, same(config.hostPaths));
      expect(session.hostPaths, same(config.hostPaths));
    }

    test('localEmbeddedAgentOpener', () async {
      File('$home/config.yaml').writeAsStringSync('''
providers:
  p:
    kind: openai-compatible
    base_url: https://p.test/v1
    api_key_secret: codelab/p
    models:
      m: {}
agent:
  default_model: p/m
''');
      var inspected = 0;
      final opener = localEmbeddedAgentOpener(
        environment: {'CODELAB_HOME': home},
        logger: logger,
        httpClient: noNetwork(),
        onAssembled: (config, services) {
          inspected++;
          expectOneStyle(config, services);
        },
      );

      agent = await opener(cwd: temp.path, hostProfile: 'embedded-cli');

      expect(inspected, 1);
    });

    test('scriptedEmbeddedAgentOpener', () async {
      var inspected = 0;
      final opener = scriptedEmbeddedAgentOpener(
        llm: {'steps': <Object?>[]},
        codelabHome: home,
        logger: logger,
        onAssembled: (config, services) {
          inspected++;
          expectOneStyle(config, services);
        },
      );

      agent = await opener(cwd: temp.path, hostProfile: 'embedded-cli');

      expect(inspected, 1);
    });
  });
}
