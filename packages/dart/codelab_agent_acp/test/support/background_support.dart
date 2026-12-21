import 'dart:async';
import 'dart:convert';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart'
    hide SessionId, TextContent;
import 'package:codelab_acp_transports/codelab_acp_transports.dart';
import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_core/testing.dart';
import 'package:test/test.dart';

import 'server_harness.dart';

/// Общие помощники тестов расширения `background` (change
/// `stream-background-job-output`, итерация 1, задачи 1.5 и 1.7; design.md
/// D13, D14).
///
/// Почему отдельный файл: тесты «Вывод локальной задачи», «Остановка
/// пользователем», «Догон после session/load» и «Метка при реплее» строятся
/// на одном и том же — управляемом фоновом процессе, клиенте с ключом
/// `background` и выборке кадров с провода. Всё наблюдаемое берётся с провода
/// (кадры клиента): новых классов пакета тесты не используют.

/// `clientCapabilities` с `terminal` и расширением `background` версии 1
/// (`clientCapabilities._meta.codelab.background`, D14).
const backgroundCaps = <String, Object?>{
  'fs': {'readTextFile': true, 'writeTextFile': true},
  'terminal': true,
  '_meta': {
    'codelab': {
      'background': {'version': 1},
    },
  },
};

/// Те же возможности без расширения: прежний клиент (D14, «Без согласования»).
const plainCaps = <String, Object?>{
  'fs': {'readTextFile': true, 'writeTextFile': true},
  'terminal': true,
};

/// `clientCapabilities` с произвольным значением `background` (проверка
/// строгого сравнения версии: `1.0`, `"1"`).
Map<String, Object?> capsWithBackground(Object? background) => {
  'fs': {'readTextFile': true, 'writeTextFile': true},
  'terminal': true,
  '_meta': {
    'codelab': {'background': background},
  },
};

/// Шаг сценария модели: один вызов инструмента.
Map<String, Object?> toolStep(String id, String name, Object arguments) => {
  'reply': [
    {
      'toolCall': {'id': id, 'name': name, 'arguments': arguments},
    },
  ],
};

/// Шаг сценария модели: текстовый ответ.
Map<String, Object?> textStep(String text) => {
  'reply': [
    {'text': text},
  ],
};

/// Запуск фоновой команды (`exec` с `run_in_background`).
Map<String, Object?> startStep([String id = 'call_1']) =>
    toolStep(id, 'exec', {'command': 'dev-server', 'run_in_background': true});

/// Модель, шаги которой строятся в момент вызова.
///
/// Почему: шаг `job_kill` модели должен назвать id задачи, а он известен
/// только после запуска (`SequentialIdGenerator` харнесса тратит id и на
/// сессию, поэтому литерал в сценарии хрупок). Каждый шаг — `() => step`, в
/// нём тест читает id из своей переменной. [contexts] запоминает контекст
/// каждого запроса к модели: так тест видит уведомление о задаче
/// (`The background command was stopped by the user.`).
StreamFunction Function(Clock, Logger) stagedModel(
  List<Map<String, Object?> Function()> steps, {
  List<LlmContext>? contexts,
}) {
  return (clock, logger) {
    var index = 0;
    return (model, context, {cancel}) {
      contexts?.add(context);
      final step = steps[index++]();
      final script = ScriptedStreamFunction.fromJson({
        'steps': [step],
      }, clock: clock);
      return script.call(model, context, cancel: cancel);
    };
  };
}

/// Текст всех сообщений контекста модели одной строкой.
String messagesText(LlmContext context) => [
  for (final message in context.messages)
    message.content.whereType<TextContent>().map((b) => b.text).join('\n'),
].join('\n---\n');

/// Фоновый процесс, выводом и выходом которого управляет тест.
///
/// Почему: настоящие процессы и системные часы дают недетерминированное
/// разбиение вывода, а сценарии объединения (50 мс, 64 КиБ) и вытеснения
/// кольца требуют точных чанков по `FakeClock`.
///
/// Как использовать: [emit] кладёт чанк в `chunks`, [exit] завершает процесс
/// и закрывает поток (порядок `chunks` до `exited`, как у `LocalExecutionEnv`);
/// `kill()` считает вызовы и завершает процесс сигналом `SIGTERM`.
final class ControlledProcess implements BackgroundProcess {
  final _chunks = StreamController<String>();
  final _exited = Completer<ExecExit>();

  /// Сколько раз вызван `kill()`.
  int killCalls = 0;

  bool get isRunning => !_exited.isCompleted;

  /// Печатает [text] в вывод процесса.
  void emit(String text) => _chunks.add(text);

  /// Процесс выходит сам с [code].
  void exit(int code) {
    if (_exited.isCompleted) return;
    unawaited(_chunks.close());
    _exited.complete(ExecExit(exitCode: code));
  }

  @override
  BackgroundEnvKind get kind => BackgroundEnvKind.local;

  @override
  BackgroundOutputSource get outputSource => BackgroundOutputSource.stream;

  /// Чтения при создании снимка задачи (background-job-contains, D2).
  int pidReads = 0;

  @override
  int? get pid {
    pidReads++;
    return 4242;
  }

  @override
  String? get terminalId => null;

  @override
  Stream<String> get chunks => _chunks.stream;

  @override
  Future<ExecExit> get exited => _exited.future;

  @override
  Future<Result<TerminalSnapshot, ExecError>> snapshot() async =>
      const Err(ExecError(ExecErrorCode.unknown));

  @override
  Future<void> kill() async {
    killCalls++;
    if (_exited.isCompleted) return;
    unawaited(_chunks.close());
    _exited.complete(const ExecExit(signal: 'SIGTERM'));
  }

  @override
  Future<void> release() async {}
}

/// Локальный env с листингом и портом [BackgroundShell]: отдаёт
/// [ControlledProcess] по одному на `spawn`.
final class ControlledBackgroundEnv
    implements ExecutionEnv, DirectoryListing, BackgroundShell {
  ControlledBackgroundEnv() : _inner = MemoryExecutionEnv(cwd: '/work/demo');

  final MemoryExecutionEnv _inner;

  /// Процессы в порядке `spawn`.
  final processes = <ControlledProcess>[];

  ControlledProcess get process => processes.single;

  @override
  String get cwd => _inner.cwd;

  @override
  Future<Result<BackgroundProcess, ExecError>> spawn(
    String command,
    BackgroundExecOptions options,
  ) async {
    final process = ControlledProcess();
    processes.add(process);
    return Ok(process);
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

/// Транспорт клиента, запоминающий момент прихода каждого кадра по часам
/// теста: так проверяется «не чаще одного `output` в 50 мс» (D14).
final class StampedTransport implements AcpTransport {
  StampedTransport(this._inner, this._clock);

  final AcpTransport _inner;
  final Clock _clock;

  /// Кадры агента с временем прихода.
  final stamped = <({DateTime at, JsonRpcMessage message})>[];

  @override
  Stream<JsonRpcMessage> get inbound => _inner.inbound.map((message) {
    stamped.add((at: _clock.now(), message: message));
    return message;
  });

  @override
  Stream<AcpTransportEvent> get events => _inner.events;

  @override
  AcpTransportState get state => _inner.state;

  @override
  Future<void> start() => _inner.start();

  @override
  Future<void> send(JsonRpcMessage message) => _inner.send(message);

  @override
  Future<void> close({Duration? timeout}) => _inner.close(timeout: timeout);
}

/// Уведомления [method] в порядке прихода: их `params`.
List<Map<String, Object?>> notificationsOf(
  Iterable<JsonRpcMessage> frames,
  String method,
) => [
  for (final frame in frames)
    if (frame case JsonRpcNotification(
      method: final m,
      :final params,
    ) when m == method)
      params! as Map<String, Object?>,
];

/// Номер кадра [method]-уведомления с `params` [params] среди [frames].
int indexOfNotification(
  List<JsonRpcMessage> frames,
  String method,
  Map<String, Object?> params,
) => frames.indexWhere(
  (f) => f is JsonRpcNotification && f.method == method && f.params == params,
);

/// Методы `terminal/*` и `fs/*` в запросах агента клиенту.
List<String> clientSideRequests(Iterable<JsonRpcMessage> frames) => [
  for (final frame in frames)
    if (frame is JsonRpcRequest &&
        (frame.method.startsWith('terminal/') ||
            frame.method.startsWith('fs/')))
      frame.method,
];

/// Финальный `tool_call_update` (`completed`) вызова [toolCallId].
Map<String, Object?> finalUpdateOf(
  Iterable<JsonRpcMessage> frames,
  String toolCallId,
) => TestClient.updates(frames).lastWhere(
  (u) =>
      u['toolCallId'] == toolCallId &&
      u['sessionUpdate'] == 'tool_call_update' &&
      u['status'] == 'completed',
);

/// `_meta.codelab.background` кадра вызова или `null`.
Map<String, Object?>? backgroundMeta(Map<String, Object?> update) {
  final meta = update['_meta'];
  if (meta is! Map) return null;
  final codelab = meta['codelab'];
  if (codelab is! Map) return null;
  final background = codelab['background'];
  return background is Map ? background.cast<String, Object?>() : null;
}

/// Id задачи из текста результата `exec` (`Started in background as job_…`):
/// не зависит от `_meta`, поэтому тесты остановки не краснеют из-за привязки.
String jobIdOfResult(Map<String, Object?> finalUpdate) {
  final match = RegExp(
    r'job_[0-9a-z]{8}',
  ).firstMatch(jsonEncode(finalUpdate['content']));
  if (match == null) {
    fail('нет id задачи в результате exec: ${finalUpdate['content']}');
  }
  return match.group(0)!;
}

/// `agentCapabilities._meta.codelab` ответа `initialize`.
Map<String, Object?> codelabCapabilities(JsonRpcResponse response) {
  final agent = response.resultMap['agentCapabilities'];
  if (agent is! Map) return const {};
  final meta = agent['_meta'];
  if (meta is! Map) return const {};
  final codelab = meta['codelab'];
  return codelab is Map ? codelab.cast<String, Object?>() : const {};
}

/// Клиент, подключённый к серверу харнесса отдельным соединением, с
/// инициализацией [capabilities] и транспортом, запоминающим время кадров.
Future<(TestClient, StampedTransport)> connectStamped(
  ServerHarness h, {
  Object? capabilities = backgroundCaps,
}) async {
  final link = InProcessAcpLink();
  unawaited(h.server.serve(link.agent));
  final transport = StampedTransport(link.client, h.clock);
  final client = TestClient(transport);
  await client.start();
  await client.request(
    'initialize',
    ServerHarness.initializeParams(clientCapabilities: capabilities),
  );
  return (client, transport);
}

/// `session/new` в `/work/demo` и режим `bypass` на клиенте [client].
Future<String> newBypassSession(TestClient client) async {
  final response = await client.request('session/new', {
    'cwd': '/work/demo',
    'mcpServers': <Object?>[],
  });
  final sessionId = response.resultMap['sessionId']! as String;
  await client.request('session/set_mode', {
    'sessionId': sessionId,
    'modeId': 'bypass',
  });
  return sessionId;
}

/// `session/prompt` с одним текстовым блоком на клиенте [client].
Future<JsonRpcResponse> promptOn(
  TestClient client,
  String sessionId,
  String text,
) => client.request('session/prompt', {
  'sessionId': sessionId,
  'prompt': [
    {'type': 'text', 'text': text},
  ],
});

/// Двигает часы теста шагами, отдавая циклу событий выполнить доставку,
/// пока [done] не станет истинным (не больше [maxSteps] шагов).
///
/// Почему шагами: отправитель потока объединяет вывод по `Clock` агента
/// (50 мс), поэтому одним `elapse` большой длины границы кусков теряются.
Future<void> advanceUntil(
  ServerHarness h,
  bool Function() done, {
  Duration step = const Duration(milliseconds: 10),
  int maxSteps = 400,
}) async {
  for (var i = 0; i < maxSteps && !done(); i++) {
    await pumpEventQueue();
    await h.clock.elapse(step);
  }
  await pumpEventQueue();
}

/// Запускает фоновую задачу на сессии [sessionId] клиента [client]
/// (сценарий: `exec` в фоне, затем «Started.»); возвращает id задачи.
Future<String> startJobOn(
  TestClient client,
  String sessionId, {
  String toolCallId = 'call_1',
}) async {
  final response = await promptOn(client, sessionId, 'Start the server');
  expect(response.resultMap, {'stopReason': 'end_turn'});
  return jobIdOfResult(finalUpdateOf(client.received, toolCallId));
}
