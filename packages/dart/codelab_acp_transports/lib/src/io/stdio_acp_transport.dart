import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_process/codelab_process.dart';
import 'package:meta/meta.dart';

import '../acp_transport.dart';
import '../transport_configs.dart';

/// Stdio-транспорт ACP: запускает процесс агента и говорит с ним по JSON-RPC.
///
/// Почему закрытие завершает дерево: у агента бывают потомки (MCP-серверы,
/// оболочки инструментов), и сигнал одному корню их не останавливает, а после
/// выхода корня они уходят к init. `16-Transports.md` велит «terminate
/// subprocess», а подпроцессом считается агент вместе с потомками (design.md
/// change `add-client-process-tree-termination`, D3).
///
/// Для чего: единственный владелец процесса агента на стороне клиента.
///
/// Почему отправка идёт через очередь: `IOSink` процесса во время `flush`
/// занят, и вторая запись бросает «StreamSink is bound to a stream» —
/// сообщение терялось (change `serialize-client-sends-and-permission-answers`,
/// D1).
///
/// Как использовать: `start()`, обмен `send`/`inbound`, затем `close()`.
/// [onTreeTerminated] — необязательный итог завершения для журнала
/// composition root.
final class StdioAcpTransport implements AcpTransport {
  /// [onTreeTerminated] (D8): вызывается из `close`, если сигналы получили
  /// агент или его потомки либо снимок потомков не получен
  /// (`snapshot: failed`). Обратный вызов, а не `AcpTransportEvent`: подписку
  /// на события снимают до `close` (D4 change
  /// `add-client-process-shutdown-on-exit`), и диагностика не дошла бы до
  /// журнала. Исключение из него ловится и закрытию не мешает. В итоге нет
  /// pid и команд, поэтому его можно писать в журнал как есть.
  ///
  /// [processTree] — шов тестов (D1): подмена чтения таблицы процессов.
  StdioAcpTransport(
    this.config, {
    this.onTreeTerminated,
    @visibleForTesting ProcessTree processTree = const ProcessTree(),
  }) : _processTree = processTree;

  final StdioAcpTransportConfig config;

  /// Итог завершения дерева агента для журнала (D8); `null` — молча.
  final void Function(ProcessTreeTermination termination)? onTreeTerminated;

  final ProcessTree _processTree;

  final _inboundController = StreamController<JsonRpcMessage>.broadcast(
    sync: true,
  );
  final _eventController = StreamController<AcpTransportEvent>.broadcast(
    sync: true,
  );
  final _subscriptions = <StreamSubscription<void>>[];

  Process? _process;
  Future<int>? _exitCode;
  AcpTransportState _state = AcpTransportState.idle;
  var _isClosed = false;

  /// Корень уже вышел: снимок потомков у вышедшего корня бессмыслен (связь
  /// «родитель → потомок» исчезла), а `ps` дал бы ложный `failed` (D3).
  var _rootExited = false;

  /// Запуск процесса в полёте: `close` дожидается его, чтобы не оставить
  /// процесс без владельца (D13).
  Future<void>? _startFuture;

  /// Мемоизированное закрытие: повторный `close` возвращает его же (D13).
  Future<void>? _closing;

  /// Монотонные часы транспорта: дедлайны не зависят от сдвигов системных
  /// часов (NTP, смена времени), в отличие от `DateTime.now()` (D13).
  final Stopwatch _clock = Stopwatch()..start();

  /// Дедлайн ожидания выхода по EOF как отсчёт `Duration` на `_clock`;
  /// только сокращается (D13).
  late Duration _eofDeadline;

  /// `SIGTERM` уже послан: дедлайн EOF больше не сокращается (D13).
  var _termSent = false;

  /// Будится при сокращении `_eofDeadline`, чтобы ожидание пересчитало срок.
  Completer<void>? _deadlineChanged;

  /// Сообщения, запись которых ещё не началась, в порядке вызовов [send].
  final _queue = Queue<_QueuedSend>();

  /// Пишущееся сообщение; `null` — цикл [_writeQueued] не идёт.
  _QueuedSend? _writing;

  /// Конец цикла записи; ошибкой не завершается.
  Future<void> _written = Future.value();

  /// Ошибка записи в stdin: канал после неё не восстанавливается, а Dart
  /// молча отбрасывает следующие записи, сообщая об успехе (D2).
  AcpTransportException? _stdinFailure;

  @override
  Stream<JsonRpcMessage> get inbound => _inboundController.stream;

  @override
  Stream<AcpTransportEvent> get events => _eventController.stream;

  @override
  AcpTransportState get state => _state;

  /// Запускает процесс агента и подключает его stdio.
  ///
  /// Почему аргументы убираются из ошибки: `ProcessException.toString()`
  /// включает аргументы команды, а они попадают в журналы, баннеры и вывод
  /// клиентов (design.md change `redact-cli-stdio-profile-args`, D8).
  ///
  /// Для чего: единственное место, закрывающее утечку для всех потребителей.
  ///
  /// Как использовать: вызывать один раз; при ошибке запуска бросается
  /// `ProcessException` без `arguments` (тип, `message`, `errorCode`,
  /// `executable` сохранены), та же копия лежит в `cause` события
  /// `AcpTransportFailure` с кодом `startFailed`. Прочие ошибки — как раньше.
  ///
  /// `close()` во время запуска: `Future` запуска сохраняется, `close`
  /// дожидается `Process.start` и закрывает запущенный процесс обычной
  /// эскалацией; `start` при этом бросает `AcpTransportException` с кодом
  /// `closed`, подписок и событий `connected` не создаётся (design.md change
  /// `add-client-process-shutdown-on-exit`, D13).
  @override
  Future<void> start() {
    _ensureNotClosed();

    if (_state == AcpTransportState.connected ||
        _state == AcpTransportState.connecting) {
      return Future.value();
    }

    return _startFuture = _start();
  }

  Future<void> _start() async {
    _setState(AcpTransportState.connecting);

    try {
      final process = await Process.start(
        config.command,
        config.args,
        workingDirectory: config.cwd,
        environment: config.env.isEmpty ? null : config.env,
      );
      _process = process;
      _exitCode = process.exitCode;
      unawaited(
        process.exitCode.then(
          (_) => _rootExited = true,
          onError: (Object _) {},
        ),
      );
      if (_isClosed) {
        // D13: `close` начался во время `Process.start`. Процесс сохранён
        // для эскалации `close` (EOF -> SIGTERM -> SIGKILL); подписок и
        // событий нет, контроллеры уже закрываются.
        throw AcpTransportException(
          code: AcpTransportErrorCode.closed,
          message: 'Stdio ACP transport was closed while starting.',
        );
      }
      _listenToProcess(process);
      _setState(AcpTransportState.connected);
    } on Object catch (error, stackTrace) {
      // D8 (change `redact-cli-stdio-profile-args`): `ProcessException`
      // печатает `Command: <exe> <args>`, а аргументы агента могут быть
      // ключами. Копия без аргументов сохраняет тип, `message`, `errorCode` и
      // `executable`, поэтому `on ProcessException` и классификация ENOENT у
      // потребителей работают как раньше. Исходный стек сохраняем.
      final sanitized = error is ProcessException
          ? ProcessException(
              error.executable,
              const [],
              error.message,
              error.errorCode,
            )
          : error;
      _fail(
        AcpTransportException(
          code: AcpTransportErrorCode.startFailed,
          message: 'Failed to start stdio ACP agent.',
          cause: sanitized,
          stackTrace: stackTrace,
        ),
      );
      Error.throwWithStackTrace(sanitized, stackTrace);
    }
  }

  /// Ставит [message] в очередь записи и ждёт, пока оно уйдёт в stdin агента.
  ///
  /// Почему цикл, а не цепочка `Future`: агент может не читать stdin, и тогда
  /// запись не заканчивается; ждущие отправки нужно завершить раньше неё (D1).
  ///
  /// Для чего: сообщения доходят целыми строками в порядке вызовов. Успех
  /// означает «передано в канал», а не «прочитано агентом».
  ///
  /// Как использовать: ждать предыдущей отправки не нужно. Ошибки —
  /// `AcpTransportException`: `sendFailed` — нет соединения, сообщение не
  /// кодируется, сбой транспорта или stdin; `closed` — транспорт закрыт.
  /// Предела длины очереди нет: отброшенный ответ оставил бы агента ждать
  /// (D4).
  @override
  Future<void> send(JsonRpcMessage message) async {
    _ensureConnected();
    if (_stdinFailure case final failure?) {
      throw failure;
    }

    final String line;
    try {
      line = encodeJsonRpcMessage(message);
    } on Object catch (error, stackTrace) {
      throw _sendFailure(error, stackTrace);
    }
    final send = _QueuedSend(line);
    _queue.add(send);
    if (_writing == null) {
      _written = _writeQueued(_process!.stdin);
    }
    return send.done;
  }

  /// Пишет очередь по одному сообщению; первое — синхронно, в вызове [send].
  ///
  /// Состояние транспорта не проверяет: [_fail] и [close] сами синхронно
  /// очищают очередь (D2).
  Future<void> _writeQueued(IOSink stdin) async {
    while (_queue.isNotEmpty) {
      final send = _writing = _queue.removeFirst();
      try {
        stdin.writeln(send.line);
        await stdin.flush();
        send.complete();
      } on Object catch (error, stackTrace) {
        final failure = _stdinFailure = _sendFailure(error, stackTrace);
        send.fail(failure);
        _rejectQueued(failure);
      }
    }
    _writing = null;
  }

  AcpTransportException _sendFailure(Object error, StackTrace stackTrace) =>
      AcpTransportException(
        code: AcpTransportErrorCode.sendFailed,
        message: 'Failed to send ACP message over stdio.',
        cause: error,
        stackTrace: stackTrace,
      );

  /// Завершает ошибкой отправки, запись которых ещё не началась.
  void _rejectQueued(AcpTransportException error) {
    while (_queue.isNotEmpty) {
      _queue.removeFirst().fail(error);
    }
  }

  /// Закрывает транспорт: EOF на stdin, затем ограниченная эскалация сигналов.
  ///
  /// Почему ограничено: раньше после `SIGTERM` шло `await exitCode` без
  /// предела, и агент, игнорирующий `SIGTERM`, держал `close()` вечно, а вместе
  /// с ним выход клиента и Reconnect (design.md change
  /// `add-client-process-shutdown-on-exit`, D3).
  ///
  /// Почему мемоизирован и срок только сокращается: Reconnect закрывает
  /// транспорт с пределом по умолчанию, и в этот момент выход приложения
  /// вызывает `close` с коротким пределом. Если бы повторный вызов возвращался
  /// сразу, выход считал бы транспорт закрытым, а `SIGTERM` ушёл бы позже
  /// остановки VM. Поэтому повторный вызов ждёт идущее закрытие, а более
  /// ранний дедлайн сокращает ожидание EOF. Более поздний не продлевает его, а
  /// фазу после `SIGTERM` не сокращает ничто, иначе агент лишился бы обработчика
  /// `SIGTERM` (D13).
  ///
  /// Для чего: ACP описывает завершение stdio-агента как «Close stdin,
  /// terminate subprocess» (`16-Transports.md`) и не задаёт сроков; сроки
  /// выбраны здесь. Подпроцесс — агент вместе с потомками (change
  /// `add-client-process-tree-termination`, D3).
  ///
  /// Почему очередь не дописывается: `close` вызывают при замене соединения и
  /// выходе, когда одобрения уже сняты, и дописанный `selected` разрешил бы
  /// действие, которое клиент показывает отменённым (change
  /// `serialize-client-sends-and-permission-answers`, D3).
  ///
  /// Как использовать: порядок — отклонить ещё не начатые отправки, дождаться
  /// идущего `start`, снять потомков агента, пока он жив (не дольше 500 мс и
  /// не дольше остатка срока EOF), дождаться начатой записи (в том же сроке),
  /// закрыть stdin, ждать выхода до `timeout` (по умолчанию 5 с, время снимка
  /// входит в него). Не вышел — `SIGTERM` агенту и потомкам, через 2 с
  /// `SIGKILL` выжившим. Вышел по EOF, а потомки живы — им то же самое, самому
  /// агенту сигналов нет. Итого не позже `timeout` + 2,5 с (2 с до `SIGKILL`
  /// плюс бюджет чтений таблицы 500 мс вне срока, D4; снимок входит в
  /// `timeout`) и отписка потоков. Повторный вызов
  /// возвращает тот же `Future`, сигналов и снимков не делает.
  @override
  Future<void> close({Duration? timeout}) {
    final deadline = _clock.elapsed + (timeout ?? const Duration(seconds: 5));
    final closing = _closing;
    if (closing != null) {
      if (!_termSent && deadline < _eofDeadline) {
        _eofDeadline = deadline;
        final changed = _deadlineChanged;
        _deadlineChanged = null;
        if (changed != null && !changed.isCompleted) {
          changed.complete();
        }
      }
      return closing;
    }

    _eofDeadline = deadline;
    return _closing = _close();
  }

  Future<void> _close() async {
    // Флаг ставится синхронно: `start` в полёте увидит закрытие.
    _isClosed = true;
    final closed = _closedError();
    _rejectQueued(closed);

    try {
      await _startFuture;
    } on Object {
      // Ошибку запуска получает вызвавший `start`.
    }

    // Состояние `closing` публикуется после запуска в полёте: до этого
    // момента контроллеры должны оставаться открытыми для `start` (D13).
    _setState(AcpTransportState.closing);

    final process = _process;
    final exitCode = _exitCode;

    // D3: связь «родитель → потомок» есть в таблице, только пока агент жив,
    // поэтому снимок берётся до закрытия stdin.
    final snapshot = process == null ? null : await _takeSnapshot(process);

    // Во время записи `stdin.close()` бросает, и агент остался бы без EOF.
    if (_writing case final writing? when exitCode != null) {
      await _beforeEofDeadline(Future.any([_written, exitCode]));
      writing.fail(closed);
    }

    try {
      await process?.stdin.close();
    } on Object {
      // Процесс мог уже завершиться: закрытие stdin тогда не нужно.
    }

    if (process != null && exitCode != null) {
      await _waitForProcessExit(process, exitCode, snapshot);
    }

    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    _subscriptions.clear();

    _process = null;
    _exitCode = null;

    _setState(AcpTransportState.closed);
    await _inboundController.close();
    await _eventController.close();
  }

  /// Минимальный остаток дедлайна EOF, при котором снимок ещё имеет смысл.
  ///
  /// Почему: `ps` на загруженной машине не укладывается в десятки миллисекунд,
  /// и снимок с таким сроком почти наверняка кончается `failed` — потомки
  /// остались бы сиротами. Без снимка `terminate` читает дерево сам в своём
  /// бюджете 500 мс (D4), и потомки получают сигналы (D3, D7).
  static const _minSnapshotLimit = Duration(milliseconds: 100);

  /// Снимок потомков агента до закрытия stdin (D3).
  ///
  /// Срок — `min(500 мс, остаток дедлайна EOF)`: время снимка входит в срок
  /// ожидания выхода и пределов не увеличивает. Возвращает `null`, если снимок
  /// не нужен или бесполезен: корень уже вышел, либо остаток дедлайна меньше
  /// [_minSnapshotLimit] (тогда `terminate` сам прочитает таблицу в бюджете
  /// D4). Корень передаётся handle-ом: вышедший корень `ProcessTree.snapshot`
  /// распознаёт сам и `ps` не вызывает (задача 3.2а, D7).
  Future<ProcessTreeSnapshot?> _takeSnapshot(Process process) async {
    if (_rootExited) {
      return null;
    }
    final remaining = _eofDeadline - _clock.elapsed;
    if (remaining < _minSnapshotLimit) {
      return null;
    }
    const maxLimit = Duration(milliseconds: 500);
    return _processTree.snapshot(
      process,
      limit: remaining < maxLimit ? remaining : maxLimit,
    );
  }

  void _listenToProcess(Process process) {
    unawaited(
      process.exitCode.then((exitCode) {
        _handleProcessExit(exitCode);
      }),
    );

    _subscriptions
      ..add(
        process.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .listen(
              _handleStdoutLine,
              onError: (Object error, StackTrace stackTrace) {
                _fail(
                  AcpTransportException(
                    code: AcpTransportErrorCode.receiveFailed,
                    message: 'Failed to read ACP stdout stream.',
                    cause: error,
                    stackTrace: stackTrace,
                  ),
                );
              },
            ),
      )
      ..add(
        process.stderr
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .listen(
              _handleStderrLine,
              onError: (Object error, StackTrace stackTrace) {
                _fail(
                  AcpTransportException(
                    code: AcpTransportErrorCode.receiveFailed,
                    message: 'Failed to read ACP stderr stream.',
                    cause: error,
                    stackTrace: stackTrace,
                  ),
                );
              },
            ),
      );
  }

  /// Срок ожидания выхода после `SIGTERM` до `SIGKILL`.
  ///
  /// Совпадает с `terminateTree` агента (`agent-core-architecture` §4.6);
  /// внутренняя константа, не параметр (D3).
  static const _termGracePeriod = Duration(seconds: 2);

  /// Ждёт [event] до `_eofDeadline`; `true` — событие успело.
  ///
  /// Повторный `close` может сократить дедлайн (D13): цикл пересчитывает
  /// остаток при каждом пробуждении.
  Future<bool> _beforeEofDeadline(Future<Object?> event) async {
    var happened = false;
    unawaited(event.then((_) => happened = true, onError: (Object _) {}));

    while (!happened) {
      final remaining = _eofDeadline - _clock.elapsed;
      if (remaining <= Duration.zero) {
        break;
      }
      final changed = _deadlineChanged = Completer<void>();
      final timer = Timer(remaining, () {
        if (!changed.isCompleted) changed.complete();
      });
      await Future.any<Object?>([event, changed.future]);
      timer.cancel();
    }
    return happened;
  }

  /// Ждёт выхода процесса с эскалацией `EOF` -> `SIGTERM` -> `SIGKILL` (D3).
  ///
  /// Ожидание EOF идёт до `_eofDeadline` ([_beforeEofDeadline]). `SIGKILL` не
  /// ждёт код выхода: ядро доставляет его безусловно, а неограниченное ожидание
  /// вернуло бы исходную проблему зависшего `close`.
  ///
  /// Не вышел к дедлайну — `ProcessTree.terminate` завершает агента и
  /// потомков из [snapshot] (общий срок 2 с, D2). Вышел по EOF — `terminate`
  /// со снимком завершает только пережившие его потомков; самому вышедшему
  /// агенту сигналов нет. `failed`-снимок передаётся как есть: `ps` повторно
  /// не вызывается, сигнал получает только агент (D5).
  Future<void> _waitForProcessExit(
    Process process,
    Future<int> exitCode,
    ProcessTreeSnapshot? snapshot,
  ) async {
    if (await _beforeEofDeadline(exitCode)) {
      // Потомков нет и снимок удался — вызывать нечего; сбой снимка
      // (`failed`) вызвать надо: потомки могли остаться без сигналов.
      final nothingToDo =
          snapshot == null ||
          (snapshot.status == ProcessTreeStatus.ok &&
              snapshot.descendants.isEmpty);
      if (!nothingToDo) {
        _report(
          await _processTree.terminate(
            process,
            snapshot: snapshot,
            grace: _termGracePeriod,
          ),
          rootSignaled: false,
        );
      }
      return;
    }

    // Агент не вышел по EOF: завершаем дерево. Флаг до первого сигнала:
    // повторный `close` больше не сокращает ожидание (D13).
    _termSent = true;
    _deadlineChanged = null;
    _report(
      await _processTree.terminate(
        process,
        snapshot: snapshot,
        grace: _termGracePeriod,
      ),
      rootSignaled: true,
    );
  }

  /// Передаёт итог [onTreeTerminated], если были сигналы или снимок не получен.
  ///
  /// Исключение обратного вызова глотается: журнал не должен ломать закрытие
  /// и оставлять процесс без владельца (D8).
  void _report(
    ProcessTreeTermination termination, {
    required bool rootSignaled,
  }) {
    final worthReporting =
        rootSignaled ||
        termination.descendants > 0 ||
        termination.killed > 0 ||
        termination.snapshot == ProcessTreeStatus.failed;
    if (!worthReporting) {
      return;
    }
    try {
      onTreeTerminated?.call(termination);
    } on Object {
      // Намеренно: см. doc-комментарий.
    }
  }

  void _handleProcessExit(int exitCode) {
    if (_isClosed || _state == AcpTransportState.failed) {
      return;
    }

    _fail(
      AcpTransportException(
        code: AcpTransportErrorCode.disconnected,
        message: 'Stdio ACP agent exited unexpectedly with code $exitCode.',
      ),
    );
  }

  void _handleStdoutLine(String line) {
    if (_isClosed || line.isEmpty) {
      return;
    }

    try {
      _inboundController.add(decodeJsonRpcMessage(line));
    } on JsonRpcProtocolException catch (error, stackTrace) {
      _fail(
        AcpTransportException(
          code: AcpTransportErrorCode.protocolViolation,
          message: 'Agent wrote invalid ACP JSON-RPC to stdout.',
          cause: error,
          stackTrace: stackTrace,
        ),
      );
    }
  }

  void _handleStderrLine(String line) {
    if (_isClosed || line.isEmpty) {
      return;
    }

    _eventController.add(
      AcpTransportEvent.diagnostic(
        message: line,
        severity: AcpTransportDiagnosticSeverity.info,
        source: 'stderr',
      ),
    );
  }

  void _ensureConnected() {
    _ensureNotClosed();

    if (_state != AcpTransportState.connected || _process == null) {
      throw AcpTransportException(
        code: AcpTransportErrorCode.sendFailed,
        message: 'Stdio ACP transport is not connected.',
      );
    }
  }

  void _ensureNotClosed() {
    if (_isClosed || _state == AcpTransportState.closed) {
      throw _closedError();
    }
  }

  AcpTransportException _closedError() => AcpTransportException(
    code: AcpTransportErrorCode.closed,
    message: 'Stdio ACP transport is closed.',
  );

  /// Объявляет сбой транспорта и завершает все отправки.
  ///
  /// Почему отправки после события: ядро клиента успевает снять одобрения и
  /// отметить потерю соединения до ошибок отправки и не отвечает в мёртвое
  /// соединение (D2 change `serialize-client-sends-and-permission-answers`).
  void _fail(AcpTransportException error) {
    if (_isClosed) {
      return;
    }

    // Забираются до событий: подписчик может сразу вызвать `close`, и тот
    // завершил бы очередь кодом `closed`, скрыв сбой.
    final unfinished = [?_writing, ..._queue];
    _queue.clear();
    _setState(AcpTransportState.failed);
    _eventController.add(AcpTransportEvent.failure(error));

    final sendFailure = _sendFailure(
      error,
      error.stackTrace ?? StackTrace.current,
    );
    for (final send in unfinished) {
      send.fail(sendFailure);
    }
  }

  void _setState(AcpTransportState state) {
    _state = state;
    _eventController.add(AcpTransportEvent.stateChanged(state));
  }
}

/// Отправка в очереди [StdioAcpTransport.send]: готовая строка и её исход.
///
/// Исход ставится один раз: запись может закончиться уже после того, как сбой
/// или `close` завершили отправку.
final class _QueuedSend {
  _QueuedSend(this.line);

  final String line;
  final _completer = Completer<void>();

  Future<void> get done => _completer.future;

  void complete() {
    if (!_completer.isCompleted) _completer.complete();
  }

  void fail(AcpTransportException error) {
    if (!_completer.isCompleted) _completer.completeError(error);
  }
}
