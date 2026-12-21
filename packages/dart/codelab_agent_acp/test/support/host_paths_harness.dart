import 'dart:async';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart' hide SessionId;
import 'package:codelab_acp_transports/codelab_acp_transports.dart';
import 'package:codelab_agent_acp/codelab_agent_acp.dart';
import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_core/testing.dart';

import 'server_harness.dart';

/// Сервер с заданным `AcpServerConfig.hostPaths` и рантаймом-шпионом.
///
/// Почему отдельно от `ServerHarness`: общий харнес собирает `AcpServerConfig`
/// без `hostPaths`, а сервер получает его только в change `unify-host-paths`
/// (задача 2.2). Пока поле не существует, добавление параметра в общий харнес
/// сломало бы компиляцию всех тестов пакета, а не только красных тестов
/// 2.1/2.3/2.5. Когда реализация 2.2 добавит поле, параметр можно перенести в
/// `ServerHarness.start` и удалить этот файл.
///
/// Для чего: тесты границы «путь хоста ↔ путь ядра» (design.md change
/// `unify-host-paths`, D6, D7, D14) видят, какой `cwd` сервер передал ядру
/// (`SessionSpec.cwd`, `loadSession`, `listSessions`), и лог сервера.
///
/// Как использовать: `HostPathsHarness.start(hostPaths: HostPaths.windows)`;
/// без `hostPaths` сервер создаётся без поля (проверка умолчания `posix`).
/// Остальное — как у `ServerHarness`: модель `scripted`, `FakeClock`,
/// журнал в памяти.
final class HostPathsHarness {
  HostPathsHarness._(
    this.server,
    this.client,
    this.logger,
    this.store,
    this.runtime,
  );

  static Future<HostPathsHarness> start({
    HostPaths? hostPaths,
    ExecutionEnv Function(String cwd)? localEnv,
    List<Map<String, Object?>> steps = const [],
    JournalStore? sessions,
  }) async {
    final clock = FakeClock();
    final logger = RecordingLogger();
    final store = sessions ?? JournalStore();
    final model = ScriptedStreamFunction.fromJson({
      'steps': steps,
    }, clock: clock);
    final core = buildAgentCore(
      profile: HostProfile.of('agent-serve').narrowed({
        if (localEnv == null)
          HostCapability.fileListing: const CapabilityOff(
            'клиент не на этой машине',
          ),
      }),
      services: AgentCoreServices(
        baseEnv: HostEnv(MemoryExecutionEnv(cwd: '/', clock: clock)),
        gate: const UnusedGate(),
        logger: logger,
        clock: clock,
        ids: SequentialIdGenerator(),
        sessions: store,
      ),
      config: CoreConfig(defaultModel: scriptedModel),
      streamFunction: (model_, context, {cancel}) =>
          model.call(model_, context, cancel: cancel),
    );
    final runtime = SpyRuntime(core.runtime);
    final server = AcpAgentServer(
      core: BuiltAgentCore(plan: core.plan, runtime: runtime),
      config: hostPaths == null
          ? AcpServerConfig(agentInfo: testAgentInfo, localEnv: localEnv)
          : AcpServerConfig(
              agentInfo: testAgentInfo,
              localEnv: localEnv,
              hostPaths: hostPaths,
            ),
      logger: logger,
      clock: clock,
    );
    final link = InProcessAcpLink();
    unawaited(server.serve(link.agent));
    final client = TestClient(link.client);
    await client.start();
    return HostPathsHarness._(server, client, logger, store, runtime);
  }

  final AcpAgentServer server;
  final TestClient client;
  final RecordingLogger logger;
  final JournalStore store;
  final SpyRuntime runtime;

  /// `initialize` с `fs` и `terminal`, как у codelab-app.
  Future<JsonRpcResponse> initialize() =>
      client.request('initialize', ServerHarness.initializeParams());

  /// `session/new` с `cwd` как есть; ответ возвращается без разбора.
  Future<JsonRpcResponse> sessionNew(String cwd) =>
      client.request('session/new', {'cwd': cwd, 'mcpServers': <Object?>[]});

  /// `session/new`, который обязан удаться; id сессии из ответа.
  /// Уведомление `available_commands_update` снимается из очереди.
  Future<String> newSession(String cwd) async {
    final response = await sessionNew(cwd);
    if (response.errorCode != null) {
      throw StateError('session/new failed: ${response.error?.message}');
    }
    await client.next();
    return response.resultMap['sessionId']! as String;
  }

  /// `session/prompt` с одним текстовым блоком.
  Future<JsonRpcResponse> prompt(String sessionId, String text) =>
      client.request('session/prompt', {
        'sessionId': sessionId,
        'prompt': [
          {'type': 'text', 'text': text},
        ],
      });

  /// Запросы агента к клиенту (`fs/*`, `terminal/*`, `session/request_permission`)
  /// в порядке прихода.
  List<JsonRpcRequest> agentRequests([String? method]) => [
    for (final m in client.received)
      if (m is JsonRpcRequest && (method == null || m.method == method)) m,
  ];

  /// Записи лога с событием [event].
  List<LogRecord> logs(String event) => logger.eventsOf(event);

  Future<void> dispose() => server.shutdown(grace: Duration.zero);
}

/// Рантайм-прокси: запоминает `cwd`, которые сервер передал ядру, остальное
/// отдаёт настоящему рантайму.
final class SpyRuntime implements AgentRuntime {
  SpyRuntime(this.inner);

  final AgentRuntime inner;

  /// `SessionSpec` каждого `createSession`.
  final specs = <SessionSpec>[];

  /// `cwd` каждого `loadSession`.
  final loads = <String?>[];

  /// `cwd` каждого `listSessions`.
  final lists = <String?>[];

  @override
  Future<AgentSession> createSession(SessionSpec spec) {
    specs.add(spec);
    return inner.createSession(spec);
  }

  @override
  Future<AgentSession> loadSession(
    SessionId id,
    SessionHostPorts ports, {
    ModelRef? model,
    String? cwd,
    Future<bool> Function(String journalCwd)? admitJournalCwd,
    List<McpServerConfig> mcpServers = const [],
  }) {
    loads.add(cwd);
    return inner.loadSession(
      id,
      ports,
      model: model,
      cwd: cwd,
      admitJournalCwd: admitJournalCwd,
      mcpServers: mcpServers,
    );
  }

  @override
  Future<SessionPage> listSessions({
    String? cwd,
    String? cursor,
    int pageSize = 50,
  }) {
    lists.add(cwd);
    return inner.listSessions(cwd: cwd, cursor: cursor, pageSize: pageSize);
  }

  @override
  ModelCatalog get models => inner.models;

  @override
  SubagentsInfo? get subagents => inner.subagents;

  @override
  Future<void> dispose() => inner.dispose();

  // Остальные методы тестам границы путей не нужны: вызов упадёт явно.
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
