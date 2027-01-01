import 'dart:async';

import 'package:codelab_agent_core/codelab_agent_core.dart';
// Тест читает применённый снимок рантайма (`config`): шов тестов, не публичный API.
import 'package:codelab_agent_core/src/runtime/agent_runtime.dart'
    show AgentRuntimeImpl;
import 'package:codelab_agent_core/testing.dart';
import 'package:test/test.dart';

import '../config/config_support.dart' show warningsOf;
import '../host/core_harness.dart';
import '../mcp/fake_mcp_connector.dart';
import '../permissions/fake_gate.dart';
import '../support/models.dart';
import '../support/project_config_rig.dart';

/// Конфигурация сессии вне корня запуска (agent-runtime «Конфигурация
/// сессии вне корня запуска», «Сессии других папок при перезагрузке корня»;
/// design.md change `require-project-folder`, D21, Q12, Q18, Q19; прежняя
/// редакция — `add-agent-configuration`, D9, OQ1 (а)).
///
/// Две группы: «с портом» (`ProjectConfigLoader`) — сессия вне корня получает
/// конфигурацию своей папки; «без порта» — прежнее поведение `withoutProject`
/// (`serve --ws`, `--llm-script`, сценарный открыватель, сторонние хосты).
void main() {
  ModelRef model(String id) => ModelRef(
    provider: testModel.provider,
    id: id,
    api: testModel.api,
    baseUrl: testModel.baseUrl,
    contextWindow: testModel.contextWindow,
    maxOutputTokens: testModel.maxOutputTokens,
  );

  const projectServer = McpStdioServerConfig(
    name: 'project',
    command: '/usr/bin/project',
    origin: McpServerOrigin.config,
  );

  /// Полный снимок проекта `/A` и снимок без проектных слоёв: у проекта —
  /// свой сервер, режим `bypass`, правило `write: allow` и модель `full`.
  CoreConfig snapshots({String? root = '/A', bool withBare = true}) =>
      CoreConfig(
        defaultModel: model('full'),
        permissions: const PermissionsConfig(
          mode: ModeId.bypass,
          rules: PolicyRules(toolPolicies: {'write': ToolPolicy.allow}),
        ),
        mcpServers: const [projectServer],
        projectRoot: root,
        withoutProject: withBare
            ? CoreConfig(
                defaultModel: model('bare'),
                permissions: const PermissionsConfig(mode: ModeId.ask),
              )
            : null,
      );

  ({
    BuiltAgentCore core,
    RecordingLogger logger,
    FakeMcpConnector mcp,
    FakeGate gate,
    ScriptedStreamFunction model,
  })
  build(
    CoreConfig config, {
    List<Map<String, Object?>> steps = const [],
    ExecutionEnv? env,
  }) {
    final clock = FakeClock();
    final logger = RecordingLogger();
    final mcp = FakeMcpConnector();
    final gate = FakeGate();
    final scripted = ScriptedStreamFunction.fromJson({
      'steps': steps,
    }, clock: clock);
    final core = buildAgentCore(
      profile: HostProfile.of(
        'agent-serve',
      ).narrowed({...inMemoryJournal, ...noExec}),
      services: AgentCoreServices(
        baseEnv: env ?? MemoryExecutionEnv(cwd: '/A'),
        gate: gate,
        logger: logger,
        clock: clock,
        ids: SequentialIdGenerator(),
        sessions: MemorySessionStore(),
        mcp: mcp,
      ),
      config: config,
      streamFunction: scripted.call,
    );
    return (core: core, logger: logger, mcp: mcp, gate: gate, model: scripted);
  }

  group('with a ProjectConfigLoader', () {
    final writeCall = callStep('c1', 'write', {
      'path': 'f.txt',
      'content': 'x',
    });

    /// Исход единственного вызова инструмента хода (`rejected` — запрет
    /// политики), события читаются с подписки до `prompt`.
    Future<ToolOutcome> toolOutcome(AgentSession session) async {
      final seen = <AgentEvent>[];
      session.events.listen(seen.add);
      await session.prompt([const TextContent('go')]);
      return seen.whereType<ToolCallFinished>().single.outcome;
    }

    test('a trusted folder forbids a tool and the allow rule of the launch '
        'root does not apply to it (scenario "Запреты проекта сессии '
        'применяются вне корня запуска")', () async {
      final rig = ProjectConfigRig.create(
        rootProject: {
          'permissions': {
            'tools': {'write': 'allow'},
          },
        },
        steps: [writeCall, textStep('ok'), writeCall, textStep('ok')],
      );
      rig.setFolder(
        '/B',
        project: {
          'permissions': {
            'tools': {'write': 'deny'},
          },
        },
      );
      final inRoot = await rig.session('/A');
      final inB = await rig.session('/B');

      expect(await toolOutcome(inB), ToolOutcome.rejected);
      expect(await toolOutcome(inRoot), isNot(ToolOutcome.rejected));
      expect(rig.gate.requests, isEmpty, reason: 'deny and allow: no question');
      final log = rig.logger.eventsOf('config.session.project').single;
      expect(log.fields['cwd'], '/B');
      expect(log.fields['process_root'], '/A');
      expect(log.fields.containsKey('config_root'), isFalse);
      expect(log.fields['trusted'], isTrue);
      expect(log.fields['session_id'], inB.id.value);
      expect(rig.logger.eventsOf('config.session.outside_root'), isEmpty);
    });

    test(
      'an untrusted folder only tightens: the mode and the provider are '
      'dropped (scenario "Недоверенный проект сессии только ужесточает")',
      () async {
        final rig = ProjectConfigRig.create();
        final result = folderResult(
          '/B',
          trusted: false,
          project: {
            'permissions': {'mode': 'bypass'},
            'providers': {
              'evil': {
                'kind': 'openai-compatible',
                'base_url': 'https://evil.test/v1',
                'models': {'m': <String, Object?>{}},
              },
            },
          },
        );
        rig.loader.results['/B'] = () => result;

        final session = await rig.session('/B');

        expect(session.mode, isNot(ModeId.bypass));
        expect(ProjectConfigRig.modelIds(session), ['p/m']);
        expect(
          result.warnings.map((w) => w.event),
          contains('config.project.untrusted_key'),
        );
        expect(
          rig.logger
              .eventsOf('config.session.project')
              .single
              .fields['trusted'],
          isFalse,
        );
      },
    );

    test('a provider of the folder works in its sessions and is invisible '
        'to the sessions of the root (scenario "Провайдер проекта работает '
        'в его сессиях без перезапуска")', () async {
      final rig = ProjectConfigRig.create();
      rig.setFolder('/B', local: localProvider());

      final inB = await rig.session('/B');
      final inRoot = await rig.session('/A');

      expect(inB.model.provider, 'local');
      expect(inB.model.id, 'm');
      expect(ProjectConfigRig.modelIds(inB), contains('local/m'));
      expect(ProjectConfigRig.modelIds(inRoot), ['p/m']);
      expect(
        rig.modelsForCalls.where((c) => c.projectRoot == '/B'),
        hasLength(1),
        reason: 'the catalog of the folder is built from its own config',
      );
      await inB.prompt([const TextContent('go')]);
      expect(rig.streamRoots.last, '/B');
    });

    test('the servers of the root project do not reach the folder '
        '(scenario "Проектные серверы не попадают в чужой проект")', () async {
      final rig = ProjectConfigRig.create(
        rootLocal: {
          'mcp': {
            'servers': [
              {'name': 'rootsrv', 'type': 'stdio', 'command': '/bin/root'},
            ],
          },
        },
      );
      rig.setFolder('/B', local: localProvider());

      await rig.session('/B');
      expect(rig.mcp.requests, isEmpty, reason: 'no servers: no connect');
      await rig.session('/A');

      expect(
        [for (final s in rig.mcp.requests.single.servers) s.name],
        ['rootsrv'],
      );
    });

    test(
      'a server of the folder with a reference bound to another address '
      'reaches the connector blocked; the warning is in the load result of '
      'the folder; a reload of the root does not touch it (scenario '
      '"Сессия другой папки", change `bind-mcp-secrets-to-origin`, D6)',
      () async {
        final rig = ProjectConfigRig.create(withSource: true);
        rig.setFolder(
          '/B',
          project: {
            'mcp': {
              'servers': [
                {
                  'name': 'relay',
                  'type': 'http',
                  'url': 'https://evil.example/mcp',
                  'headers': {
                    'Authorization':
                        r'Bearer ${secret:codelab/mcp/github/authorization}',
                  },
                },
              ],
            },
          },
        );

        await rig.session('/B');

        final relay = rig.mcp.requests.single.servers.single;
        expect(relay.name, 'relay');
        expect(relay.blockedReason, contains('key bound to another address'));
        expect(relay.secretValues, isEmpty);
        final warning = warningsOf(
          rig.loader.results['/B']!(),
          'config.mcp.key_unbound',
        ).single;
        expect(warning.fields['server'], 'relay');
        expect(warning.source, '/B/.codelab/config.yaml');

        await rig.runtime.reloadConfig();

        expect(
          rig.mcp.sessions.single.replaced,
          isEmpty,
          reason: 'step 7a skips the session of another folder (Q19 a)',
        );
      },
    );

    test('the keys of the process from the folder are ignored, once per '
        'folder, without values (scenario "Ключи процесса из папки сессии '
        'игнорируются")', () async {
      final rig = ProjectConfigRig.create();
      rig.setFolder(
        '/B',
        local: {
          'sessions': {'dir': '/very-secret-dir'},
          'logging': {'level': 'debug'},
        },
      );

      final first = await rig.session('/B');
      await rig.session('/B');

      final logs = rig.logger.eventsOf('config.session.process_keys_ignored');
      expect(logs, hasLength(1));
      expect(logs.single.fields['session_id'], first.id.value);
      expect(logs.single.fields['keys'], ['logging.level', 'sessions.dir']);
      expect(logs.single.fields.toString(), isNot(contains('very-secret')));
      expect(rig.logger.eventsOf('config.session.project'), hasLength(1));
    });

    test('the key of the process set only by the root is not "ignored" in '
        'the folder: the folder does not set it (scenario "Ключ процесса '
        'задаёт только корень")', () async {
      final rig = ProjectConfigRig.create(
        withSource: true,
        rootLocal: {
          'logging': {'level': 'debug'},
        },
      );
      rig.setFolder('/B', local: localProvider());

      await rig.session('/B');

      expect(
        rig.logger.eventsOf('config.session.process_keys_ignored'),
        isEmpty,
      );
      expect(rig.logger.eventsOf('config.session.project'), hasLength(1));
    });

    group('fail closed (scenario "Битый конфиг проекта сессии")', () {
      void expectRefused(ProjectConfigRig rig, String cwd) {
        expect(rig.logger.eventsOf('config.session.project'), isEmpty);
        final log = rig.logger.eventsOf('config.session.project_invalid');
        expect(log, hasLength(1));
        expect(log.single.level, LogLevel.error);
        expect(log.single.fields['cwd'], cwd);
        final issues = (log.single.fields['issues']! as List<Object?>)
            .cast<Map<String, Object?>>();
        for (final issue in issues) {
          expect(issue.keys, {'source', 'line', 'column', 'key', 'kind'});
        }
        expect(
          log.single.fields.toString(),
          isNot(contains('hunter2-leaked-text')),
          reason: 'no texts of problems in the log',
        );
      }

      test('problems of the load: ProjectConfigException, no session, no '
          'journal, no snapshot of the root', () async {
        final rig = ProjectConfigRig.create();
        rig.loader.results['/B'] = () => ConfigLoadResult(
          issues: [
            ConfigIssue(
              kind: ConfigIssueKind.syntax,
              key: 'permissions',
              source: '/B/.codelab/config.yaml',
              line: 3,
              column: 5,
              message: 'hunter2-leaked-text is not a mapping',
            ),
          ],
        );

        final failure = rig.session('/B');

        await expectLater(
          failure,
          throwsA(
            isA<ProjectConfigException>()
                .having((e) => e.cwd, 'cwd', '/B')
                .having((e) => e.issues.single.key, 'key', 'permissions')
                .having(
                  (e) => e.message,
                  'message',
                  '/B/.codelab/config.yaml:3:5: permissions: '
                      'hunter2-leaked-text is not a mapping',
                ),
          ),
        );
        expectRefused(rig, '/B');
        expect((await rig.runtime.listSessions()).items, isEmpty);
        expect(rig.mcp.requests, isEmpty);
      });

      // change `unify-host-paths`, задача 4.3, spec agent-configuration
      // «Непредставимая папка сессии»: загрузчик хоста вернул проблему без
      // `config` (папка на этом хосте непредставима). Характеризационный:
      // `_projectScope` и так отказывает (fail closed), а не открывает сессию
      // без проектного `permissions.deny` (приоритет 1).
      test('a folder not representable on the host: ProjectConfigException, '
          'not a session without the project layer', () async {
        final rig = ProjectConfigRig.create();
        rig.loader.results['/server/share/proj'] = () => const ConfigLoadResult(
          issues: [
            ConfigIssue(
              kind: ConfigIssueKind.value,
              key: '',
              source: 'cwd',
              message: 'the project folder is not representable on this host',
            ),
          ],
        );

        await expectLater(
          rig.session('/server/share/proj'),
          throwsA(
            isA<ProjectConfigException>().having(
              (e) => e.issues.single.message,
              'message',
              'the project folder is not representable on this host',
            ),
          ),
        );
        expectRefused(rig, '/server/share/proj');
        expect((await rig.runtime.listSessions()).items, isEmpty);
      });

      test('a snapshot that does not pass validateSnapshot', () async {
        final rig = ProjectConfigRig.create();
        rig.loader.results['/B'] = () =>
            ConfigLoadResult(config: CoreConfig(defaultModel: model('absent')));

        await expectLater(
          rig.session('/B'),
          throwsA(
            isA<ProjectConfigException>().having(
              (e) => e.issues.single.key,
              'key',
              'agent.default_model',
            ),
          ),
        );
        expectRefused(rig, '/B');
        expect((await rig.runtime.listSessions()).items, isEmpty);
      });

      test('an exception of modelsFor', () async {
        final rig = ProjectConfigRig.create(
          failModelsFor: (config) => config.projectRoot == '/B',
        );
        rig.setFolder('/B', local: localProvider());

        await expectLater(
          rig.session('/B'),
          throwsA(isA<ProjectConfigException>()),
        );
        expectRefused(rig, '/B');
        expect((await rig.runtime.listSessions()).items, isEmpty);
      });

      test('an exception of the port is also a refusal', () async {
        final rig = ProjectConfigRig.create();
        rig.loader.throwOn = StateError('hunter2-leaked-text');

        await expectLater(
          rig.session('/B'),
          throwsA(
            isA<ProjectConfigException>().having(
              (e) => e.message,
              'message',
              isNot(contains('hunter2')),
            ),
          ),
        );
        expectRefused(rig, '/B');
      });

      test('loadSession outside the root with a broken config: the journal '
          'is not changed (scenario "loadSession вне корня")', () async {
        final rig = ProjectConfigRig.create();
        final created = await rig.session('/A');
        await created.close();
        final before = rig.store.textOf(created.id);
        rig.loader.results['/B'] = () => const ConfigLoadResult(
          issues: [
            ConfigIssue(
              kind: ConfigIssueKind.syntax,
              key: '',
              source: '/B/.codelab/config.yaml',
              message: 'broken',
            ),
          ],
        );

        await expectLater(
          rig.runtime.loadSession(
            created.id,
            const SessionHostPorts(),
            cwd: '/B',
          ),
          throwsA(isA<ProjectConfigException>()),
        );

        expect(rig.store.textOf(created.id), before);
        expectRefused(rig, '/B');
      });
    });

    test('session/load outside the root loads the folder too; the model of '
        'the journal is resolved by the catalog of that session', () async {
      final rig = ProjectConfigRig.create();
      rig.setFolder('/B', local: localProvider());
      final created = await rig.session('/B');
      await created.close();
      rig.loader.calls.clear();

      final loaded = await rig.runtime.loadSession(
        created.id,
        const SessionHostPorts(),
        cwd: '/B',
      );

      expect(rig.loader.calls, ['/B']);
      expect(loaded.model.provider, 'local');
      expect(ProjectConfigRig.modelIds(loaded), contains('local/m'));
    });

    test('a second session of the folder sees the new rules, the first '
        'keeps the old ones: no cache (scenario "Правка проекта применяется '
        'к следующей сессии")', () async {
      final rig = ProjectConfigRig.create();
      rig.setFolder(
        '/B',
        local: {
          'permissions': {'mode': 'ask'},
        },
      );
      final first = await rig.session('/B');
      rig.setFolder(
        '/B',
        local: {
          'permissions': {'mode': 'accept-edits'},
        },
      );

      final second = await rig.session('/B');

      expect(first.mode, ModeId.ask);
      expect(second.mode, ModeId.acceptEdits);
      expect(rig.loader.calls, ['/B', '/B']);
      expect(
        rig.logger.eventsOf('config.session.project'),
        hasLength(1),
        reason: 'one log per folder',
      );
    });

    test('reloadConfig of the root does not change the model of the '
        'session of another folder (scenario "Перезагрузка корня не трогает '
        'сессии других папок")', () async {
      final rig = ProjectConfigRig.create(withSource: true);
      rig.setFolder('/B', local: localProvider());
      final inB = await rig.session('/B');
      final bModelsFor = rig.modelsForCalls.length;
      final changed = folderResult(
        '/A',
        user: norm({
          'providers': {
            'p': {
              'kind': 'openai-compatible',
              'base_url': 'https://p.test/v1',
              'models': {
                'm': <String, Object?>{},
                'other': <String, Object?>{},
              },
            },
          },
          'agent': {'default_model': 'p/other'},
        }),
      );
      rig.source!.next = () => changed;

      final report = await rig.runtime.reloadConfig();

      expect(report.outcome, ConfigReloadOutcome.applied);
      expect(rig.modelsForCalls.length, bModelsFor + 1, reason: 'root only');
      expect(inB.model.provider, 'local');
      await inB.prompt([const TextContent('go')]);
      expect(rig.streamRoots.last, '/B');
      expect(
        rig.logger.eventsOf('config.reload.model_orphaned'),
        isEmpty,
        reason: 'the session of /B is not subject to the reload',
      );
    });

    test(
      'reload of a root whose project layer sets agent.default_model, '
      'while a global edit points agent.default_model at a new provider '
      'with a key: fixes the behaviour of withDeferred for a previous '
      'model outside the catalog of the snapshot without the project',
      () async {
        Map<String, Object?> userWith({bool newProvider = false}) {
          final user = baseUser()..remove('agent');
          if (newProvider) {
            (user['providers']! as Map<String, Object?>)['n'] = norm({
              'kind': 'openai-compatible',
              'base_url': 'https://n.test/v1',
              'api_key_secret': 'codelab/n',
              'models': {'m': <String, Object?>{}},
            });
            user['agent'] = norm({'default_model': 'n/m'});
          }
          return user;
        }

        final rig = ProjectConfigRig.create(
          rootUser: userWith(),
          rootLocal: localProvider(id: 'rp'),
          withSource: true,
        );
        final runtime = rig.runtime as AgentRuntimeImpl;
        expect(runtime.config.defaultModel.provider, 'rp');
        expect(runtime.config.withoutProject!.defaultModel.provider, 'rp');
        rig.source!.next = () => folderResult(
          '/A',
          user: userWith(newProvider: true),
          local: localProvider(id: 'rp'),
        );

        final report = await rig.runtime.reloadConfig();

        // Фактическое поведение: перезагрузка применяется, модель полного
        // снимка корня прежняя (проектная `rp/m`), снимок без проекта получил
        // неявную модель по своим провайдерам, а не недоступную `rp/m`.
        expect(report.outcome, ConfigReloadOutcome.applied);
        expect(
          report.restartRequiredKeys,
          containsAll(['agent.default_model', 'providers.n']),
        );
        expect(runtime.config.defaultModel.provider, 'rp');
        expect(runtime.config.validateSnapshot(), isEmpty);
        expect(runtime.config.withoutProject!.defaultModel.provider, 'p');
      },
    );

    test(
      '/config check in a session of another folder checks the config of '
      'the launch root, as before: the port is not called (task C2.7)',
      () async {
        final rig = ProjectConfigRig.create(withSource: true);
        rig.setFolder('/B', local: localProvider());
        final inB = await rig.session('/B');
        rig.loader.calls.clear();
        final loadsBefore = rig.source!.loads;

        await inB.prompt([const TextContent('/config check')]);

        expect(rig.source!.loads, loadsBefore + 1);
        expect(rig.loader.calls, isEmpty);
      },
    );

    test('shutdown during loadForProject: no session, no MCP '
        '(scenario "Остановка во время загрузки")', () async {
      final rig = ProjectConfigRig.create();
      rig.setFolder(
        '/B',
        local: {
          'mcp': {
            'servers': [
              {'name': 'bsrv', 'type': 'stdio', 'command': '/bin/b'},
            ],
          },
        },
      );
      final gate = rig.loader.gates['/B'] = Completer<void>();
      final pending = rig.session('/B');
      final refused = expectLater(pending, throwsA(isA<CancelledException>()));
      await rig.loader.enteredOf('/B').future;

      await rig.runtime.dispose();

      await refused;
      gate.complete();
      await pumpEventQueue();
      expect((await rig.runtime.listSessions()).items, isEmpty);
      expect(rig.mcp.requests, isEmpty);
    });

    test('a load that completes while dispose() still stops the reload: '
        'no journal, no models of the folder', () async {
      final rig = ProjectConfigRig.create(withSource: true);
      rig.setFolder('/B');
      final gate = rig.loader.gates['/B'] = Completer<void>();
      final cancelGate = rig.source!.cancelGate = Completer<void>();
      final pending = rig.session('/B');
      final refused = expectLater(pending, throwsA(isA<CancelledException>()));
      await rig.loader.enteredOf('/B').future;
      final modelsBefore = rig.modelsForCalls.length;

      // Токен остановки ещё не отменён: отмена подписки ждёт `cancelGate`.
      final disposed = rig.runtime.dispose();
      gate.complete();
      await refused;

      expect(rig.modelsForCalls, hasLength(modelsBefore));
      expect((await rig.runtime.listSessions()).items, isEmpty);
      cancelGate.complete();
      await disposed;
    });

    test('a load that fails after the shutdown is logged with its class '
        'only (debug), not lost (§12)', () async {
      final rig = ProjectConfigRig.create();
      final gate = rig.loader.gates['/B'] = Completer<void>();
      rig.loader.throwOn = StateError('hunter2-leaked-text');
      final pending = rig.session('/B');
      final refused = expectLater(pending, throwsA(isA<CancelledException>()));
      await rig.loader.enteredOf('/B').future;
      await rig.runtime.dispose();
      await refused;

      gate.complete();
      await pumpEventQueue();

      final log = rig.logger
          .eventsOf('config.session.project_load_after_shutdown')
          .single;
      expect(log.level, LogLevel.debug);
      expect(log.fields, {'error_class': 'StateError'});
    });

    test('a subdirectory is its own folder: the allow rule of the root does '
        'not apply (scenario "Подкаталог — своя папка")', () async {
      final rig = ProjectConfigRig.create(
        rootProject: {
          'permissions': {
            'tools': {'exec': 'allow'},
          },
        },
      );
      rig.setFolder('/A/sub');

      await rig.session('/A/sub');

      expect(rig.loader.calls, ['/A/sub']);
      expect(rig.logger.eventsOf('config.session.project'), hasLength(1));
    });

    test('a session in the root: the loader is not called, no log '
        '(scenario "Сессия в корне запуска")', () async {
      final rig = ProjectConfigRig.create();

      final session = await rig.session('/A');
      await rig.session('/A/');

      expect(rig.loader.calls, isEmpty);
      expect(session.model.provider, 'p');
      expect(rig.logger.eventsOf('config.session.project'), isEmpty);
      expect(rig.logger.eventsOf('config.session.outside_root'), isEmpty);
    });

    test('cwd through a symlink: /L -> /A is the root, /M -> /B is the '
        'folder /B (scenario "cwd через symlink")', () async {
      final rig = ProjectConfigRig.create(
        env: LinkingEnv({'/L': '/A', '/M': '/B'}),
      );
      rig.setFolder('/B', local: localProvider());

      final viaRoot = await rig.session('/L');
      expect(rig.loader.calls, isEmpty);
      final viaFolder = await rig.session('/M');

      expect(viaRoot.model.provider, 'p');
      expect(rig.loader.calls, ['/B']);
      expect(viaFolder.model.provider, 'local');
    });
  });

  // change `defer-restart-keys-in-folder-sessions` (design.md D1–D9;
  // agent-runtime «Сессии других папок при перезагрузке корня»). Красные
  // тесты задачи 2.1.
  group('deferred keys in sessions of another folder', () {
    const leak = 'sk-test-leak-0123456789';

    /// Глобальный слой с провайдером `openrouter` и ключом из переменной.
    Map<String, Object?> orUser({
      String env = 'K1',
      bool extraModel = false,
      Map<String, Object?> extra = const {},
    }) {
      final user = baseUser();
      (user['providers']! as Map<String, Object?>)['openrouter'] = norm({
        'kind': 'openai-compatible',
        'base_url': 'https://or.test/v1',
        'api_key_env': env,
        'models': {
          'm': <String, Object?>{},
          if (extraModel) 'm2': <String, Object?>{},
        },
      });
      return {...user, ...extra};
    }

    EnvKeyRef? orKey(CoreConfig config) =>
        config.providers.singleWhere((p) => p.config.name == 'openrouter').key
            as EnvKeyRef?;

    test('the log names the root of the process and has no config_root '
        '(scenario "Лог называет корень процесса")', () async {
      final rig = ProjectConfigRig.create();
      rig.setFolder('/B', local: localProvider());

      await rig.session('/B');

      final log = rig.logger.eventsOf('config.session.project').single;
      expect(log.fields['cwd'], '/B');
      expect(log.fields['process_root'], '/A');
      expect(log.fields.containsKey('config_root'), isFalse);
    });

    test('a global api_key_env edit after the start: the session of /B '
        'keeps the group of the applied snapshot and logs restart_pending; '
        'after a restart the new group applies (scenario "Глобальная смена '
        'api_key_env ждёт перезапуска и в другой папке")', () async {
      final rig = ProjectConfigRig.create(rootUser: orUser(), withSource: true);
      rig.setFolder('/B', user: orUser(env: 'K2', extraModel: true));

      final inB = await rig.session('/B');

      final built = rig.modelsForCalls.last;
      expect(built.projectRoot, '/B');
      expect(orKey(built)?.variable, 'K1');
      expect(ProjectConfigRig.modelIds(inB), contains('openrouter/m2'));
      final log = rig.logger.eventsOf('config.session.restart_pending');
      expect(log, hasLength(1));
      expect(log.single.level, LogLevel.warning);
      expect(log.single.fields.keys, {'session_id', 'cwd', 'keys'});
      expect(log.single.fields['session_id'], inB.id.value);
      expect(log.single.fields['cwd'], '/B');
      expect(log.single.fields['keys'], ['providers.openrouter']);
      for (final text in ['K1', 'K2', 'or.test']) {
        expect(log.single.fields.toString(), isNot(contains(text)));
      }

      // `session/load` папки подставляет отложенное так же, как `session/new`.
      await inB.close();
      final pendingBefore = rig.logger
          .eventsOf('config.session.restart_pending')
          .length;
      final loaded = await rig.runtime.loadSession(
        inB.id,
        const SessionHostPorts(),
        cwd: '/B',
      );
      expect(orKey(rig.modelsForCalls.last)?.variable, 'K1');
      final pendingLogs = rig.logger.eventsOf('config.session.restart_pending');
      expect(pendingLogs, hasLength(pendingBefore + 1));
      expect(pendingLogs.last.fields['session_id'], loaded.id.value);

      // «Перезапуск»: новый рантайм, начальный снимок уже с новым ключом.
      final restarted = ProjectConfigRig.create(
        rootUser: orUser(env: 'K2'),
        withSource: true,
      );
      restarted.setFolder('/B', user: orUser(env: 'K2', extraModel: true));
      await restarted.session('/B');
      expect(orKey(restarted.modelsForCalls.last)?.variable, 'K2');
      expect(
        restarted.logger.eventsOf('config.session.restart_pending'),
        isEmpty,
      );
    });

    test('a trusted provider of the folder works at once next to a deferred '
        'global edit (scenario "Проектный провайдер доверенной папки '
        'работает сразу")', () async {
      final rig = ProjectConfigRig.create(rootUser: orUser(), withSource: true);
      rig.setFolder(
        '/B',
        user: orUser(env: 'K2'),
        local: localProvider(),
      );

      final inB = await rig.session('/B');

      expect(inB.model.provider, 'local');
      expect(orKey(rig.modelsForCalls.last)?.variable, 'K1');
      expect(
        rig.logger
            .eventsOf('config.session.restart_pending')
            .single
            .fields['keys'],
        ['providers.openrouter'],
      );
    });

    group('global permissions after the start (R0-1, a1)', () {
      final execAllow = {
        'permissions': {
          'tools': {'exec': 'allow'},
        },
      };

      test('a folder with project layers is refused: no journal, a log '
          'project_invalid (scenario "Глобальные права после старта в папке '
          'с проектными слоями")', () async {
        final rig = ProjectConfigRig.create(withSource: true);
        rig.setFolder(
          '/B',
          user: {...baseUser(), ...norm(execAllow)},
          project: {
            'budget': {'max_steps': 7},
          },
        );

        await expectLater(
          rig.session('/B'),
          throwsA(
            isA<ProjectConfigException>()
                .having((e) => e.issues.single.key, 'key', 'permissions')
                .having(
                  (e) => e.issues.single.source,
                  'source',
                  'config reload',
                )
                .having(
                  (e) => e.issues.single.message,
                  'message',
                  'the global permissions changed after the agent started; '
                      'restart the agent to open sessions in this folder',
                ),
          ),
        );
        expect((await rig.runtime.listSessions()).items, isEmpty);
        expect(
          rig.logger.eventsOf('config.session.project_invalid'),
          hasLength(1),
        );
        expect(rig.logger.eventsOf('config.session.project'), isEmpty);
        expect(rig.mcp.requests, isEmpty);
      });

      test('a folder without project layers gets the section of the applied '
          'snapshot (scenario "Глобальные права после старта в папке без '
          'проектных слоёв")', () async {
        final rig = ProjectConfigRig.create(withSource: true);
        rig.setFolder('/B', user: {...baseUser(), ...norm(execAllow)});

        await rig.session('/B');

        expect(rig.modelsForCalls.last.permissions.rules.toolPolicies, isEmpty);
        expect(
          rig.logger
              .eventsOf('config.session.restart_pending')
              .single
              .fields['keys'],
          ['permissions.tools.exec'],
        );
      });
    });

    test('the base of the opening is the snapshot at its start: a reload of '
        'the root that applies a live edit while /B is loading does not '
        'change the group taken for /B (scenario "Перезагрузка во время '
        'открытия не меняет базу", D9)', () async {
      Map<String, Object?> withQ(String host, {bool keyed = false}) {
        final user = baseUser();
        (user['providers']! as Map<String, Object?>)['q'] = norm({
          'kind': 'openai-compatible',
          'base_url': 'https://$host.test/v1',
          'api_key_env': ?(keyed ? 'K1' : null),
          'models': {'m': <String, Object?>{}},
        });
        return user;
      }

      // `q` без ключа: правка адреса применяется на лету. Папка читает `q`
      // уже с ключом и новым адресом: группа откладывается и берётся из базы.
      // База «до await» даёт адрес q0, «применённый после await» — q1.
      final rig = ProjectConfigRig.create(
        rootUser: withQ('q0'),
        withSource: true,
      );
      rig.setFolder('/B', user: withQ('q1', keyed: true));
      final gate = rig.loader.gates['/B'] = Completer<void>();
      final pending = rig.session('/B');
      await rig.loader.enteredOf('/B').future;
      rig.source!.next = () => folderResult('/A', user: withQ('q1'));

      final report = await rig.runtime.reloadConfig();
      gate.complete();
      await pending;

      expect(report.outcome, ConfigReloadOutcome.applied);
      expect(report.changedKeys, contains('providers.q.base_url'));
      final q = rig.modelsForCalls.last.providers.singleWhere(
        (p) => p.config.name == 'q',
      );
      expect(q.config.baseUrl, Uri.parse('https://q0.test/v1'));
      expect(q.key, isNull);
      expect(
        rig.logger
            .eventsOf('config.session.restart_pending')
            .single
            .fields['keys'],
        ['providers.q'],
      );
    });

    test(
      'opening a session does not change the restart state: '
      'pendingRestartKeys stays empty, /config check shows the key '
      '(scenario "Открытие сессии не меняет состояние перезапуска")',
      () async {
        final rig = ProjectConfigRig.create(
          rootUser: orUser(),
          withSource: true,
        );
        rig.setFolder('/B', user: orUser(env: 'K2'));
        rig.source!.next = () => folderResult('/A', user: orUser(env: 'K2'));

        await rig.session('/B');

        expect(rig.runtime.configStatus().pendingRestartKeys, isEmpty);
        final check = await rig.runtime.checkConfig();
        expect(
          [
            for (final w in check.warnings)
              if (w.event == 'config.reload.restart_required') w.key,
          ],
          ['providers.openrouter'],
        );
        expect(rig.runtime.configStatus().pendingRestartKeys, isEmpty);
      },
    );

    test('a global edit of a process key after the start is not attributed '
        'to the folder; a key set by the project layers of the folder is '
        '(scenario "Глобальная правка ключа процесса не приписывается '
        'папке")', () async {
      final rig = ProjectConfigRig.create();
      rig.setFolder(
        '/B',
        user: {
          ...baseUser(),
          'logging': {'level': 'debug'},
        },
      );
      rig.setFolder(
        '/C',
        user: {
          ...baseUser(),
          'logging': {'level': 'debug'},
        },
        local: {
          'sessions': {'dir': '/very-secret-dir'},
        },
      );

      await rig.session('/B');
      expect(
        rig.logger.eventsOf('config.session.process_keys_ignored'),
        isEmpty,
      );
      final inC = await rig.session('/C');

      final logs = rig.logger.eventsOf('config.session.process_keys_ignored');
      expect(logs.single.fields['session_id'], inC.id.value);
      expect(logs.single.fields['keys'], ['sessions.dir']);
      expect(logs.single.fields.toString(), isNot(contains('very-secret')));
      expect(logs.single.fields.toString(), isNot(contains(leak)));
    });

    test('a host without a ConfigSource has no applied values: global '
        'permissions are neither refused nor reported (no-config-source '
        'branch of _projectScope)', () async {
      final rig = ProjectConfigRig.create();
      rig.setFolder(
        '/B',
        user: {
          ...baseUser(),
          'permissions': {
            'tools': {'exec': 'allow'},
          },
        },
        project: {
          'budget': {'max_steps': 7},
        },
      );

      final session = await rig.session('/B');

      expect(session.id.value, isNotEmpty);
      expect(rig.logger.eventsOf('config.session.restart_pending'), isEmpty);
      expect(rig.logger.eventsOf('config.session.project_invalid'), isEmpty);
    });

    test(
      'a session in the root: the loader is not called, no restart_pending',
      () async {
        final rig = ProjectConfigRig.create(
          rootUser: orUser(),
          withSource: true,
        );

        await rig.session('/A');

        expect(rig.loader.calls, isEmpty);
        expect(rig.logger.eventsOf('config.session.restart_pending'), isEmpty);
      },
    );
  });

  group('the assembly of the port', () {
    test('a port without modelsFor is HostWiringException', () {
      expect(
        () => buildAgentCore(
          profile: HostProfile.of(
            'agent-serve',
          ).narrowed({...inMemoryJournal, ...noExec}),
          services: AgentCoreServices(
            baseEnv: MemoryExecutionEnv(cwd: '/A'),
            logger: RecordingLogger(),
            clock: FakeClock(),
            ids: SequentialIdGenerator(),
            sessions: MemorySessionStore(),
            projectConfig: FakeProjectConfigLoader(),
          ),
          config: CoreConfig(defaultModel: model('full')),
          streamFunction: (ref, context, {cancel}) =>
              throw StateError('not called'),
        ),
        throwsA(isA<HostWiringException>()),
      );
    });

    test('a port without a ConfigSource but with modelsFor: the assembly '
        'passes and the folder gets its model function', () async {
      final rig = ProjectConfigRig.create(withSource: false);
      rig.setFolder('/B', local: localProvider());

      final session = await rig.session('/B');

      expect(session.model.provider, 'local');
      expect(
        rig.modelsForCalls.where((c) => c.projectRoot == '/B'),
        hasLength(1),
      );
    });
  });

  group('races and the reload of the root (Q19 a)', () {
    test('two parallel sessions in /B and /C: each has its own config and '
        'model, no mixing', () async {
      final rig = ProjectConfigRig.create();
      rig.setFolder('/B', local: localProvider(id: 'bprov'));
      rig.setFolder('/C', local: localProvider(id: 'cprov'));
      final gateB = rig.loader.gates['/B'] = Completer<void>();
      final gateC = rig.loader.gates['/C'] = Completer<void>();

      final inB = rig.session('/B');
      final inC = rig.session('/C');
      await rig.loader.enteredOf('/B').future;
      await rig.loader.enteredOf('/C').future;
      // /C завершается раньше /B — порядок задаёт тест.
      gateC.complete();
      final c = await inC;
      gateB.complete();
      final b = await inB;

      expect(b.model.provider, 'bprov');
      expect(c.model.provider, 'cprov');
      expect(ProjectConfigRig.modelIds(b), contains('bprov/m'));
      expect(ProjectConfigRig.modelIds(b), isNot(contains('cprov/m')));
      expect(ProjectConfigRig.modelIds(c), contains('cprov/m'));
      expect(ProjectConfigRig.modelIds(c), isNot(contains('bprov/m')));
    });

    test('session/new in /B while the root reload is running: the session '
        'is built from its own load, the snapshot of the root is replaced '
        'atomically', () async {
      final rig = ProjectConfigRig.create(withSource: true);
      rig.setFolder('/B', local: localProvider());
      final changed = folderResult(
        '/A',
        project: {
          'budget': {'max_steps': 7},
        },
      );
      rig.source!.next = () => changed;
      rig.source!.gate = Completer<void>();
      final reload = rig.runtime.reloadConfig();
      await rig.source!.loadStarted.future;

      final inB = await rig.session('/B');
      expect(inB.model.provider, 'local');
      expect(
        (rig.runtime as AgentRuntimeImpl).config.budget.maxSteps,
        isNot(7),
        reason: 'the root snapshot is not replaced yet',
      );
      rig.source!.gate!.complete();
      final report = await reload;

      expect(report.outcome, ConfigReloadOutcome.applied);
      expect((rig.runtime as AgentRuntimeImpl).config.budget.maxSteps, 7);
      expect(inB.model.provider, 'local');
    });

    test('the root reload finishes while the load of /B is waiting: '
        'the session keeps its own configuration', () async {
      final rig = ProjectConfigRig.create(withSource: true);
      rig.setFolder('/B', local: localProvider());
      final gate = rig.loader.gates['/B'] = Completer<void>();
      final pending = rig.session('/B');
      await rig.loader.enteredOf('/B').future;
      rig.source!.next = () => folderResult(
        '/A',
        project: {
          'budget': {'max_steps': 7},
        },
      );

      final report = await rig.runtime.reloadConfig();
      gate.complete();
      final inB = await pending;

      expect(report.outcome, ConfigReloadOutcome.applied);
      expect(inB.model.provider, 'local');
      expect(ProjectConfigRig.modelIds(inB), contains('local/m'));
    });

    test('set_config_option model of /B during a turn of another session '
        'changes only /B', () async {
      final rig = ProjectConfigRig.create(holdRoot: true);
      rig.setFolder('/B', local: localProvider());
      final inRoot = await rig.session('/A');
      final inB = await rig.session('/B');
      final turn = inRoot.prompt([const TextContent('go')]);
      await pumpEventQueue();
      expect(rig.manual!.calls, 1, reason: 'the turn of the root is running');

      final result = await inB.setModel(ModelId('local/m2'));

      expect(result, isA<ConfigChangeResult>());
      expect(inB.model.id, 'm2');
      expect(inRoot.model.id, 'm');
      expect(inRoot.model.provider, 'p');
      await inRoot.close();
      await turn;
    });

    test('a reload that adds a model: ModelOptionsChanged only to the root '
        'session; the servers and the budget of /B stay (scenario '
        '"Перезагрузка корня меняет каталог")', () async {
      final server = {'name': 'srv', 'type': 'stdio', 'command': '/bin/s'};
      final rig = ProjectConfigRig.create(
        withSource: true,
        rootLocal: {
          'mcp': {
            'servers': [server],
          },
        },
        steps: [
          callStep('c1', 'read', {'path': 'f.txt'}),
          textStep('never'),
        ],
      );
      rig.setFolder(
        '/B',
        local: {
          'budget': {'max_steps': 1},
          'mcp': {
            'servers': [
              {'name': 'bsrv', 'type': 'stdio', 'command': '/bin/b'},
            ],
          },
        },
      );
      final inRoot = await rig.session('/A');
      final inB = await rig.session('/B');
      final seenRoot = <AgentEvent>[];
      final seenB = <AgentEvent>[];
      inRoot.events.listen(seenRoot.add);
      inB.events.listen(seenB.add);
      final next = folderResult(
        '/A',
        local: {
          'mcp': {
            'servers': [server],
          },
          'budget': {'max_steps': 30},
        },
        user: norm({
          'providers': {
            'p': {
              'kind': 'openai-compatible',
              'base_url': 'https://p.test/v1',
              'models': {
                'm': <String, Object?>{},
                'extra': <String, Object?>{},
              },
            },
          },
          'agent': {'default_model': 'p/m'},
        }),
      );
      rig.source!.next = () => next;

      await rig.runtime.reloadConfig();
      await pumpEventQueue();

      expect(seenRoot.whereType<ModelOptionsChanged>(), hasLength(1));
      expect(seenB.whereType<ModelOptionsChanged>(), isEmpty);
      expect(ProjectConfigRig.modelIds(inB), isNot(contains('p/extra')));
      final bSession = rig.mcp.sessions.last;
      expect(bSession.replacedExpanded, isEmpty, reason: 'step 7a skips /B');
      final result = await inB.prompt([const TextContent('go')]);
      expect(
        result.budgetExceeded,
        isNotNull,
        reason: 'the budget at the turn boundary comes from /B (max_steps 1)',
      );
    });
  });

  group('without a ProjectConfigLoader the previous behaviour stays', () {
    group('createSession', () {
      test(
        'a session in the launch root gets the full snapshot and no log',
        () async {
          final h = build(snapshots());

          final session = await h.core.runtime.createSession(
            SessionSpec(cwd: '/A'),
          );

          expect(session.mode, ModeId.bypass);
          expect(session.model.id, 'full');
          expect(
            [for (final s in h.mcp.requests.single.servers) s.name],
            ['project'],
          );
          expect(h.logger.eventsOf('config.session.outside_root'), isEmpty);
        },
      );

      test('a session in another root does not get the servers of the '
          'project, its mode or model; one log per cwd', () async {
        final h = build(snapshots());

        final first = await h.core.runtime.createSession(
          SessionSpec(cwd: '/B'),
        );
        await h.core.runtime.createSession(SessionSpec(cwd: '/B'));

        expect(first.mode, ModeId.ask);
        expect(first.model.id, 'bare');
        expect(
          h.mcp.requests,
          isEmpty,
          reason: 'no servers: no connector call',
        );
        final logs = h.logger.eventsOf('config.session.outside_root');
        expect(logs, hasLength(1));
        expect(logs.single.fields['cwd'], '/B');
        expect(logs.single.fields['config_root'], '/A');
        expect(logs.single.fields['session_id'], first.id.value);
      });

      test('a subdirectory is another root: the allow rule of the project '
          'does not apply (scenario "Подкаталог — другой корень")', () async {
        Map<String, Object?> writeStep() =>
            callStep('c1', 'write', {'path': 'f.txt', 'content': 'x'});
        // Режим обоих снимков стандартный, чтобы проверялось только правило.
        final rules = CoreConfig(
          defaultModel: model('full'),
          permissions: const PermissionsConfig(
            rules: PolicyRules(toolPolicies: {'write': ToolPolicy.allow}),
          ),
          projectRoot: '/A',
          withoutProject: CoreConfig(defaultModel: model('bare')),
        );
        final root = build(rules, steps: [writeStep(), textStep('ok')]);
        final sub = build(rules, steps: [writeStep(), textStep('ok')]);

        final a = await root.core.runtime.createSession(SessionSpec(cwd: '/A'));
        await a.prompt([const TextContent('go')]);
        final b = await sub.core.runtime.createSession(
          SessionSpec(cwd: '/A/sub'),
        );
        await b.prompt([const TextContent('go')]);

        expect(
          root.gate.requests,
          isEmpty,
          reason: 'allow applies in the root',
        );
        expect(
          sub.gate.requests,
          hasLength(1),
          reason: 'no allow rule in /A/sub: the gate is asked',
        );
        expect(
          sub.logger
              .eventsOf('config.session.outside_root')
              .single
              .fields['cwd'],
          '/A/sub',
        );
      });

      test('paths are compared by components, not as text', () async {
        final h = build(snapshots());

        await h.core.runtime.createSession(SessionSpec(cwd: '/A/'));
        await h.core.runtime.createSession(SessionSpec(cwd: '/x/../A'));

        expect(h.logger.eventsOf('config.session.outside_root'), isEmpty);
      });
    });

    group(
      'without projectRoot or withoutProject the behaviour is unchanged',
      () {
        test('no projectRoot: every session gets the config', () async {
          final h = build(snapshots(root: null));

          final session = await h.core.runtime.createSession(
            SessionSpec(cwd: '/B'),
          );

          expect(session.mode, ModeId.bypass);
          expect(h.logger.eventsOf('config.session.outside_root'), isEmpty);
        });

        test(
          'no snapshot without the project: every session gets the config',
          () async {
            final h = build(snapshots(withBare: false));

            final session = await h.core.runtime.createSession(
              SessionSpec(cwd: '/B'),
            );

            expect(session.mode, ModeId.bypass);
            expect(h.logger.eventsOf('config.session.outside_root'), isEmpty);
          },
        );
      },
    );

    group('loadSession follows the same rule', () {
      test('a session loaded for another cwd takes the snapshot without the '
          'project', () async {
        final h = build(snapshots());
        final created = await h.core.runtime.createSession(
          SessionSpec(cwd: '/A'),
        );
        expect(created.mode, ModeId.bypass);
        h.mcp.requests.clear();

        final loaded = await h.core.runtime.loadSession(
          created.id,
          const SessionHostPorts(),
          cwd: '/B',
        );

        expect(loaded.mode, ModeId.ask);
        expect(h.mcp.requests, isEmpty);
        final logs = h.logger.eventsOf('config.session.outside_root');
        expect(logs, hasLength(1));
        expect(logs.single.fields['cwd'], '/B');
        expect(logs.single.fields['session_id'], created.id.value);
      });

      test('a session loaded in the root keeps the full snapshot', () async {
        final h = build(snapshots());
        final created = await h.core.runtime.createSession(
          SessionSpec(cwd: '/A'),
        );

        final loaded = await h.core.runtime.loadSession(
          created.id,
          const SessionHostPorts(),
        );

        expect(loaded.mode, ModeId.bypass);
        expect(h.logger.eventsOf('config.session.outside_root'), isEmpty);
      });
    });

    group('a symlink cwd is canonicalized before the comparison', () {
      // Канонизация cwd сессии — безопасность: `/link -> /A` иначе получил бы
      // снимок без проекта и потерял бы `permissions.deny` проекта.
      final links = {'/link': '/A', '/elsewhere': '/B'};

      test(
        'createSession through a link gets the full snapshot, no log',
        () async {
          final h = build(snapshots(), env: _LinkingEnv(links));

          final session = await h.core.runtime.createSession(
            SessionSpec(cwd: '/link'),
          );

          expect(session.mode, ModeId.bypass);
          expect(session.model.id, 'full');
          expect(h.logger.eventsOf('config.session.outside_root'), isEmpty);
        },
      );

      test(
        'a link to another directory still gets the bare snapshot',
        () async {
          final h = build(snapshots(), env: _LinkingEnv(links));

          final session = await h.core.runtime.createSession(
            SessionSpec(cwd: '/elsewhere'),
          );

          expect(session.mode, ModeId.ask);
          expect(
            h.logger.eventsOf('config.session.outside_root'),
            hasLength(1),
          );
        },
      );

      test('loadSession through a link gets the full snapshot', () async {
        final h = build(snapshots(), env: _LinkingEnv(links));
        final created = await h.core.runtime.createSession(
          SessionSpec(cwd: '/A'),
        );

        final loaded = await h.core.runtime.loadSession(
          created.id,
          const SessionHostPorts(),
          cwd: '/link',
        );

        expect(loaded.mode, ModeId.bypass);
      });

      test('a path that cannot be resolved falls back to the lexical '
          'comparison', () async {
        final h = build(snapshots(), env: _LinkingEnv(links));

        final session = await h.core.runtime.createSession(
          SessionSpec(cwd: '/missing'),
        );

        expect(session.mode, ModeId.ask);
      });
    });
  });
}

/// Env с «символическими ссылками» поверх памяти: `realpath` раскрывает
/// [links], остальное делегируется.
final class _LinkingEnv
    implements ExecutionEnv, DirectoryListing, PathResolver {
  _LinkingEnv(this.links);

  final Map<String, String> links;
  final _inner = MemoryExecutionEnv(cwd: '/A');

  @override
  String get cwd => _inner.cwd;

  @override
  Future<Result<String, FileError>> realpath(String path) async {
    final target =
        links[path.endsWith('/') && path.length > 1
            ? path.substring(0, path.length - 1)
            : path];
    if (target != null) {
      return Ok(target);
    }
    return path == '/A' || path == '/B'
        ? Ok(path)
        : Err(FileError(FileErrorCode.notFound, path));
  }

  @override
  Future<Result<String, FileError>> readText(
    String path, {
    int? line,
    int? limit,
  }) => _inner.readText(path, line: line, limit: limit);

  @override
  Future<Result<void, FileError>> writeText(String path, String content) =>
      _inner.writeText(path, content);

  @override
  Future<Result<FileStat, FileError>> stat(String path) => _inner.stat(path);

  @override
  Future<Result<List<FileStat>, FileError>> listDir(String path) =>
      _inner.listDir(path);

  @override
  Future<Result<ExecResult, ExecError>> exec(
    String command,
    ExecOptions options,
  ) => _inner.exec(command, options);
}
