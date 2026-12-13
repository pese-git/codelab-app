// Обвязка тестов вывода фоновых задач (задача 1.12 change
// `stream-background-job-output`; design.md D14, D17): рабочее пространство
// на `FakeAcpTransport`, в котором тест играет агента, с флагом хоста
// `showBackgroundOutput` и общим журналом ядра клиента и kit.
//
// Почему не `KitAgent`/`UsageAgent`: им нужен параметр
// `AcpClientApplication(showBackgroundOutput:)` (задача 1.11), а добавление
// его туда сделало бы красными чужие тесты. Собственная обвязка держит
// красными только тесты этого change. Гонок и таймеров нет: порядок кадров
// задаёт сам тест прямыми `emitInbound`.

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_acp_testing/codelab_acp_testing.dart';
import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:codelab_client_core/codelab_client_core.dart';

import 'usage_agent.dart' show RecordingLogger;

/// Маркер секрета в выводе процесса: показ не маскирует его (Q13), а журнал
/// не должен нести текст вывода вообще (D18, `AGENTS.md` §16).
const secretLine = 'Authorization: Bearer abc123';

/// Агент объявил `background: {"version": 1}` (D14).
const backgroundCapabilities = AgentCapabilities(
  meta: {
    'codelab': {
      'background': {'version': 1},
    },
  },
);

/// То же, что [backgroundCapabilities], плюс `loadSession` (переподключение
/// и `session/load` — сценарий «Догон после переподключения»).
const backgroundLoadCapabilities = AgentCapabilities(
  loadSession: true,
  meta: {
    'codelab': {
      'background': {'version': 1},
    },
  },
);

/// `background` и `sessionActions`: сессию можно удалить, то есть закрыть в
/// клиенте (сценарий «Поздний и чужой вывод»).
const backgroundDeletableCapabilities = AgentCapabilities(
  meta: {
    'codelab': {
      'background': {'version': 1},
      'sessionActions': {'version': 1},
    },
  },
);

/// Вызов `exec`, запустивший задачу: первый кадр `tool_call`.
Map<String, Object?> execCall(String id) => {
  'sessionUpdate': 'tool_call',
  'toolCallId': id,
  'title': 'Run npm start',
  'kind': 'execute',
  'status': 'in_progress',
  'rawInput': {'command': 'npm start', 'background': true},
};

/// Финальный `tool_call_update` вызова с `_meta.codelab.background` (D14):
/// [jobId] и [kind] — метка, [terminalId] — блок `terminal` в `content`.
Map<String, Object?> execDone(
  String id, {
  String? jobId,
  String kind = 'local',
  String? terminalId,
}) => {
  'sessionUpdate': 'tool_call_update',
  'toolCallId': id,
  'status': 'completed',
  if (terminalId != null)
    'content': [
      {'type': 'terminal', 'terminalId': terminalId},
    ],
  if (jobId != null)
    '_meta': {
      'codelab': {
        'background': {'jobId': jobId, 'kind': kind},
      },
    },
};

/// `tool_call` реплея `session/load`: метка со `state` (D14).
Map<String, Object?> replayCall(
  String id, {
  required String jobId,
  String state = 'running',
}) => {
  ...execCall(id),
  '_meta': {
    'codelab': {
      'background': {'jobId': jobId, 'kind': 'local', 'state': state},
    },
  },
};

/// Рабочее пространство, подключённое к агенту на [transport].
final class BackgroundAgent {
  /// [capabilities] — что агент объявит в `initialize`; [host] — флаг хоста
  /// `showBackgroundOutput` (по умолчанию включён: это единственное, чем
  /// отличается app от CLI, Q10).
  BackgroundAgent({
    AgentCapabilities capabilities = backgroundCapabilities,
    bool host = true,
  }) : this._(RecordingLogger(), capabilities, host);

  BackgroundAgent._(
    RecordingLogger log,
    AgentCapabilities capabilities,
    bool host,
  ) : logger = log,
      application = AcpClientApplication(
        transport: FakeAcpTransport(),
        showBackgroundOutput: host,
        logger: log,
      ) {
    transport.initializeAgentCapabilities = capabilities;
  }

  /// Ядро клиента; его журнал и журнал kit — один и тот же [logger].
  final AcpClientApplication application;

  final RecordingLogger logger;

  /// Транспорт текущего процесса агента; резолвер читает его при каждом
  /// открытии, поэтому [restartAgent] подменяет агента для `reconnect`.
  var transport = FakeAcpTransport();

  late final ClientWorkspace workspace = ClientWorkspace(
    backend: AcpClientBackend(application),
    resolvers: [ConfigTransportResolver(stdio: (_) => transport)],
    logger: logger,
  );

  /// Новый «процесс» агента для следующего `reconnect()`.
  void restartAgent({
    AgentCapabilities capabilities = backgroundLoadCapabilities,
  }) =>
      transport = FakeAcpTransport()
        ..initializeAgentCapabilities = capabilities;

  Future<void> start() => workspace.connect(
    const StdioProfile(id: 'agent', label: 'Agent', command: 'agent'),
    projectDirectory: '/work',
  );

  Future<SessionHandle> newSession(String id) async {
    final request = next(sessionNewMethod);
    final handle = workspace.newSession();
    respond(await request, {'sessionId': id});
    return handle;
  }

  Future<JsonRpcRequest> next(String method) async =>
      await transport.sent.firstWhere(
            (message) => message is JsonRpcRequest && message.method == method,
          )
          as JsonRpcRequest;

  void respond(JsonRpcRequest request, Object? result) => transport.emitInbound(
    JsonRpcMessage.response(id: request.id, result: result),
  );

  /// `session/update` с [update] для [sessionId].
  void update(String sessionId, Map<String, Object?> update) =>
      transport.emitInbound(
        JsonRpcMessage.notification(
          method: sessionUpdateMethod,
          params: {'sessionId': sessionId, 'update': update},
        ),
      );

  /// `_codelab/background/output` (D14); поля [params] перекрывают
  /// значения по умолчанию, а `null` удаляет поле — так тесты собирают
  /// уведомления неверной формы.
  void output({
    String sessionId = 's1',
    String toolCallId = 'call_5',
    String jobId = 'job_1',
    required Object? offset,
    required Object? text,
    Map<String, Object?> params = const {},
  }) => transport.emitInbound(
    JsonRpcMessage.notification(
      method: '_codelab/background/output',
      params: {
        'sessionId': sessionId,
        'toolCallId': toolCallId,
        'jobId': jobId,
        'offset': offset,
        'text': text,
        ...params,
      }..removeWhere((_, value) => value == null),
    ),
  );

  /// `_codelab/background/exit` (D14).
  void exit({
    String sessionId = 's1',
    String toolCallId = 'call_5',
    String jobId = 'job_1',
    String state = 'exited',
    int? exitCode = 0,
    int outputBytes = 0,
  }) => transport.emitInbound(
    JsonRpcMessage.notification(
      method: '_codelab/background/exit',
      params: {
        'sessionId': sessionId,
        'toolCallId': toolCallId,
        'jobId': jobId,
        'state': state,
        'exitCode': exitCode,
        'signal': null,
        'outputBytes': outputBytes,
      },
    ),
  );

  Future<void> dispose() async {
    await workspace.dispose();
    await application.dispose();
  }
}
