import 'dart:convert';

import 'package:codelab_agent_core/codelab_agent_core.dart';
// Прямая сборка рантайма с реестром, где под именем `exec` стоит инструмент
// хоста: `buildAgentCore` такого не позволяет, а сценарий «exec подменён
// хостом» его требует. Это шов тестов, а не публичный API (PKG-5).
import 'package:codelab_agent_core/src/runtime/agent_runtime.dart'
    show AgentRuntimeImpl;
import 'package:codelab_agent_core/src/tools/registry.dart' show ToolRegistry;
import 'package:codelab_agent_core/testing.dart';
import 'package:test/test.dart';

import '../config/config_support.dart' as cfg;
import '../config/config_support.dart' show baseValues, withValues;
import '../permissions/fake_gate.dart';
import '../subagents/subagent_rig.dart';
import '../support/models.dart';
import '../support/spawning_env.dart';
import '../tools/fake_shell.dart';
import '../tools/fake_tools.dart';
import 'core_harness.dart' show inMemoryJournal;

/// Capability `backgroundJobs` и решение сессии о фоновом режиме
/// (agent-runtime «Capability backgroundJobs», сценарии «Встроенный агент»,
/// «serve без локального исполнения до итерации 3», «exec подменён хостом»,
/// «Выключено профилем»; agent-configuration «Лимиты фиксируются при
/// открытии сессии»; design.md change `add-background-jobs`, D3, D12, Q9;
/// задача 1.17).
///
/// Красные до задачи 1.18: нет `HostCapability.backgroundJobs`,
/// `CoreConfig.jobs`, решения сессии о фоновом режиме и лога
/// `job.session_off`.
///
/// Решение о фоновом режиме не меняет golden-матрицу профиля
/// (`profiles/embedded-app-desktop.golden.json`) побайтово только пока в
/// матрице нет `backgroundJobs`: ожидаемое изменение golden после 1.18 —
/// строка `capabilities.backgroundJobs` (`transport`, `["local"]`, непустая
/// причина) во всех трёх профилях и ничего больше (матрица строится над
/// `FakeShellEnv` без `BackgroundShell`, фонового режима у сессии нет). Файл
/// обновляет реализация (`UPDATE_GOLDEN=1`), здесь это проверяют тесты ниже.
void main() {
  // Замороженная копия схемы `exec` до change: сравнение с самой собой
  // ничего не доказывает.
  const legacyExecSchema =
      '{"type":"object","properties":{'
      '"command":{"type":"string","description":"Shell command to run."},'
      '"timeout":{"type":"integer","description":"Timeout in seconds. '
      'Default 120, maximum 3600."},'
      '"cwd":{"type":"string","description":"Working directory, relative '
      'to the workspace root. Default: root."}},'
      '"required":["command"]}';

  const noListing = {
    HostCapability.fileListing: CapabilityOff('тест без листинга'),
  };

  const jobTools = ['job_output', 'job_kill'];

  Map<String, Object?> execProperties(LlmContext request) =>
      (schemaOf(request, 'exec').parameters['properties']! as Map)
          .cast<String, Object?>();

  String timeoutText(LlmContext request) =>
      (execProperties(request)['timeout']! as Map)['description']! as String;

  SubagentRig build({
    String profile = 'embedded-app-desktop',
    ExecutionEnv? env,
    Map<HostCapability, CapabilityState> narrow = noListing,
    LayeredConfigSource? source,
    Map<String, Steps>? scripts,
  }) => SubagentRig(
    profile: profile,
    baseEnv: env ?? SpawningEnv(),
    narrow: narrow,
    gate: FakeGate(),
    source: source ?? LayeredConfigSource(),
    scripts:
        scripts ??
        {
          'go': [replyStep('ok')],
        },
  );

  Future<LlmContext> firstRequest(SubagentRig rig) async {
    await rig.open();
    await rig.run('go');
    return rig.contexts.first;
  }

  List<LogRecord> sessionOff(SubagentRig rig) =>
      rig.logger.eventsOf('job.session_off');

  group('состояния профилей (HOST-1, HOST-2)', () {
    test('agent-serve после итерации 3 — transport {acp-terminal, local} '
        'с непустой причиной (agent-runtime, задача 3.4)', () {
      final state =
          HostProfile.of('agent-serve').states[HostCapability.backgroundJobs]!
              as CapabilityTransport;

      expect(state.transports, {'acp-terminal', 'local'});
      expect(state.reason, isNotEmpty);
    });

    test('embedded-cli и embedded-app-desktop — transport '
        '{local} с непустой причиной', () {
      for (final name in ['embedded-cli', 'embedded-app-desktop']) {
        final state = HostProfile.of(
          name,
        ).states[HostCapability.backgroundJobs];

        expect(state, isA<CapabilityTransport>(), reason: name);
        expect((state! as CapabilityTransport).transports, {
          'local',
        }, reason: name);
        expect((state as CapabilityTransport).reason, isNotEmpty, reason: name);
      }
    });

    test('сужение до off разрешено, возврат — HostWiringException', () {
      final off = HostProfile.of('embedded-cli').narrowed({
        HostCapability.backgroundJobs: const CapabilityOff('профиль'),
      });

      expect(off.states[HostCapability.backgroundJobs], isA<CapabilityOff>());
      expect(
        () => off.narrowed({
          HostCapability.backgroundJobs: const CapabilityTransport({
            'local',
          }, 'назад'),
        }),
        throwsA(isA<HostWiringException>()),
      );
    });
  });

  group('сценарий «Встроенный агент»', () {
    for (final profile in ['embedded-app-desktop', 'embedded-cli']) {
      test('$profile над env с BackgroundShell: run_in_background, '
          'job_output и job_kill, причин выключения нет', () async {
        final rig = build(profile: profile);

        final request = await firstRequest(rig);

        expect(toolNamesOf(request), containsAll(['exec', ...jobTools]));
        expect(execProperties(request), contains('run_in_background'));
        expect(
          rig.core.plan.offReasons,
          isNot(contains(HostCapability.backgroundJobs)),
        );
        expect(sessionOff(rig), isEmpty);
      });
    }
  });

  group('сценарий «serve без локального исполнения до итерации 3»', () {
    test('env без BackgroundShell: схема exec побайтово прежняя, job_* нет, '
        'лог job.session_off с env_unsupported', () async {
      final rig = build(
        profile: 'agent-serve',
        env: FakeShellEnv(MemoryExecutionEnv(cwd: '/proj'), answering('')),
        narrow: const {},
      );

      final request = await firstRequest(rig);

      expect(
        jsonEncode(schemaOf(request, 'exec').parameters),
        legacyExecSchema,
      );
      expect(toolNamesOf(request), isNot(contains('job_output')));
      expect(toolNamesOf(request), isNot(contains('job_kill')));
      expect(timeoutText(request), isNot(contains('background')));
      final log = sessionOff(rig).single;
      expect(log.level, LogLevel.info);
      expect(log.fields['reason'], 'env_unsupported');
      expect(log.fields['session_id'], rig.session.id.value);
      // Capability включена, поэтому в `offReasons` её нет: причина — в
      // логе сессии (D12).
      expect(
        rig.core.plan.offReasons,
        isNot(contains(HostCapability.backgroundJobs)),
      );
    });

    test('лог не содержит команд, путей и вывода: только session_id и '
        'reason', () async {
      final rig = build(
        profile: 'agent-serve',
        env: FakeShellEnv(MemoryExecutionEnv(cwd: '/proj'), answering('')),
        narrow: const {},
      );
      await firstRequest(rig);

      expect(sessionOff(rig).single.fields.keys.toSet(), {
        'session_id',
        'reason',
      });
    });
  });

  group('сценарий «exec подменён хостом» (Q9)', () {
    test('под именем exec стоит инструмент хоста: он не изменён, фонового '
        'режима нет, лог job.session_off с exec_replaced', () async {
      final hostExec = FakeTool(
        'exec',
        parameters: const {
          'type': 'object',
          'properties': {
            'command': {'type': 'string'},
          },
        },
      );
      final registry = ToolRegistry()..register(hostExec);
      final clock = FakeClock();
      final logger = RecordingLogger();
      final contexts = <LlmContext>[];
      final scripted = ScriptedStreamFunction.fromJson({
        'steps': [replyStep('ok')],
      }, clock: clock);
      final runtime = AgentRuntimeImpl(
        profile: HostProfile.of('embedded-cli').narrowed({
          ...inMemoryJournal,
          ...noListing,
          HostCapability.interactiveApproval: const CapabilityOff('тест'),
        }),
        services: AgentCoreServices(
          baseEnv: SpawningEnv(),
          logger: logger,
          clock: clock,
          ids: SequentialIdGenerator(),
          sessions: MemorySessionStore(),
        ),
        config: CoreConfig(defaultModel: subagentTestModel),
        registry: registry,
        stream: (ref, context, {cancel}) {
          contexts.add(context);
          return scripted.call(ref, context, cancel: cancel);
        },
      );

      final session = await runtime.createSession(SessionSpec(cwd: '/proj'));
      await session.prompt([const TextContent('go')]);

      final request = contexts.first;
      expect(toolNamesOf(request), contains('exec'));
      expect(toolNamesOf(request), isNot(contains('job_output')));
      expect(toolNamesOf(request), isNot(contains('job_kill')));
      expect(schemaOf(request, 'exec').parameters, hostExec.parameters);
      expect(
        (schemaOf(request, 'exec').parameters['properties']! as Map),
        isNot(contains('run_in_background')),
      );
      expect(registry.lookup('exec'), same(hostExec));
      final log = logger.eventsOf('job.session_off').single;
      expect(log.fields['reason'], 'exec_replaced');
      expect(log.fields['session_id'], session.id.value);
    });
  });

  group('сценарий «Выключено профилем»', () {
    test('capability off: причина в offReasons, фонового режима и лога '
        'job.session_off нет', () async {
      final rig = build(
        profile: 'embedded-cli',
        narrow: {
          ...noListing,
          HostCapability.backgroundJobs: const CapabilityOff(
            'выключено профилем',
          ),
        },
      );

      final request = await firstRequest(rig);

      expect(
        rig.core.plan.offReasons[HostCapability.backgroundJobs],
        'выключено профилем',
      );
      expect(toolNamesOf(request), isNot(contains('job_output')));
      expect(execProperties(request), isNot(contains('run_in_background')));
      expect(
        jsonEncode(schemaOf(request, 'exec').parameters),
        legacyExecSchema,
      );
      expect(sessionOff(rig), isEmpty);
    });

    test('profile.embedded-cli.background_jobs: off — известная capability: '
        'сужает, без config.key.not_applied', () {
      final r = cfg.load([
        cfg.layer(
          cfg.withValues(cfg.baseValues(), {
            'profile': {
              'embedded-cli': {'background_jobs': 'off'},
            },
          }),
        ),
      ]);

      expect(r.issues, isEmpty, reason: r.issues.join('\n'));
      expect(cfg.warningsOf(r, 'config.key.not_applied'), isEmpty);
      expect(
        r.host!.profileNarrowing['embedded-cli']![HostCapability
            .backgroundJobs],
        isA<CapabilityOff>(),
      );
    });
  });

  group('сценарий «Фон без shellExec»', () {
    test('capability backgroundJobs включена, shellExec выключена: exec не '
        'зарегистрирован, job_* нет, лога job.session_off нет', () async {
      final rig = build(
        narrow: {
          ...noListing,
          HostCapability.shellExec: const CapabilityOff('нет процессов'),
        },
      );

      final request = await firstRequest(rig);

      expect(toolNamesOf(request), isNot(contains('exec')));
      expect(toolNamesOf(request), isNot(contains('job_output')));
      expect(toolNamesOf(request), isNot(contains('job_kill')));
      expect(sessionOff(rig), isEmpty);
    });
  });

  group('jobs.enabled: false', () {
    test('нет фонового режима, лог job.session_off с config_disabled, '
        'capability в offReasons не попадает', () async {
      final source = LayeredConfigSource(
        withValues(windowedValues(baseValues()), {
          'jobs': {'enabled': false},
        }),
      );
      final rig = build(source: source);

      final request = await firstRequest(rig);

      expect(toolNamesOf(request), isNot(contains('job_output')));
      expect(toolNamesOf(request), isNot(contains('job_kill')));
      expect(
        jsonEncode(schemaOf(request, 'exec').parameters),
        legacyExecSchema,
      );
      final log = sessionOff(rig).single;
      expect(log.fields['reason'], 'config_disabled');
      expect(log.fields['session_id'], rig.session.id.value);
      expect(
        rig.core.plan.offReasons,
        isNot(contains(HostCapability.backgroundJobs)),
      );
    });
  });

  group('дочерняя сессия (JOB-10)', () {
    test('у ребёнка нет фонового режима и лог job.session_off не пишется, '
        'когда корень его не получил', () async {
      final source = LayeredConfigSource(
        withValues(windowedValues(baseValues()), {
          'jobs': {'enabled': false},
        }),
      );
      final rig = build(
        source: source,
        scripts: {
          'go': [
            oneCallStep('c1', 'agent', agentArgs('child')),
            replyStep('fin'),
          ],
          'child': [replyStep('done')],
        },
      );
      await rig.open();

      await rig.run('go');

      expect(rig.requestsOf('child'), hasLength(1));
      // Ровно одна запись — корня; ребёнок своей не добавил.
      final log = sessionOff(rig).single;
      expect(log.fields['session_id'], rig.session.id.value);
    });

    test('корень с фоновым режимом: у ребёнка нет job_*, exec без '
        'run_in_background, лога нет', () async {
      final rig = build(
        scripts: {
          'go': [
            oneCallStep('c1', 'agent', agentArgs('child')),
            replyStep('fin'),
          ],
          'child': [replyStep('done')],
        },
      );
      await rig.open();

      await rig.run('go');

      final rootRequest = rig.requestsOf('go').first;
      expect(toolNamesOf(rootRequest), containsAll(jobTools));
      final child = rig.requestsOf('child').single;
      expect(toolNamesOf(child), isNot(contains('job_output')));
      expect(toolNamesOf(child), isNot(contains('job_kill')));
      if (toolNamesOf(child).contains('exec')) {
        expect(execProperties(child), isNot(contains('run_in_background')));
      }
      expect(sessionOff(rig), isEmpty);
    });
  });

  group('agent-configuration «Лимиты фиксируются при открытии сессии»', () {
    test(
      'схема exec и срок задачи двух сессий до и после reloadConfig',
      () async {
        final env = SpawningEnv();
        final source = LayeredConfigSource(
          withValues(windowedValues(baseValues()), {
            'jobs': {'max_duration': '10m'},
          }),
        );
        final rig = build(
          env: env,
          source: source,
          scripts: {
            // Ключ скрипта — первое сообщение сессии, поэтому три запроса
            // сессии A идут одним списком шагов: ход 1, фоновый запуск и
            // ответ после него.
            'a1': [
              replyStep('ok'),
              oneCallStep('bg-a', 'exec', {
                'command': 'sleep 1000',
                'run_in_background': true,
              }),
              replyStep('started'),
            ],
            'b1': [
              oneCallStep('bg-b', 'exec', {
                'command': 'sleep 1000',
                'run_in_background': true,
              }),
              replyStep('started'),
            ],
          },
        );
        final a = await rig.core.runtime.createSession(
          SessionSpec(cwd: '/proj'),
        );
        await a.prompt([const TextContent('a1')]);

        source.user['jobs'] = {'max_duration': '2h'};
        final report = await rig.core.runtime.reloadConfig();
        expect(report.changedKeys, contains('jobs.max_duration'));
        final b = await rig.core.runtime.createSession(
          SessionSpec(cwd: '/proj'),
        );
        await a.prompt([const TextContent('a2')]);
        await b.prompt([const TextContent('b1')]);

        final aRequests = rig.requestsOf('a1');
        final bRequests = rig.requestsOf('b1');
        expect(timeoutText(aRequests.first), endsWith('are 600.'));
        expect(
          timeoutText(aRequests[1]),
          endsWith('are 600.'),
          reason: 'схема открытой сессии не меняется после reloadConfig',
        );
        expect(timeoutText(bRequests.first), endsWith('are 7200.'));

        expect(env.processes, hasLength(2));
        // Срок задачи — из снимка сессии: A останавливается через 600 с, B —
        // через 7200 с.
        await rig.clock.elapse(const Duration(seconds: 601));
        expect(env.processes[0].killCalls, 1, reason: 'срок сессии A — 600 с');
        expect(env.processes[1].killCalls, 0, reason: 'срок сессии B — 7200 с');
        await rig.clock.elapse(const Duration(seconds: 6600));
        expect(env.processes[1].killCalls, 1);
      },
    );

    test('jobs.enabled применяется после перезапуска: перезагрузка не '
        'выключает фон у новых сессий', () async {
      final source = LayeredConfigSource();
      final rig = build(
        source: source,
        scripts: {
          'a1': [replyStep('ok')],
          'b1': [replyStep('ok')],
        },
      );
      final a = await rig.core.runtime.createSession(SessionSpec(cwd: '/proj'));
      await a.prompt([const TextContent('a1')]);

      source.user['jobs'] = {'enabled': false};
      final report = await rig.core.runtime.reloadConfig();
      final b = await rig.core.runtime.createSession(SessionSpec(cwd: '/proj'));
      await b.prompt([const TextContent('b1')]);

      expect(report.restartRequiredKeys, ['jobs.enabled']);
      expect(toolNamesOf(rig.requestsOf('b1').single), containsAll(jobTools));
      expect(sessionOff(rig), isEmpty);
    });
  });
}
