import 'dart:async';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart' as acp;
import 'package:codelab_agent_core/codelab_agent_core.dart';

import '../terminal_events.dart';
import 'outbound_queue.dart';
import 'pending_requests.dart';

// Идентификатор от клиента может содержать команду или секрет. Метка
// локальна для изолята и живёт только пока доступен объект терминала.
final _terminalLabels = Expando<String>();
var _nextTerminalLabel = 0;

String terminalLogId(acp.TerminalId terminal) =>
    _terminalLabels[terminal] ??= 'terminal-${++_nextTerminalLabel}';

/// Запросы агента к клиенту одного соединения (§13.9).
///
/// Почему отдельный объект: `AcpClientExecutionEnv` и `AcpPermissionGate`
/// одинаково ставят запрос в очередь, ждут ответ по id и прекращают
/// ожидание по таймауту или отмене; это поведение соединения, а не env или
/// gate.
///
/// Для чего: [request] отправляет запрос через [OutboundQueue] и ждёт ответ
/// в [PendingRequests]. Отказ — исключение [ClientCallFailure]: ошибка
/// JSON-RPC клиента, таймаут, отмена или разрыв соединения.
///
/// Как использовать: соединение создаёт один экземпляр на транспорт;
/// вызывающий код ловит [ClientCallFailure] и переводит её в свой результат
/// (`FileError`, `ExecError`, решение разрешения).
final class ClientRequests {
  ClientRequests({
    required OutboundQueue outbound,
    required PendingRequests pending,
    required Clock clock,
    required Logger logger,
  }) : _outbound = outbound,
       _pending = pending,
       _clock = clock,
       _logger = logger,
       streams = TerminalStreams(logger: logger) {
    // Потоки `terminalEvents` не переживают соединение (design.md change
    // `stream-background-job-output`, D4): новое соединение их не наследует.
    unawaited(_pending.closed.then((_) => streams.clear()));
  }

  final OutboundQueue _outbound;
  final PendingRequests _pending;
  final Clock _clock;
  final Logger _logger;

  /// Реестр потоков `terminalEvents` этого соединения (D4): `stream` →
  /// приёмник фоновой задачи; очищается при закрытии соединения.
  final TerminalStreams streams;

  /// Завершается, когда соединение этих запросов закрыто.
  ///
  /// Почему: терминал фоновой задачи принадлежит соединению, которое его
  /// создало (design.md change `add-background-jobs`, D15.1, D15.4); процесс
  /// задачи захватывает эти запросы при запуске и по сигналу сразу сообщает
  /// менеджеру `lost`, не дожидаясь очередного опроса. Как использовать:
  /// `requests.disconnected.then(...)`; сигнал один на соединение и не
  /// переключается на запросы нового соединения после `reattach`.
  Future<void> get disconnected => _pending.closed;

  /// Соединение уже закрыто: запросы по нему не отправляются (кадра нет).
  bool get isDisconnected => _pending.isClosed;

  /// Отправляет запрос [method] с id `<prefix>-<n>` и возвращает `result`
  /// ответа как JSON. [timeout] — `null` без собственного таймаута;
  /// [cancel] прекращает ожидание. Уже отменённый [cancel] — исключение без
  /// отправки кадра.
  Future<Object?> request<P extends Object>(
    acp.AcpMethodDefinition<P, Object> method,
    P params, {
    required String prefix,
    Duration? timeout,
    CancelToken? cancel,
  }) => _send(method, params, prefix: prefix, timeout: timeout, cancel: cancel);

  /// Отправляет `terminal/create` и возвращает `result` ответа как JSON.
  ///
  /// Почему не [request]: ожидание может прекратиться по [timeout] или
  /// [cancel], а клиент всё равно создаст терминал и ответит позже. Отозвать
  /// запрос в ACP нечем, а освободить терминал агент обязан
  /// (`10-Terminal.md`; ACP-9, ENV-7).
  ///
  /// Для чего: единственный путь `terminal/create` пакета — для `exec` и для
  /// фоновой команды. Поздний `terminalId` сразу освобождается
  /// `terminal/release` по этому же соединению со сроком [releaseTimeout];
  /// `terminal/kill` не нужен, release сам завершает команду (design.md change
  /// `handle-late-terminal-create`, D1–D3).
  ///
  /// Как использовать: ошибки — те же [ClientCallFailure], что у [request];
  /// разбор ответа, пришедшего вовремя, и его `terminal/release` — забота
  /// вызывающего.
  Future<Object?> createTerminal(
    acp.CreateTerminalRequest params, {
    required Duration timeout,
    required Duration releaseTimeout,
    CancelToken? cancel,
  }) {
    // Обработчики держат только id сессии: в самом запросе команда и `env` с
    // секретами, хранить их до позднего ответа незачем (D2).
    final sessionId = params.sessionId;
    return _send(
      acp.acpTerminalCreate,
      params,
      prefix: 'term',
      timeout: timeout,
      cancel: cancel,
      late: (
        onLate: (response) =>
            _onLateCreate(sessionId, response, releaseTimeout),
        onEvicted: (id) =>
            _logLateCreate(LogLevel.warning, sessionId, id, 'evicted'),
      ),
    );
  }

  /// Поздний ответ на брошенный `terminal/create` (D3, D9). Вызывается из
  /// цикла чтения: не бросает и сеть не ждёт.
  void _onLateCreate(
    acp.SessionId sessionId,
    acp.JsonRpcResponse response,
    Duration releaseTimeout,
  ) {
    final id = response.id;
    if (response.error case final error?) {
      _logLateCreate(
        LogLevel.info,
        sessionId,
        id,
        'rejected',
        extra: {'code': error.code},
      );
      return;
    }
    final acp.TerminalId terminal;
    try {
      // Терпимо к незнакомым полям, как и вовремя пришедший ответ: иначе
      // лишний `pid` оставил бы процесс без владельца.
      final created =
          acp.decodeAcpResult(acp.terminalCreateMethod, response.result)
              as acp.CreateTerminalResponse;
      terminal = created.terminalId;
    } on acp.JsonRpcProtocolException {
      _logLateCreate(LogLevel.warning, sessionId, id, 'malformed');
      return;
    }
    _logLateCreate(
      LogLevel.warning,
      sessionId,
      id,
      'release',
      extra: {'terminal_id': terminalLogId(terminal)},
    );
    unawaited(_releaseLate(sessionId, terminal, releaseTimeout));
  }

  /// Освобождает поздний терминал. Сбой пишется в лог и дальше не идёт: ждать
  /// результата некому (D3).
  Future<void> _releaseLate(
    acp.SessionId sessionId,
    acp.TerminalId terminal,
    Duration timeout,
  ) async {
    try {
      await request(
        acp.acpTerminalRelease,
        acp.ReleaseTerminalRequest(sessionId: sessionId, terminalId: terminal),
        prefix: 'term',
        timeout: timeout,
      );
    } on ClientCallFailure catch (failure) {
      _logger.log(
        LogLevel.warning,
        'acp.terminal.release_failed',
        fields: {
          'session_id': sessionId.value,
          'terminal_id': terminalLogId(terminal),
          'reason': failure.logReason,
        },
      );
    }
  }

  void _logLateCreate(
    LogLevel level,
    acp.SessionId sessionId,
    acp.JsonRpcId id,
    String outcome, {
    Map<String, Object?> extra = const {},
  }) => _logger.log(
    level,
    'acp.terminal.late_create',
    fields: {
      'session_id': sessionId.value,
      'request_id': id.toJsonValue(),
      ...extra,
      'outcome': outcome,
    },
  );

  /// Общая отправка [request] и [createTerminal]. С [late] ожидание по
  /// таймауту и отмене прекращает `PendingRequests.abandon`, без него — `fail`.
  Future<Object?> _send<P extends Object>(
    acp.AcpMethodDefinition<P, Object> method,
    P params, {
    required String prefix,
    Duration? timeout,
    CancelToken? cancel,
    ({
      void Function(acp.JsonRpcResponse response) onLate,
      void Function(acp.JsonRpcId id) onEvicted,
    })?
    late,
  }) async {
    if (cancel != null && cancel.isCancelled) {
      throw const ClientCallCancelled();
    }
    if (_pending.isClosed) {
      throw const ClientDisconnected();
    }
    final id = _pending.nextId(prefix);
    final answer = _pending.expect(id);
    unawaited(
      _outbound.enqueue(
        acp.encodeAcpRequest(id: id, method: method.method, params: params),
      ),
    );
    void stopWaiting(ClientCallFailure failure) => late == null
        ? _pending.fail(id, failure)
        : _pending.abandon(
            id,
            failure,
            onLate: late.onLate,
            onEvicted: () => late.onEvicted(id),
          );
    final timer = timeout == null
        ? null
        : _clock.timer(
            timeout,
            () => stopWaiting(ClientTimedOut(method.method, timeout)),
          );
    // Ожидание прекращается; без [late] поздний ответ клиента станет
    // «неизвестным id» (PERM-4: решение принимается один раз).
    if (cancel != null) {
      unawaited(
        cancel.onCancel.then((_) => stopWaiting(const ClientCallCancelled())),
      );
    }
    try {
      final response = await answer;
      if (response.error case final error?) {
        throw ClientRejected(error);
      }
      return response.result;
    } finally {
      timer?.cancel();
    }
  }
}

/// Сессия, от имени которой env и gate обращаются к клиенту.
///
/// Почему изменяемый: env и gate создаются до сессии — их передают в
/// `SessionSpec`, а id сессии появляется в ответе `createSession`; после
/// переподключения (§13.5, шаг 3b) запросы идут через новое соединение.
///
/// Как использовать: соединение создаёт связь в `session/new` с
/// [requests] и [capabilities] своего `initialize`, а [sessionId] ставит
/// сразу после создания сессии — до первого хода.
final class ClientLink {
  ClientLink({required this.requests, required this.capabilities});

  ClientRequests requests;
  acp.ClientCapabilities capabilities;
  late String sessionId;
}

/// Почему запрос агента не получил результата (§13.9).
sealed class ClientCallFailure implements Exception {
  const ClientCallFailure();

  /// Только код отказа, поскольку сообщение клиента может содержать секрет.
  String get logReason => switch (this) {
    ClientRejected(:final error) => 'client error ${error.code}',
    ClientTimedOut() ||
    ClientCallCancelled() ||
    ClientDisconnected() => toString(),
  };

  /// Причина для текста ошибки: у отказа клиента — его сообщение, у
  /// остальных — текст исключения.
  String get reason => switch (this) {
    ClientRejected(:final error) => error.message,
    _ => toString(),
  };
}

/// Клиент ответил ошибкой JSON-RPC.
final class ClientRejected extends ClientCallFailure {
  const ClientRejected(this.error);

  final acp.JsonRpcError error;

  @override
  String toString() => 'ClientRejected(${error.code}: ${error.message})';
}

/// Ответа нет дольше таймаута §13.9.
final class ClientTimedOut extends ClientCallFailure {
  const ClientTimedOut(this.method, this.after);

  final String method;
  final Duration after;

  @override
  String toString() =>
      'client did not answer $method in ${after.inSeconds} s (timed out)';
}

/// Ход отменён: ожидание прекращено, запрос клиенту не отзывается.
final class ClientCallCancelled extends ClientCallFailure {
  const ClientCallCancelled();

  @override
  String toString() => 'aborted';
}

/// Соединение закрыто до ответа.
final class ClientDisconnected extends ClientCallFailure {
  const ClientDisconnected();

  @override
  String toString() => 'client connection lost';
}
