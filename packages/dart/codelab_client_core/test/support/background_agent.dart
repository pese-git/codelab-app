// Обвязка тестов вывода фоновых задач в клиентском ядре (задача 1.12a change
// `stream-background-job-output`, редакция 2026-12-14; design.md D17, D20):
// рабочее пространство на `FakeAcpTransport`, в котором тест играет агента, с
// флагом хоста `showBackgroundOutput`, общим журналом ядра клиента и kit,
// необязательным счётчиком записей снимка восстановления и поддельным
// раннером процессов терминала клиента (снимки STO для `kind: terminal`).
//
// Время: окно публикации 100 мс (Q22) тест ведёт через `ManualTimers`:
// `BackgroundAgent` создаётся внутри `timers.run`, а `settle()` сдвигает
// время на окно. `Future.delayed` не используется (`testing.md` §20). Порядок
// кадров задаёт сам тест прямыми `emitInbound`.

import 'dart:async';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_acp_testing/codelab_acp_testing.dart';
import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:codelab_client_core/codelab_client_core.dart';
import 'package:test/test.dart' show pumpEventQueue;

import 'manual_timers.dart';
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

/// Транспорт «прежнего соединения»: подписка на `inbound` не снимается при
/// замене, а `close` ничего не закрывает, поэтому кадр доходит до ядра позже
/// замены — модель позднего события (`streaming.md` §9). Обычный
/// `FakeAcpTransport` после замены закрыт и на `emitInbound` бросает. Тот же
/// приём, что в `codelab_client_acp/test/application/background_extension_test.dart`.
final class LateTransport implements AcpTransport {
  LateTransport(this.inner);

  final FakeAcpTransport inner;

  @override
  Stream<JsonRpcMessage> get inbound => _NoCancelStream(inner.inbound);

  @override
  Stream<AcpTransportEvent> get events => inner.events;

  @override
  AcpTransportState get state => inner.state;

  @override
  Future<void> start() => inner.start();

  @override
  Future<void> send(JsonRpcMessage message) => inner.send(message);

  @override
  Future<void> close({Duration? timeout}) async {}

  void emitInbound(JsonRpcMessage message) => inner.emitInbound(message);
}

final class _NoCancelStream extends Stream<JsonRpcMessage> {
  _NoCancelStream(this._source);

  final Stream<JsonRpcMessage> _source;

  @override
  StreamSubscription<JsonRpcMessage> listen(
    void Function(JsonRpcMessage event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => _NoCancelSubscription(
    _source.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    ),
  );
}

final class _NoCancelSubscription
    implements StreamSubscription<JsonRpcMessage> {
  _NoCancelSubscription(this._inner);

  final StreamSubscription<JsonRpcMessage> _inner;

  @override
  Future<void> cancel() => Future<void>.value();

  @override
  void onData(void Function(JsonRpcMessage data)? handleData) =>
      _inner.onData(handleData);

  @override
  void onError(Function? handleError) => _inner.onError(handleError);

  @override
  void onDone(void Function()? handleDone) => _inner.onDone(handleDone);

  @override
  void pause([Future<void>? resumeSignal]) => _inner.pause(resumeSignal);

  @override
  void resume() => _inner.resume();

  @override
  bool get isPaused => _inner.isPaused;

  @override
  Future<E> asFuture<E>([E? futureValue]) => _inner.asFuture(futureValue);
}

/// Окно публикации вывода фоновых задач (Q22; константа STO, D5).
const publishWindow = Duration(milliseconds: 100);

/// Хранилище снимка восстановления, считающее записи («вывод фоновой задачи
/// не пишет снимок», D17).
final class CountingSnapshotStore implements WorkspaceSnapshotStore {
  var writes = 0;

  @override
  Future<String?> read() async => null;

  @override
  Future<void> write(String snapshot) async => writes++;

  @override
  Future<void> clear() async {}
}

/// ЗАГЛУШКА сигнатуры (задача 1.12a; настоящий метод вводит 1.13a):
/// `ClientWorkspace.stopBackgroundJob(sessionId, toolCallId)` — по spec
/// acp-client-kit «Вывод фоновых задач в клиенте». Расширение, а не член
/// интерфейса, чтобы не ломать двойники `ClientWorkspace` в app; после
/// 1.13a член интерфейса его перекрывает, и расширение удаляется.
extension StopBackgroundJobStub on ClientWorkspace {
  Future<void> stopBackgroundJob(
    SessionId sessionId,
    ToolCallId toolCallId,
  ) => throw UnimplementedError(
    'ClientWorkspace.stopBackgroundJob(sessionId, toolCallId) — задача 1.13a',
  );
}

/// Рабочее пространство, подключённое к агенту на [transport].
final class BackgroundAgent {
  /// [capabilities] — что агент объявит в `initialize`; [host] — флаг хоста
  /// `showBackgroundOutput` (по умолчанию включён: это единственное, чем
  /// отличается app от CLI, Q10).
  ///
  /// [lateTransports] — резолвер отдаёт ядру клиента [LateTransport] поверх
  /// текущего [transport]; обёртки копятся в [opened] (сценарий «поздний
  /// кадр прежнего соединения»).
  ///
  /// [timers] — ручное время зоны, в которой создан агент; [snapshots] —
  /// хранилище снимка восстановления (включает `restoreProject`);
  /// [terminalRunner] — раннер процессов терминала клиента для сценариев
  /// `kind: terminal`.
  BackgroundAgent({
    required ManualTimers timers,
    AgentCapabilities capabilities = backgroundCapabilities,
    bool host = true,
    bool lateTransports = false,
    CountingSnapshotStore? snapshots,
    FakeTerminalProcessRunner? terminalRunner,
  }) : this._(
         RecordingLogger(),
         timers,
         capabilities,
         host,
         lateTransports,
         snapshots,
         terminalRunner,
       );

  BackgroundAgent._(
    RecordingLogger log,
    this.timers,
    AgentCapabilities capabilities,
    bool host,
    this.lateTransports,
    this.snapshots,
    this.terminalRunner,
  ) : logger = log,
      application = AcpClientApplication(
        transport: FakeAcpTransport(),
        showBackgroundOutput: host,
        logger: log,
        terminalProcessRunner: terminalRunner,
        // Окно STO нулевое: оно проверяется своими тестами, а здесь
        // время ведёт только окно фоновых задач.
        terminalOutputInterval: Duration.zero,
      ) {
    transport.initializeAgentCapabilities = capabilities;
  }

  final ManualTimers timers;
  final CountingSnapshotStore? snapshots;
  final FakeTerminalProcessRunner? terminalRunner;

  /// Ядро клиента; его журнал и журнал kit — один и тот же [logger].
  final AcpClientApplication application;

  final RecordingLogger logger;

  /// Транспорт текущего процесса агента; резолвер читает его при каждом
  /// открытии, поэтому [restartAgent] подменяет агента для `reconnect`.
  var transport = FakeAcpTransport();

  final bool lateTransports;

  /// Обёртки, отданные ядру клиента, по порядку открытия.
  final opened = <LateTransport>[];

  AcpTransport _open() {
    if (!lateTransports) {
      return transport;
    }
    final late = LateTransport(transport);
    opened.add(late);
    return late;
  }

  late final ClientWorkspace workspace = ClientWorkspace(
    backend: AcpClientBackend(application),
    resolvers: [ConfigTransportResolver(stdio: (_) => _open())],
    snapshots: snapshots,
    logger: logger,
  );

  /// Новый «процесс» агента для следующего `reconnect()`.
  void restartAgent({
    AgentCapabilities capabilities = backgroundLoadCapabilities,
  }) =>
      transport = FakeAcpTransport()
        ..initializeAgentCapabilities = capabilities;

  Future<void> start() async {
    if (snapshots != null) {
      await workspace.restoreProject();
    }
    await workspace.connect(
      const StdioProfile(id: 'agent', label: 'Agent', command: 'agent'),
      projectDirectory: '/work',
    );
  }

  /// Сдвигает время на окно публикации и даёт дойти микрозадачам: после
  /// вызова все отложенные публикации вывода выполнены.
  Future<void> settle() async {
    await pumpEventQueue();
    timers.elapse(publishWindow);
    await pumpEventQueue();
  }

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
    String? signal,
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
        'signal': signal,
        'outputBytes': outputBytes,
      },
    ),
  );

  Future<void> dispose() async {
    await workspace.dispose();
    await application.dispose();
  }
}
