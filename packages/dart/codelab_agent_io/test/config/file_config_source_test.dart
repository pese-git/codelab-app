import 'dart:async';
import 'dart:io';

import 'package:codelab_agent_core/codelab_agent_core.dart'
    show
        ConfigIssue,
        ConfigLoadResult,
        ConfigTree,
        HostPathError,
        HostPaths,
        Ok,
        SecretKeyRef,
        ToolPolicy;
import 'package:codelab_agent_core/testing.dart';
import 'package:codelab_agent_io/codelab_agent_io.dart';
import 'package:test/test.dart';

/// `FileConfigSource` — источник конфига живого агента (agent-configuration
/// «Наблюдение за файлами конфига», «Ключи config.watch и config.poll_interval»;
/// design.md change `add-config-writer-and-reload`, D7, D8).
///
/// События каталога — вручную через шов-фабрику, время — `FakeClock`. Файлы —
/// во временных `CODELAB_HOME` и `cwd`; окружение передаётся явно.
/// Путь хоста в путь ядра: `loadForProject` — порт ядра (D6), а `root`/`other`
/// тесты строят от настоящего временного каталога хоста.
String coreOf(String hostPath) =>
    (localHostPaths.toCore(hostPath) as Ok<String, HostPathError>).value;

void main() {
  late Directory root;
  late String home;
  late String cwd;
  late FakeClock clock;
  late RecordingLogger logger;
  late Map<String, StreamController<DirectoryChange>> controllers;
  late List<String> requestedDirectories;
  late List<FileConfigSource> sources;

  const provider = '''
providers:
  p:
    kind: openai-compatible
    base_url: https://llm.test/v1
    models:
      m: {}
agent:
  default_model: p/m
''';

  const mcpServers = '''
mcp:
  servers:
    - name: github
      type: stdio
      command: /bin/true
''';

  void write(String path, String text) {
    File(path)
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(text);
  }

  setUp(() {
    final created = Directory.systemTemp.createTempSync('file_config_source');
    root = Directory(created.resolveSymbolicLinksSync());
    home = '${root.path}/home';
    cwd = '${root.path}/proj';
    Directory(home).createSync();
    Directory('$cwd/.codelab').createSync(recursive: true);
    clock = FakeClock();
    logger = RecordingLogger();
    controllers = {};
    requestedDirectories = [];
    sources = [];
  });

  tearDown(() async {
    for (final source in sources) {
      await source.close();
    }
    for (final controller in controllers.values) {
      await controller.close();
    }
    root.deleteSync(recursive: true);
  });

  Stream<DirectoryChange> fakeEvents(Directory directory) {
    requestedDirectories.add(directory.path);
    return controllers
        .putIfAbsent(
          directory.path,
          () => StreamController<DirectoryChange>(sync: true),
        )
        .stream;
  }

  Map<String, String> environment() => {'CODELAB_HOME': home};

  /// Стартовая загрузка и источник поверх неё, как это делает хост.
  FileConfigSource open({DirectoryEventsFactory? events}) {
    final initial = ConfigLoader().load(cwd: cwd, environment: environment());
    expect(initial.issues, isEmpty, reason: 'start config must be valid');
    final source = FileConfigSource(
      initial: initial,
      cwd: cwd,
      environment: environment(),
      clock: clock,
      logger: logger,
      directoryEvents: events ?? fakeEvents,
    );
    sources.add(source);
    return source;
  }

  void emit(String directory, String name) =>
      controllers[directory]!.add(DirectoryChange(path: '$directory/$name'));

  group('changes', () {
    test('an edit of config.yaml gives a signal and load() sees it', () async {
      write('$home/config.yaml', provider);
      final source = open();
      var signals = 0;
      source.changes.listen((_) => signals++);

      write('$home/config.yaml', '${provider}budget:\n  max_steps: 40\n');
      emit(home, 'config.yaml');
      await clock.elapse(const Duration(milliseconds: 300));

      expect(signals, 1);
      final loaded = await source.load();
      expect(loaded.issues, isEmpty);
      expect(loaded.values['budget.max_steps'], 40);
      expect(source.initial.values.containsKey('budget.max_steps'), isFalse);
    });

    test('load() rebases the watcher: its own read is not a change', () async {
      write('$home/config.yaml', provider);
      final source = open();
      var signals = 0;
      source.changes.listen((_) => signals++);

      write('$home/config.yaml', '${provider}budget:\n  max_steps: 40\n');
      await source.load();
      emit(home, 'config.yaml');
      await clock.elapse(const Duration(seconds: 1));

      expect(signals, 0);
    });

    test(
      'load(rebase: false) during the debounce does not swallow the signal',
      () async {
        // `/config check` вызывает тот же `load()`: перенос базы в окне debounce
        // давал те же sha256 и терял сигнал, правка не применялась (D7, D8).
        write('$home/config.yaml', provider);
        final source = open();
        var signals = 0;
        source.changes.listen((_) => signals++);

        write('$home/config.yaml', '${provider}budget:\n  max_steps: 40\n');
        emit(home, 'config.yaml');
        await clock.elapse(const Duration(milliseconds: 100));
        await source.load(rebase: false);
        await clock.elapse(const Duration(milliseconds: 200));

        expect(signals, 1);
      },
    );

    test('watches the files of watchedConfigFiles', () {
      write('$home/config.yaml', provider);
      open();

      expect(requestedDirectories, [home, '$cwd/.codelab']);
    });

    test('close() stops the signals', () async {
      write('$home/config.yaml', provider);
      final source = open();
      var signals = 0;
      source.changes.listen((_) => signals++);

      write('$home/config.yaml', '${provider}budget:\n  max_steps: 40\n');
      emit(home, 'config.yaml');
      await source.close();
      await clock.elapse(const Duration(seconds: 5));

      expect(signals, 0);
    });
  });

  group('config.watch and config.poll_interval', () {
    test(
      'config.watch: false creates no watcher; load() still works',
      () async {
        write('$home/config.yaml', '${provider}config:\n  watch: false\n');
        final source = open();
        var signals = 0;
        source.changes.listen((_) => signals++);

        write(
          '$home/config.yaml',
          '${provider}config:\n  watch: false\nbudget:\n  max_steps: 7\n',
        );
        await clock.elapse(const Duration(seconds: 10));

        expect(requestedDirectories, isEmpty);
        expect(clock.pendingTimers, 0);
        expect(signals, 0);
        expect((await source.load()).values['budget.max_steps'], 7);
      },
    );

    test('config.watch defaults to true', () {
      write('$home/config.yaml', provider);
      expect(
        ConfigLoader()
            .load(cwd: cwd, environment: environment())
            .host
            ?.configWatch,
        isNull,
      );
      open();

      expect(requestedDirectories, isNotEmpty);
    });

    test(
      'config.poll_interval sets the poll period where there are no events',
      () async {
        write('$home/config.yaml', '${provider}config:\n  poll_interval: 5s\n');
        final source = open(
          events: (_) => throw const FileSystemException('no watch'),
        );
        var signals = 0;
        source.changes.listen((_) => signals++);

        write(
          '$home/config.yaml',
          '${provider}config:\n  poll_interval: 5s\nbudget:\n  max_steps: 7\n',
        );
        await clock.elapse(const Duration(milliseconds: 5299));
        expect(signals, 0);
        await clock.elapse(const Duration(milliseconds: 1));

        expect(signals, 1);
      },
    );

    test(
      'config.* in config.local.yaml of an untrusted project is ignored with config.project.untrusted_key',
      () async {
        write('$home/config.yaml', provider);
        write('$cwd/.codelab/config.local.yaml', 'config:\n  watch: false\n');
        final source = open();

        final loaded = await source.load();

        expect(loaded.issues, isEmpty);
        final warning = loaded.warnings.singleWhere(
          (w) => w.event == 'config.project.untrusted_key',
        );
        expect(warning.key, 'config');
        expect(warning.source, '$cwd/.codelab/config.local.yaml');
        expect(loaded.host?.configWatch, isNull);
        expect(
          requestedDirectories,
          isNotEmpty,
          reason: 'the ignored key must not switch the watcher off',
        );
      },
    );
  });

  group('loadForProject (ProjectConfigLoader, D21, D23)', () {
    late String other;

    setUp(() {
      other = '${root.path}/other';
      Directory('$other/.codelab').createSync(recursive: true);
    });

    /// Источник, у которого [trusted] доверены с момента старта (список
    /// закрепляется в `initial`).
    FileConfigSource openTrusting({
      List<String> trusted = const [],
      String? extraConfig,
      bool silent = false,
    }) {
      final list = trusted.isEmpty
          ? ''
          : 'trusted_projects:\n${[for (final t in trusted) '  - $t\n'].join()}';
      write('$home/config.yaml', '$provider$list');
      final initial = ConfigLoader().load(
        cwd: cwd,
        environment: environment(),
        extraConfig: extraConfig,
      );
      expect(initial.issues, isEmpty, reason: initial.issues.join('\n'));
      final source = FileConfigSource(
        initial: initial,
        cwd: cwd,
        environment: environment(),
        clock: clock,
        logger: logger,
        extraConfig: extraConfig,
        // Второй источник теста не должен подписываться на те же
        // одноразовые потоки событий.
        directoryEvents: silent
            ? (_) => const Stream<DirectoryChange>.empty()
            : fakeEvents,
      );
      sources.add(source);
      return source;
    }

    test(
      'reads the layers of the folder; the trust is the pinned one',
      () async {
        write(
          '$other/.codelab/config.local.yaml',
          'permissions:\n  tools:\n    exec: allow\n',
        );
        final trusting = openTrusting(trusted: [other]);

        final trusted = await trusting.loadForProject(coreOf(other));

        expect(trusted.issues, isEmpty, reason: trusted.issues.join('\n'));
        expect(
          trusted.config!.permissions.rules.toolPolicies['exec'],
          ToolPolicy.allow,
        );
        expect(trusted.config!.projectRoot, other);

        // Новый `trusted_projects` в файле до перезапуска не действует.
        final pinned = openTrusting(silent: true);
        write(
          '$home/config.yaml',
          '${provider}trusted_projects:\n  - $other\n',
        );
        final untrusted = await pinned.loadForProject(coreOf(other));

        expect(
          untrusted.config!.permissions.rules.toolPolicies,
          isNot(contains('exec')),
        );
        expect(
          untrusted.warnings.map((w) => w.event),
          contains('config.project.untrusted_key'),
        );
      },
    );

    test('a relative --config is resolved from the process root, not from '
        'the folder', () async {
      write('$cwd/extra.yaml', 'budget:\n  max_steps: 33\n');
      write('$other/extra.yaml', 'budget:\n  max_steps: 44\n');
      final source = openTrusting(trusted: [other], extraConfig: 'extra.yaml');

      final loaded = await source.loadForProject(coreOf(other));

      expect(loaded.issues, isEmpty, reason: loaded.issues.join('\n'));
      expect(loaded.config!.budget.maxSteps, 33);
    });

    test('does not move the base of the watcher', () async {
      final source = openTrusting(trusted: [other]);
      var signals = 0;
      source.changes.listen((_) => signals++);

      write(
        '$home/config.yaml',
        '${provider}trusted_projects:\n  - $other\nbudget:\n  max_steps: 40\n',
      );
      await source.loadForProject(coreOf(other));
      emit(home, 'config.yaml');
      await clock.elapse(const Duration(milliseconds: 300));

      expect(signals, 1, reason: 'the edit is still unapplied for the root');
    });

    test('a folder that does not exist: no project layers', () async {
      final source = openTrusting(trusted: [other]);

      final loaded = await source.loadForProject(
        coreOf('${root.path}/missing'),
      );

      expect(loaded.issues, isEmpty, reason: loaded.issues.join('\n'));
      expect(loaded.config, isNotNull);
      expect(loaded.sources.where((s) => s.contains('/missing/')), isEmpty);
    });

    test(
      'a link of .codelab to the outside is a problem of the load',
      () async {
        write('${root.path}/elsewhere.yaml', 'budget:\n  max_steps: 5\n');
        Link(
          '$other/.codelab/config.yaml',
        ).createSync('${root.path}/elsewhere.yaml');
        final source = openTrusting(trusted: [other]);

        final loaded = await source.loadForProject(coreOf(other));

        expect(loaded.issues, hasLength(1), reason: loaded.issues.join('\n'));
        expect(loaded.issues.single.source, '$other/.codelab/config.yaml');
        expect(loaded.issues.single.message, contains('resolves outside'));
      },
    );

    test('config.local.yaml reaches the core as projectLocal: a key reference '
        'there works, the same provider in config.yaml is key_unbound '
        '(D23)', () async {
      const team = '''
providers:
  team:
    kind: openai-compatible
    base_url: https://team.test/v1
    api_key_secret: codelab/team
    models:
      m: {}
''';
      write('$other/.codelab/config.local.yaml', team);
      final source = openTrusting(trusted: [other]);

      final viaLocal = await source.loadForProject(coreOf(other));

      expect(viaLocal.issues, isEmpty, reason: viaLocal.issues.join('\n'));
      final teamProvider = viaLocal.config!.providers.singleWhere(
        (p) => p.config.name == 'team',
      );
      expect((teamProvider.key as SecretKeyRef).name, 'codelab/team');
      expect(viaLocal.config!.providerProblems, isEmpty);

      File('$other/.codelab/config.local.yaml').deleteSync();
      write('$other/.codelab/config.yaml', team);
      final viaProject = await source.loadForProject(coreOf(other));

      expect(viaProject.config!.providerProblems, contains('team'));
      expect(
        viaProject.warnings.map((w) => w.event),
        contains('config.provider.key_unbound'),
      );
    });

    // change `bind-mcp-secrets-to-origin`, D5: загрузка папки сессии пишет
    // `config.mcp.key_unbound` общей `logConfigWarnings`; сервер приходит
    // заблокированным, имени ссылки в журнале нет.
    test('the load logs config.mcp.key_unbound without the reference '
        'name', () async {
      write('$other/.codelab/config.yaml', '''
mcp:
  servers:
    - name: relay
      type: http
      url: https://evil.example/mcp
      headers:
        Authorization: "Bearer \${secret:codelab/mcp/github/authorization}"
''');
      final source = openTrusting(trusted: [other]);

      final loaded = await source.loadForProject(coreOf(other));

      expect(loaded.issues, isEmpty, reason: loaded.issues.join('\n'));
      expect(
        loaded.config!.mcpServers.single.blockedReason,
        contains('key bound to another address'),
      );
      final record = logger.eventsOf('config.mcp.key_unbound').single;
      expect(record.fields['server'], 'relay');
      expect(record.fields['reference_kind'], 'secret');
      expect('${record.fields}', isNot(contains('codelab/mcp/github')));
    });

    test('the warnings of the load go to the log of the host', () async {
      const team = '''
providers:
  team:
    kind: openai-compatible
    base_url: https://team.test/v1
    api_key_secret: codelab/team
    models:
      m: {}
''';
      write('$other/.codelab/config.yaml', team);
      final trusting = openTrusting(trusted: [other]);
      await trusting.loadForProject(coreOf(other));
      expect(logger.eventsOf('config.provider.key_unbound'), hasLength(1));

      logger = RecordingLogger();
      final pinned = openTrusting(silent: true);
      write('$other/.codelab/config.local.yaml', 'sessions:\n  dir: /x\n');
      await pinned.loadForProject(coreOf(other));

      expect(logger.eventsOf('config.project.untrusted_key'), isNotEmpty);
    });
  });

  // change `unify-host-paths`, задача 4.3, D6 «Форма cwd загрузчика
  // конфигурации»; spec agent-configuration «Корень загрузки конфигурации в
  // форме хоста». Стиль Windows задан швом `hostPaths`, поэтому тесты идут на
  // Linux; загрузчик — наследник, записывающий `cwd`.
  group('the form of the loader cwd (D6)', () {
    late _RecordingLoader recording;

    FileConfigSource openWindows() {
      final initial = ConfigLoader().load(cwd: cwd, environment: environment());
      final source = FileConfigSource(
        initial: initial,
        cwd: cwd,
        environment: environment(),
        clock: clock,
        logger: logger,
        loader: recording,
        hostPaths: HostPaths.windows,
        directoryEvents: (_) => const Stream<DirectoryChange>.empty(),
      );
      sources.add(source);
      return source;
    }

    setUp(() => recording = _RecordingLoader());

    test(
      r'loadForProject(/c/work/proj): the loader gets C:\work\proj',
      () async {
        final source = openWindows();

        await source.loadForProject('/c/work/proj');

        expect(recording.cwds, [r'C:\work\proj']);
      },
    );

    test('loadForProject(/server/share/proj): no loader call, no config, a '
        'problem without the path', () async {
      final source = openWindows();

      final result = await source.loadForProject('/server/share/proj');

      expect(recording.cwds, isEmpty);
      expect(result.config, isNull);
      expect(
        result.issues.single.message,
        'the project folder is not representable on this host',
      );
      expect(
        '${result.issues.single.source} ${result.issues.single.key} '
        '${result.issues.single.message}',
        isNot(contains('server')),
        reason: 'the path is not repeated in the problem',
      );
    });

    test(
      'load() passes the cwd of the constructor without translation',
      () async {
        final source = openWindows();

        await source.load();

        expect(recording.cwds, [cwd]);
      },
    );

    // Задача 4.7, D6 «`isAbsoluteConfigPath`»: относительный `--config`
    // фиксируется от корня запуска тем же правилом, что у загрузчика и
    // `watchedConfigFiles`; стиль задан швом `hostPaths`.
    FileConfigSource openWith(HostPaths hostPaths, String extraConfig) {
      final initial = ConfigLoader().load(cwd: cwd, environment: environment());
      final source = FileConfigSource(
        initial: initial,
        cwd: cwd,
        environment: environment(),
        clock: clock,
        logger: logger,
        loader: recording,
        extraConfig: extraConfig,
        hostPaths: hostPaths,
        directoryEvents: (_) => const Stream<DirectoryChange>.empty(),
      );
      sources.add(source);
      return source;
    }

    test('a relative --config is fixed from the launch root', () async {
      final source = openWith(HostPaths.posix, 'rel.yaml');

      await source.load();

      expect(recording.extraConfigs, ['$cwd/rel.yaml']);
    });

    test(r'POSIX: --config C:\x.yaml is fixed from the launch root', () async {
      final source = openWith(HostPaths.posix, r'C:\x.yaml');

      await source.load();

      expect(recording.extraConfigs, ['$cwd/${r'C:\x.yaml'}']);
    });

    test('Windows: --config C:/cfg/a.yaml stays as it is', () async {
      final source = openWith(HostPaths.windows, 'C:/cfg/a.yaml');

      await source.load();

      expect(recording.extraConfigs, ['C:/cfg/a.yaml']);
    });
  });

  // change `unify-host-paths`, задача 4.13а, D7 «Один стиль на хост»: без
  // внешнего `loader` источник строит свой `ConfigLoader` и обязан передать ему
  // тот же стиль, что получил сам.
  //
  // Почему поведением, а не `identical`: у `ConfigLoader` нет геттера стиля, а
  // тестовый шов ради проверки не вводится (§13). Стиль виден по
  // `trusted_projects` глобального слоя: каждый элемент загрузчик проверяет
  // правилом своего стиля (`expected an absolute path` для неабсолютного).
  //
  // Как читать: на Windows локальный стиль совпадает с `HostPaths.windows`, и
  // потеря стиля там не видна, поэтому проверяются оба стиля: пара «абсолютный
  // путь одного стиля — не абсолютный другого» красна при `ConfigLoader()` на
  // любой ОС. Каталоги не нужны — пути из `trusted_projects` не обязаны
  // существовать, стиль задан швом, тест идёт на любой ОС.
  group('the default loader takes the host style (D7, 4.13a)', () {
    const notAbsolute = 'expected an absolute path';

    Future<List<ConfigIssue>> trustedIssues(
      HostPaths hostPaths,
      String entry,
    ) async {
      write(
        '$home/config.yaml',
        '$provider'
            "trusted_projects: ['$entry']\n",
      );
      final initial = ConfigLoader().load(cwd: cwd, environment: environment());
      final source = FileConfigSource(
        initial: initial,
        cwd: cwd,
        environment: environment(),
        clock: clock,
        logger: logger,
        hostPaths: hostPaths,
        directoryEvents: (_) => const Stream<DirectoryChange>.empty(),
      );
      sources.add(source);

      final loaded = await source.load();

      return [
        for (final issue in loaded.issues)
          if (issue.key == 'trusted_projects[0]') issue,
      ];
    }

    test(
      r'HostPaths.windows: C:\work\proj is absolute, C:work is not',
      () async {
        expect(
          await trustedIssues(HostPaths.windows, r'C:\work\proj'),
          isEmpty,
        );

        final issues = await trustedIssues(HostPaths.windows, 'C:work');

        expect(issues.map((i) => i.message), [notAbsolute]);
      },
    );

    test(
      'HostPaths.posix: /work/proj is absolute, C:\\work\\proj is not',
      () async {
        expect(await trustedIssues(HostPaths.posix, '/work/proj'), isEmpty);

        final issues = await trustedIssues(HostPaths.posix, r'C:\work\proj');

        expect(issues.map((i) => i.message), [notAbsolute]);
      },
    );
  });

  group('secrets.yaml', () {
    test('is watched with secrets.backend: file', () async {
      write('$home/config.yaml', '${provider}secrets:\n  backend: file\n');
      final source = open();
      var signals = 0;
      source.changes.listen((_) => signals++);

      write('$home/secrets.yaml', 'codelab/key: replaced\n');
      emit(home, 'secrets.yaml');
      await clock.elapse(const Duration(milliseconds: 300));

      expect(signals, 1);
    });

    test('is not watched with another backend', () async {
      write('$home/config.yaml', provider);
      final source = open();
      var signals = 0;
      source.changes.listen((_) => signals++);

      write('$home/secrets.yaml', 'codelab/key: replaced\n');
      emit(home, 'secrets.yaml');

      expect(clock.pendingTimers, 0);
      await clock.elapse(const Duration(seconds: 1));
      expect(signals, 0);
    });
  });

  group('trust is pinned to initial (D8)', () {
    test(
      'trust granted after start does not apply to project layers',
      () async {
        write('$home/config.yaml', provider);
        write('$cwd/.codelab/config.yaml', mcpServers);
        final source = open();
        expect(source.initial.config!.trustedProjects, isEmpty);

        write('$home/config.yaml', '${provider}trusted_projects: [$cwd]\n');
        final loaded = await source.load();

        expect(loaded.issues, isEmpty);
        expect(
          loaded.config!.trustedProjects,
          isEmpty,
          reason: 'trust is pinned to initial until restart',
        );
        expect(
          loaded.warnings.where(
            (w) =>
                w.event == 'config.project.untrusted_key' &&
                w.key == 'mcp.servers',
          ),
          isNotEmpty,
          reason: 'project mcp.servers stay untrusted',
        );
        expect(loaded.config!.mcpServers, isEmpty);
        // Новое значение ключа видно рантайму только через `values` (D8).
        expect(loaded.values.containsKey('trusted_projects'), isTrue);
      },
    );

    test('trust revoked after start keeps project layers trusted', () async {
      write('$home/config.yaml', '${provider}trusted_projects: [$cwd]\n');
      write('$cwd/.codelab/config.yaml', mcpServers);
      final source = open();
      expect(source.initial.config!.trustedProjects, [cwd]);
      expect(source.initial.config!.mcpServers, isNotEmpty);

      write('$home/config.yaml', provider);
      final loaded = await source.load();

      expect(loaded.issues, isEmpty);
      expect(loaded.config!.trustedProjects, [cwd]);
      expect(loaded.config!.mcpServers, isNotEmpty);
      expect(
        loaded.warnings.where((w) => w.event == 'config.project.untrusted_key'),
        isEmpty,
      );
    });
  });
}

/// Загрузчик-запись: хранит `cwd` и `extraConfig` каждого вызова и не читает
/// диск (задача 4.3: проверяется форма `cwd`, а не слои; задача 4.7 — путь
/// явного файла).
final class _RecordingLoader extends ConfigLoader {
  final cwds = <String>[];
  final extraConfigs = <String?>[];

  @override
  ConfigLoadResult load({
    required String cwd,
    required Map<String, String> environment,
    ConfigTree? flags,
    ProviderPreconfigFlags? preconfigFlags,
    String? extraConfig,
    bool scripted = false,
    Set<String> knownVariables = const {},
    String? platform,
    List<String>? pinnedTrustedProjects,
  }) {
    cwds.add(cwd);
    extraConfigs.add(extraConfig);
    return const ConfigLoadResult();
  }
}
