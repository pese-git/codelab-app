// Общая обвязка тестов снимков вывода терминала (change
// `show-terminal-output-in-tool-call`, раздел 2 `tasks.md`): клиент на
// `FakeAcpTransport`, управляемые процессы и журнал в памяти.
//
// Почему отдельный файл: три тестовых файла (2.1, 2.3, 2.5) строят одну и ту
// же сцену — сессия, ход, `terminal/create`, живой кадр с блоком терминала.
// Тесты детерминированы: порядок событий задаёт тест, время не ждётся;
// `pump` лишь прокачивает очередь событий (`docs/architecture/testing.md`).

import 'dart:async';
import 'dart:convert';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_acp_testing/codelab_acp_testing.dart';
import 'package:codelab_client_acp/codelab_client_acp.dart';

const harnessSession = SessionId('session-1');

/// Прокачивает очередь событий (микрозадачи и нулевые таймеры), не ожидая
/// времени.
Future<void> pump() async {
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
}

/// Процесс, чьим выходом и выводом управляет тест; `kill()` НЕ завершает его.
///
/// Нужен там, где `FakeTerminalProcessHandle` не подходит: он выходит прямо в
/// `kill()`, а гонки «release ↔ выход» и «поздний выход прежнего соединения»
/// требуют выхода, который тест вызывает сам. От него наследуются тестовые
/// двойники с управляемым `kill` (например, затвор в
/// `terminal_response_after_disconnect_test.dart`).
class ManualTerminalHandle implements TerminalProcessHandle {
  /// [byteLimit] — `outputByteLimit` терминала: буфер вытесняет начало, а
  /// полный объём вывода [totalBytes] продолжает расти (как у адаптера).
  ManualTerminalHandle({this.byteLimit});

  final int? byteLimit;
  final _changes = StreamController<void>.broadcast();

  /// Живой буфер в байтах UTF-8; начало вытесняется по [byteLimit].
  final _bytes = <int>[];

  /// Сколько байт вытеснено с начала: абсолютная позиция начала буфера.
  var _evicted = 0;
  final _exit = Completer<TerminalProcessState>();
  TerminalProcessState _state = const TerminalProcessState.running();
  var killCalls = 0;

  /// Есть ли подписчик у потока изменений: тест проверяет, что ядро клиента
  /// отменило подписку (D6: удаление снимка отменяет подписку).
  bool get hasSubscribers => _changes.hasListener;

  /// Сколько раз прочитан полный `output`: снимок должен читать
  /// `outputTail`, а не `output` (раздел 9 `tasks.md`).
  var outputReads = 0;

  /// Последний `maxBytes`, переданный в [outputTail].
  int? lastTailMaxBytes;

  /// Аргументы всех вызовов [outputSince] — тест проверяет, что поток читает
  /// с курсора, а не копит вывод (`maxBytes` не больше 64 КиБ).
  final sinceCalls = <({int offset, int maxBytes})>[];

  /// Полный объём вывода в байтах без учёта вытеснения.
  int get totalBytes => _evicted + _bytes.length;

  @override
  String get output {
    outputReads++;
    return utf8.decode(_bytes, allowMalformed: true);
  }

  /// Хвост по UTF-8, выровненный вперёд до границы символа; `output` не
  /// читает и [outputReads] не увеличивает.
  @override
  ({String text, bool cut}) outputTail(int maxBytes) {
    lastTailMaxBytes = maxBytes;
    if (_bytes.length <= maxBytes) {
      return (text: utf8.decode(_bytes, allowMalformed: true), cut: false);
    }
    var start = _bytes.length - maxBytes;
    while (start < _bytes.length && (_bytes[start] & 0xC0) == 0x80) {
      start++;
    }
    return (
      text: utf8.decode(_bytes.sublist(start), allowMalformed: true),
      cut: true,
    );
  }

  /// Контракт порта `outputSince` (spec `acp-terminal-client` «Чтение вывода
  /// terminal-процесса с позиции»), O(N) допустимо для тестового двойника.
  @override
  ({int from, int to, String text, int total}) outputSince(
    int offset,
    int maxBytes,
  ) {
    if (offset < 0 || maxBytes < 1) {
      throw ArgumentError('offset >= 0 and maxBytes >= 1 required');
    }
    sinceCalls.add((offset: offset, maxBytes: maxBytes));
    var from = offset < _evicted ? _evicted : offset;
    var index = from - _evicted;
    if (index > _bytes.length) {
      index = _bytes.length;
      from = totalBytes;
    }
    while (index < _bytes.length && (_bytes[index] & 0xC0) == 0x80) {
      index++;
      from++;
    }
    final end = index + maxBytes < _bytes.length
        ? index + maxBytes
        : _bytes.length;
    // Правый край — по границе символа: неполная последовательность на конце
    // среза (или буфера) в текст не входит.
    var cut = end;
    var lead = end - 1;
    while (lead >= index && (_bytes[lead] & 0xC0) == 0x80) {
      lead--;
    }
    if (lead >= index) {
      final b = _bytes[lead];
      final need = b >= 0xF0
          ? 4
          : b >= 0xE0
          ? 3
          : b >= 0xC0
          ? 2
          : 1;
      if (lead + need > end) {
        cut = lead;
      }
    }
    final chunk = _bytes.sublist(index, cut);
    return (
      from: from,
      to: from + chunk.length,
      text: utf8.decode(chunk, allowMalformed: true),
      total: totalBytes,
    );
  }

  @override
  bool get truncated => _evicted > 0;

  @override
  TerminalProcessState get state => _state;

  @override
  Stream<void> get changes => _changes.stream;

  @override
  Future<TerminalProcessState> waitForExit() => _exit.future;

  @override
  Future<void> kill() async {
    killCalls++;
  }

  void append(String text) => appendBytes(utf8.encode(text));

  /// Сырые байты: тест режет символ UTF-8 между вызовами.
  void appendBytes(List<int> bytes) {
    _bytes.addAll(bytes);
    final limit = byteLimit;
    if (limit != null && _bytes.length > limit) {
      var drop = _bytes.length - limit;
      while (drop < _bytes.length && (_bytes[drop] & 0xC0) == 0x80) {
        drop++;
      }
      _bytes.removeRange(0, drop);
      _evicted += drop;
    }
    if (!_changes.isClosed) {
      _changes.add(null);
    }
  }

  void exit({int? exitCode, String? signal}) {
    _state = TerminalProcessState.exited(exitCode: exitCode, signal: signal);
    if (!_exit.isCompleted) {
      _exit.complete(_state);
    }
    if (!_changes.isClosed) {
      _changes.add(null);
      unawaited(_changes.close());
    }
  }
}

/// Ручные «часы теста» окна объединения потока терминала (D4): таймер не
/// идёт сам, тест вызывает [fireDue]. Заменяет реальное время, поэтому тесты
/// не используют `Future.delayed` для 50 мс.
final class ManualTimers {
  /// Интервалы всех созданных таймеров: окно потока обязано быть 50 мс.
  final requested = <Duration>[];
  final _pending = <_ManualTimer>[];

  /// Сколько таймеров ждёт срабатывания.
  int get pendingCount => _pending.where((t) => t.isActive).length;

  Timer create(Duration interval, void Function() callback) {
    requested.add(interval);
    final timer = _ManualTimer(callback);
    _pending.add(timer);
    return timer;
  }

  /// Срабатывает каждый ждущий таймер ровно один раз; возвращает, сработал ли
  /// хоть один. Таймеры, созданные при срабатывании, ждут следующего вызова.
  bool fireDue() {
    final due = _pending.where((t) => t.isActive).toList();
    _pending.removeWhere((t) => due.contains(t) || !t.isActive);
    for (final timer in due) {
      timer.fire();
    }
    return due.isNotEmpty;
  }

  /// Прокачивает события и срабатывает таймеры, пока есть что срабатывать.
  Future<void> settle() async {
    await pump();
    for (var i = 0; i < 100 && fireDue(); i++) {
      await pump();
    }
  }
}

final class _ManualTimer implements Timer {
  _ManualTimer(this._callback);

  final void Function() _callback;
  var _active = true;

  void fire() {
    if (_active) {
      _active = false;
      _callback();
    }
  }

  @override
  void cancel() => _active = false;

  @override
  bool get isActive => _active;

  @override
  int get tick => 0;
}

/// Runner, выдающий заготовленные процессы по очереди.
final class QueueTerminalRunner implements TerminalProcessRunner {
  QueueTerminalRunner(this.handles);

  final List<TerminalProcessHandle> handles;
  var _next = 0;

  @override
  Future<TerminalProcessHandle> start({
    required String command,
    required List<String> args,
    required Map<String, String> env,
    required String cwd,
    int? outputByteLimit,
  }) async => handles[_next++];
}

/// Запись журнала: событие, уровень и слитый контекст (включая корреляцию).
final class LogRecord {
  const LogRecord(this.level, this.event, this.context);

  final String level;
  final String? event;
  final Map<String, Object?> context;
}

/// Журнал в памяти; корреляция попадает в контекст под именами
/// `session_id`, `tool_call_id`, `request_id`, `connection_generation` (как в
/// `observability.md`).
final class RecordingLogger implements Logger {
  RecordingLogger([List<LogRecord>? sink, Map<String, Object?>? context])
    : records = sink ?? <LogRecord>[],
      _context = context ?? const {};

  final List<LogRecord> records;
  final Map<String, Object?> _context;

  @override
  Logger bind(Map<String, Object?> context) =>
      RecordingLogger(records, {..._context, ...context});

  @override
  Logger withCorrelation({
    String? sessionId,
    String? requestId,
    int? connectionGeneration,
    String? toolCallId,
    String? messageId,
    String? operationId,
  }) => RecordingLogger(records, {
    ..._context,
    'session_id': ?sessionId,
    'request_id': ?requestId,
    'connection_generation': ?connectionGeneration,
    'tool_call_id': ?toolCallId,
    'message_id': ?messageId,
  });

  void _add(String level, String? event, Map<String, Object?>? context) =>
      records.add(LogRecord(level, event, {..._context, ...?context}));

  @override
  void trace(String? event, {Map<String, Object?>? context}) =>
      _add('trace', event, context);

  @override
  void debug(String? event, {Map<String, Object?>? context}) =>
      _add('debug', event, context);

  @override
  void info(String? event, {Map<String, Object?>? context}) =>
      _add('info', event, context);

  @override
  void warning(String? event, {Map<String, Object?>? context}) =>
      _add('warning', event, context);

  @override
  void error(String? event, {Map<String, Object?>? context}) =>
      _add('error', event, context);

  @override
  void critical(String? event, {Map<String, Object?>? context}) =>
      _add('critical', event, context);
}

JsonRpcNotification sessionUpdateFrame(SessionUpdate update) =>
    JsonRpcMessage.notification(
          method: sessionUpdateMethod,
          params: SessionNotification(
            sessionId: harnessSession,
            update: update,
          ).toJson(),
        )
        as JsonRpcNotification;

/// Клиент с сессией `session-1` (cwd `/workspace`), журналом и подпиской на
/// публикации сессии.
final class TerminalHarness {
  TerminalHarness._(this.fake, this.app, this.log, this.published);

  final FakeAcpTransport fake;
  final AcpClientApplication app;
  final RecordingLogger log;

  /// Все публикации `AcpSession` сессии в порядке прихода.
  final List<AcpSession> published;

  Completer<void>? _turnDone;
  JsonRpcId? _promptId;

  /// [interval] — окно склейки (`terminalOutputInterval`, D5); по умолчанию
  /// нулевое: склейка видна только в пределах одного синхронного шага теста.
  static Future<TerminalHarness> start({
    TerminalProcessRunner? runner,
    Duration interval = Duration.zero,
    AgentCapabilities? agentCapabilities,
    Timer Function(Duration interval, void Function() callback)?
    terminalStreamTimer,
  }) async {
    final fake = FakeAcpTransport();
    if (agentCapabilities != null) {
      fake.initializeAgentCapabilities = agentCapabilities;
    }
    final log = RecordingLogger();
    // Транспорт-заглушка заменяется `connect(fake)`: `connect` на транспорте,
    // уже привязанном к приложению, закрыл бы его.
    final app = AcpClientApplication(
      transport: FakeAcpTransport(),
      terminalProcessRunner: runner ?? FakeTerminalProcessRunner(),
      terminalOutputInterval: interval,
      terminalStreamTimer: terminalStreamTimer,
      logger: log,
    );
    // Без `connect()` автомат остаётся в `disconnected`, и разрыв соединения
    // не переходит ни в какое состояние (процессы не завершаются).
    await app.connect(fake);
    fake.drainSentMessages();
    final created = app.createSession(
      const CreateSessionCommand(cwd: '/workspace'),
    );
    await pump();
    final request = fake.sentMessages.single as JsonRpcRequest;
    fake.emitInbound(
      JsonRpcMessage.response(
        id: request.id,
        result: const NewSessionResponse(sessionId: harnessSession).toJson(),
      ),
    );
    await created;
    fake.drainSentMessages();
    final published = <AcpSession>[];
    app.sessionChanges.listen((s) {
      if (s.id == harnessSession) {
        published.add(s);
      }
    });
    return TerminalHarness._(fake, app, log, published);
  }

  AcpSession get session => app.sessionById(harnessSession)!;

  Iterable<LogRecord> logs(String event) =>
      log.records.where((r) => r.event == event);

  /// Начинает ход (ответ на `session/prompt` не приходит до [finishTurn]):
  /// живые кадры `tool_call` применяются только к активному ходу.
  Future<void> startTurn() async {
    final done = _turnDone = Completer<void>();
    unawaited(
      app
          .sendPrompt(
            const SendPromptCommand(
              sessionId: harnessSession,
              prompt: [ContentBlock.text(text: 'go')],
            ),
          )
          .then((_) => done.complete(), onError: (_) => done.complete()),
    );
    await pump();
    _promptId = (fake.sentMessages.last as JsonRpcRequest).id;
  }

  Future<void> finishTurn() async {
    fake.emitInbound(
      JsonRpcMessage.response(
        id: _promptId!,
        result: const PromptResponse(stopReason: StopReason.endTurn).toJson(),
      ),
    );
    await _turnDone!.future;
  }

  /// Агент шлёт `terminal/create` с id запроса [requestId]: терминал получает
  /// id `term-<requestId>`.
  ///
  /// [stream] — `_meta.codelab.terminalEvents.stream` запроса (change
  /// `stream-background-job-output`, D4): агент просит поток для терминала.
  Future<void> createTerminal(
    int requestId, {
    int? outputByteLimit,
    String? stream,
  }) async {
    fake.emitInbound(
      JsonRpcMessage.request(
        id: JsonRpcId.integer(requestId),
        method: terminalCreateMethod,
        params: CreateTerminalRequest(
          sessionId: harnessSession,
          command: 'cmd',
          outputByteLimit: outputByteLimit,
          meta: stream == null
              ? null
              : {
                  'codelab': {
                    'terminalEvents': {'stream': stream},
                  },
                },
        ).toJson(),
      ),
    );
    await pump();
  }

  /// `terminal/output|kill|release|wait_for_exit` для [terminalId].
  Future<void> terminalRequest(
    int requestId,
    String method,
    String terminalId,
  ) async {
    fake.emitInbound(
      JsonRpcMessage.request(
        id: JsonRpcId.integer(requestId),
        method: method,
        params: {'sessionId': harnessSession.value, 'terminalId': terminalId},
      ),
    );
    await pump();
  }

  /// Живой кадр: вызов [toolCallId] со встроенным терминалом [terminalId].
  Future<void> embed(
    String toolCallId,
    String terminalId, {
    bool asUpdate = false,
  }) async {
    final blocks = [ToolCallContent.terminal(terminalId: terminalId)];
    fake.emitInbound(
      sessionUpdateFrame(
        asUpdate
            ? SessionUpdate.toolCallUpdate(
                toolCallUpdate: ToolCallUpdate(
                  toolCallId: ToolCallId(toolCallId),
                  content: blocks,
                ),
              )
            : SessionUpdate.toolCall(
                toolCall: ToolCall(
                  toolCallId: ToolCallId(toolCallId),
                  title: 'exec',
                  kind: ToolKind.execute,
                  status: ToolCallStatus.inProgress,
                  content: blocks,
                ),
              ),
      ),
    );
    await pump();
  }

  JsonRpcResponse? responseTo(int requestId) => fake.sentMessages
      .whereType<JsonRpcResponse>()
      .where((r) => r.id == JsonRpcId.integer(requestId))
      .firstOrNull;

  /// `session/load` с реплеем [replay], ответ приходит после реплея.
  Future<void> loadSession(List<SessionUpdate> replay) async {
    final loading = app.loadSession(
      const LoadSessionCommand(sessionId: harnessSession, cwd: '/workspace'),
    );
    await pump();
    final request = fake.sentMessages.whereType<JsonRpcRequest>().lastWhere(
      (r) => r.method == sessionLoadMethod,
    );
    replay.map(sessionUpdateFrame).forEach(fake.emitInbound);
    fake.emitInbound(
      JsonRpcMessage.response(
        id: request.id,
        result: const LoadSessionResponse().toJson(),
      ),
    );
    await loading;
    await pump();
  }

  Future<void> dispose() => app.dispose();
}
