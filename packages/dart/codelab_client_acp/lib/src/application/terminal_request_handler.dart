import 'dart:async';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';

import '../domain/domain_models.dart';
import '../domain/fs_access.dart';
import '../domain/logger.dart';
import '../domain/terminal_access.dart';
import '../infrastructure/structured_log_logger.dart';
import 'acp_client_exceptions.dart';
import 'terminal_output_registry.dart';

/// Что [TerminalRequestHandler] берёт у ядра клиента.
///
/// Почему: поколение, эпоха потерь, раннер, сессии и отправка ответов общие с
/// остальным протоколом (`fs/*`, подключение), поэтому владеет ими
/// `AcpClientApplication`. Интерфейс, а не набор функций: значения читаются
/// заново после каждого `await`, а у отправки есть именованные параметры.
///
/// Для чего: явная граница между процессами терминалов и соединением;
/// обработчик не импортирует ядро, цикла импортов нет.
///
/// Как использовать: реализует ядро и передаёт в конструктор
/// [TerminalRequestHandler]. Геттеры возвращают текущее значение, а не снимок.
abstract interface class TerminalRequestHost {
  /// Поколение соединения: растёт при замене транспорта.
  int get generation;

  /// Счётчик потерь соединения: растёт и при обрыве без смены поколения.
  int get connectionLossEpoch;

  /// Соединение уже потеряно: запрос из очереди выполнять и отвечать некому.
  bool get isConnectionDead;

  /// Ядро клиента закрыто.
  bool get isDisposed;

  /// Раннер текущего соединения; `null` — терминалы не поддерживаются.
  TerminalProcessRunner? get runner;

  /// Расширение `terminalEvents` согласовано с агентом.
  bool get terminalEventsNegotiated;

  /// Рабочая папка сессии — граница для `cwd`; `null` — сессии нет.
  String? sessionCwd(SessionId sessionId);

  /// Отправляет ответ, если он ещё принадлежит живому соединению запроса.
  ///
  /// [lossEpoch] — эпоха на момент запроса. Обязательна: обрыв без
  /// переподключения не меняет [generation], и без неё ответ ушёл бы в мёртвый
  /// транспорт.
  Future<void> sendResponse(
    int generation,
    String method,
    JsonRpcResponse message, {
    required int lossEpoch,
  });

  /// Отправляет ошибку [error] по тем же правилам, что [sendResponse].
  Future<void> sendError(
    JsonRpcId id, {
    required String method,
    required AcpProtocolError error,
    required int generation,
    required int lossEpoch,
  });

  /// Пишет `event_ignored` о запросе или результате прежнего соединения.
  void logStaleEvent(
    String kind,
    int eventGeneration, {
    String? method,
    JsonRpcId? requestId,
    String? reason,
  });

  /// Добавляет запись диагностики клиента; маскирование делает ядро.
  void recordDiagnostic({
    required String message,
    required DiagnosticSeverity severity,
    String? source,
    Object? cause,
    Map<String, Object?> context,
  });
}

/// Процессы терминалов клиента и ответы на запросы агента `terminal/*`.
///
/// Почему: у процесса своя жизнь — старт может закончиться после обрыва
/// соединения, `kill` длится до ~2 с, а `dispose` обязан дождаться обоих
/// (changes `add-acp-terminal-client-support` и
/// `add-client-process-shutdown-on-exit`, D12, D15). Внутри
/// `AcpClientApplication` эти правила терялись среди остального протокола.
///
/// Для чего: единственный владелец реестра процессов, незавершённых стартов и
/// завершений. Показ и поток вывода ведёт [TerminalOutputRegistry], потому что
/// снимок переживает `terminal/release`. Здесь же проверяется, что `cwd` лежит
/// внутри рабочей папки сессии (`AGENTS.md` §10).
///
/// Как использовать: создаёт и держит `AcpClientApplication`. Методы `handle*`
/// вызываются на входящий запрос; ожидаемые ошибки уходят агенту ответом. При
/// потере соединения — [killOnConnectionLoss], при закрытии ядра —
/// [shutdown]. Класс внутренний, баррель пакета его не экспортирует.
final class TerminalRequestHandler {
  TerminalRequestHandler({
    required TerminalRequestHost host,
    required TerminalOutputRegistry outputs,
    required Logger logger,
  }) : _host = host,
       _outputs = outputs,
       _logger = logger;

  final TerminalRequestHost _host;
  final TerminalOutputRegistry _outputs;
  final Logger _logger;

  /// Процессы, запущенные через `terminal/create`: сессия-владелец →
  /// [TerminalId] → процесс (`add-acp-terminal-client-support/design.md`,
  /// Decision 3). Отсутствующий id не отличить от никогда не созданного и от
  /// освобождённого через `terminal/release`: во всех случаях —
  /// [UnknownTerminalFailure].
  final _terminals = <SessionId, Map<TerminalId, TerminalProcessHandle>>{};

  /// Незавершённые старты `terminal/create` (D12): [shutdown] ждёт их, чтобы
  /// процесс, запущенный в момент закрытия, был завершён, а не осиротел.
  final _pendingStarts = <Future<void>>{};

  /// Массовые завершения terminal-процессов, запущенные разрывом соединения
  /// (D4, D12): [shutdown] ждёт их так же, как старты. Иначе выход в течение
  /// 2 с после Reconnect или падения агента не дождался бы `SIGKILL` процессу,
  /// игнорирующему `SIGTERM`. Элемент убирает сам завершившийся `Future`.
  final _pendingKills = <Future<void>>{};

  /// Завершения, начатые потерей соединения и ещё не законченные.
  ///
  /// Для чего: отключение рабочего пространства ждёт их вместе с закрытием
  /// транспорта. Элементы не завершаются ошибкой: сбои изолирует
  /// [_killIsolated].
  Iterable<Future<void>> get pendingKills => _pendingKills;

  /// Завершает процессы потерянного соединения, не ожидая их выхода.
  ///
  /// Сигналы уходят синхронно, до возврата; дождаться выхода можно через
  /// [pendingKills] или [shutdown].
  void killOnConnectionLoss() {
    final killing = _killAll(_TerminalKillReason.connectionClosed);
    _pendingKills.add(killing);
    // `_killAll` ошибок не бросает (сбои изолированы), так что `unawaited` не
    // теряет ошибок (§12).
    unawaited(killing.whenComplete(() => _pendingKills.remove(killing)));
  }

  /// Завершает все процессы при закрытии ядра и ждёт незаконченные старты и
  /// прежние завершения (D12).
  ///
  /// Предусловие: [TerminalRequestHost.isDisposed] уже `true`, иначе идущий
  /// старт зарегистрирует процесс после очистки реестра.
  Future<void> shutdown() => Future.wait([
    _killAll(_TerminalKillReason.dispose),
    ..._pendingStarts,
    ..._pendingKills,
  ]);

  /// Обрабатывает входящий `terminal/create`: запускает процесс и сразу
  /// возвращает его [TerminalId], не дожидаясь завершения.
  ///
  /// Почему без approval: для `terminal/*` собственного гейта нет, вместо него
  /// обязателен containment `cwd` рабочей папкой сессии (`AGENTS.md` §10;
  /// `add-acp-terminal-client-support/design.md`, Decision 2). Выход за
  /// границы отклоняется до запуска. Ожидание завершения — отдельный вызов
  /// `terminal/wait_for_exit`.
  ///
  /// Если за время старта ядро закрыто, соединение сменилось или оборвалось
  /// (Failed/Disconnected без смены поколения,
  /// [TerminalRequestHost.connectionLossEpoch]), процесс завершается, в реестр
  /// не попадает, ответа нет, а в журнал пишется `event_ignored` с методом и id
  /// запроса (D12, D15, §9). Ошибка старта после этого тоже не отправляется:
  /// пишется `event_ignored` с `kind: terminal_response`.
  Future<void> handleCreate(JsonRpcRequest request) async {
    // Поколение запроса: ответ уходит только в его соединение (D15).
    final generation = _host.generation;
    // Эпоха потери соединения на момент запроса: обрыв без смены поколения
    // за время `runner.start` делает результат устаревшим (см. ниже).
    final lossEpoch = _host.connectionLossEpoch;
    // Кадр мог дождаться в очереди inbound уже после обрыва: фильтр
    // `_bindTransport` сверяет только поколение, а оно при обрыве не растёт.
    // Запускать процесс для умершего соединения нельзя (он дожил бы до
    // dispose), отвечать некому — отбрасываем так же, как устаревший
    // результат ниже (`event_ignored`, без ответа). Отказ — в Failed и в
    // Disconnected после потери соединения (эпоха > 0), где `_killAll` уже
    // отработал. Начальное Disconnected без единой потери (ядро без `connect`,
    // транспорт привязан напрямую) не считается обрывом: в нём запросы
    // обрабатываются как раньше.
    if (_host.isConnectionDead) {
      _host.logStaleEvent(
        'terminal_create_request',
        generation,
        method: terminalCreateMethod,
        requestId: request.id,
        reason: 'connection_lost',
      );
      return;
    }
    final runner = _host.runner;
    if (runner == null) {
      await _host.sendError(
        request.id,
        generation: generation,
        lossEpoch: lossEpoch,
        method: terminalCreateMethod,
        error: const AcpProtocolError.internalError(
          'terminal/create is not supported by this client.',
        ),
      );
      return;
    }

    try {
      final createRequest =
          decodeAcpRequestParams(request) as CreateTerminalRequest;
      final sessionCwd = _host.sessionCwd(createRequest.sessionId);
      if (sessionCwd == null) {
        await _host.sendError(
          request.id,
          generation: generation,
          lossEpoch: lossEpoch,
          method: terminalCreateMethod,
          error: AcpProtocolError.invalidAcpParams(
            method: terminalCreateMethod,
            message: 'Unknown session "${createRequest.sessionId.value}".',
          ),
        );
        return;
      }

      final resolvedCwd = createRequest.cwd == null
          ? sessionCwd
          : resolveWithinWorkingDirectory(
              path: createRequest.cwd!,
              workingDirectory: sessionCwd,
            );

      // Старт и возможное завершение «опоздавшего» процесса — один `Future`
      // в [_pendingStarts]: [shutdown] ждёт его, иначе процесс,
      // запущенный после очистки реестра, остался бы без владельца (D12).
      final startSettled = Completer<void>();
      _pendingStarts.add(startSettled.future);
      final TerminalId terminalId;
      TerminalOutputEntry? streamEntry;
      String? streamName;
      try {
        final handle = await runner.start(
          command: createRequest.command,
          args: createRequest.args,
          env: {
            for (final variable in createRequest.env)
              variable.name: variable.value,
          },
          cwd: resolvedCwd,
          outputByteLimit: createRequest.outputByteLimit,
        );

        // Ядро закрыто, соединение сменилось или оборвалось, пока процесс
        // стартовал: реестр уже очищен (`_killAll` убивает
        // лишь зарегистрированное), регистрировать нельзя, ответ некому.
        if (_host.isDisposed ||
            generation != _host.generation ||
            lossEpoch != _host.connectionLossEpoch) {
          // Сначала запускаем завершение, потом журнал в `try`: сбой
          // логгера не должен оставить процесс без владельца (D15).
          final killing = _killIsolated(handle);
          try {
            _host.logStaleEvent(
              'terminal_create_result',
              generation,
              method: terminalCreateMethod,
              requestId: request.id,
              reason: !_host.isDisposed && generation == _host.generation
                  ? 'connection_lost'
                  : null,
            );
          } on Object {
            // Намеренно пусто: см. комментарий выше.
          }
          await killing;
          return;
        }
        terminalId = _newTerminalId(request.id);
        (_terminals[createRequest.sessionId] ??= {})[terminalId] = handle;
        streamEntry = _outputs.register(
          createRequest.sessionId,
          terminalId,
          handle,
        );
        streamName = requestedTerminalStream(createRequest.meta);
      } finally {
        startSettled.complete();
        _pendingStarts.remove(startSettled.future);
      }

      // `args` и `env` в диагностику не пишутся и не маскируются: агент передаёт
      // в `args` оболочки всю команду (`-c 'TOKEN=… ./deploy'`), а запись уходит
      // в поток, буфер и журнал (D10 change `show-embedded-exec-output`).
      _host.recordDiagnostic(
        message: 'Started terminal process via terminal/create.',
        severity: DiagnosticSeverity.info,
        source: 'application.terminal',
        context: {
          'sessionId': createRequest.sessionId.value,
          'terminalId': terminalId.value,
          'command': createRequest.command,
          'cwd': resolvedCwd,
        },
      );

      final responseSent = _host.sendResponse(
        generation,
        lossEpoch: lossEpoch,
        terminalCreateMethod,
        encodeAcpResponse(
          id: request.id,
          method: terminalCreateMethod,
          result: CreateTerminalResponse(terminalId: terminalId),
        ),
      );
      // Поток включается только после того, как ответ передан транспорту: от
      // регистрации до этой точки нет `await`, поэтому ни один сигнал процесса
      // не обгонит ответ («ответ → output → exit», D4). Без согласованного
      // расширения или без `stream` в запросе поток не включается.
      if (streamName != null && _host.terminalEventsNegotiated) {
        _outputs.startStream(
          createRequest.sessionId,
          streamEntry,
          streamName,
          generation,
        );
      }
      await responseSent;
    } on PathOutsideWorkingDirectoryFailure catch (error) {
      _host.recordDiagnostic(
        message: 'Rejected terminal/create outside working directory.',
        severity: DiagnosticSeverity.warning,
        source: 'application.terminal',
        context: {'requestId': request.id.toJsonValue()},
      );
      await _host.sendError(
        request.id,
        generation: generation,
        lossEpoch: lossEpoch,
        method: terminalCreateMethod,
        error: AcpProtocolError.invalidAcpParams(
          method: terminalCreateMethod,
          message: error.toString(),
        ),
      );
    } on TerminalStartFailure catch (error) {
      await _host.sendError(
        request.id,
        generation: generation,
        lossEpoch: lossEpoch,
        method: terminalCreateMethod,
        error: AcpProtocolError.internalError(error.message),
      );
    } on Object catch (error) {
      _host.recordDiagnostic(
        message: 'Failed to handle ACP terminal/create request.',
        severity: DiagnosticSeverity.error,
        source: 'application.terminal',
        cause: error,
        context: {'requestId': request.id.toJsonValue()},
      );
      await _host.sendError(
        request.id,
        generation: generation,
        lossEpoch: lossEpoch,
        method: terminalCreateMethod,
        error: AcpProtocolError.internalError(
          'Failed to start terminal: $error',
        ),
      );
    }
  }

  /// Обрабатывает входящий `terminal/output`: отдаёт накопленный вывод и, если
  /// процесс вышел, статус выхода.
  ///
  /// Ответ принадлежит соединению запроса: устаревший ответ не отправляется
  /// (D15, §9). Неизвестный [TerminalId] — `invalidAcpParams`.
  Future<void> handleOutput(JsonRpcRequest request) async {
    // Поколение запроса: ответ уходит только в его соединение (D15).
    final generation = _host.generation;
    // Эпоха потери соединения на момент запроса: по ней ответ, не ушедший
    // из-за обрыва, не сменяется ошибкой в тот же мёртвый транспорт (§9).
    final lossEpoch = _host.connectionLossEpoch;
    // Кадр дождался в очереди после обрыва: отвечать некому (как у
    // `terminal/create`, см. [TerminalRequestHost.isConnectionDead]).
    if (_host.isConnectionDead) {
      _host.logStaleEvent(
        'terminal_response',
        generation,
        method: terminalOutputMethod,
        requestId: request.id,
        reason: 'connection_lost',
      );
      return;
    }
    if (_host.runner == null) {
      await _host.sendError(
        request.id,
        generation: generation,
        lossEpoch: lossEpoch,
        method: terminalOutputMethod,
        error: const AcpProtocolError.internalError(
          'terminal/output is not supported by this client.',
        ),
      );
      return;
    }

    try {
      final outputRequest =
          decodeAcpRequestParams(request) as TerminalOutputRequest;
      final handle = _requireTerminal(
        outputRequest.sessionId,
        outputRequest.terminalId,
      );

      await _host.sendResponse(
        generation,
        lossEpoch: lossEpoch,
        terminalOutputMethod,
        encodeAcpResponse(
          id: request.id,
          method: terminalOutputMethod,
          result: TerminalOutputResponse(
            output: handle.output,
            truncated: handle.truncated,
            exitStatus: terminalExitStatusOf(handle.state),
          ),
        ),
      );
    } on UnknownTerminalFailure catch (error) {
      await _host.sendError(
        request.id,
        generation: generation,
        lossEpoch: lossEpoch,
        method: terminalOutputMethod,
        error: AcpProtocolError.invalidAcpParams(
          method: terminalOutputMethod,
          message: error.toString(),
        ),
      );
    } on Object catch (error) {
      _host.recordDiagnostic(
        message: 'Failed to handle ACP terminal/output request.',
        severity: DiagnosticSeverity.error,
        source: 'application.terminal',
        cause: error,
        context: {'requestId': request.id.toJsonValue()},
      );
      await _host.sendError(
        request.id,
        generation: generation,
        lossEpoch: lossEpoch,
        method: terminalOutputMethod,
        error: AcpProtocolError.internalError(
          'Failed to read terminal output: $error',
        ),
      );
    }
  }

  /// Обрабатывает входящий `terminal/wait_for_exit`: отвечает после выхода
  /// процесса его кодом или сигналом.
  ///
  /// Почему отдельно от `create`: ACP делит запуск и ожидание. Пока процесс
  /// работает, соединение могло смениться — тогда ответ не отправляется
  /// (D15, §9). Неизвестный [TerminalId] — `invalidAcpParams`.
  Future<void> handleWaitForExit(JsonRpcRequest request) async {
    // Поколение запроса: ответ уходит только в его соединение (D15).
    final generation = _host.generation;
    // Эпоха потери соединения на момент запроса: обрыв без смены поколения
    // за время ожидания процесса делает ответ устаревшим (§9).
    final lossEpoch = _host.connectionLossEpoch;
    // Кадр дождался в очереди после обрыва: отвечать некому (как у
    // `terminal/create`, см. [TerminalRequestHost.isConnectionDead]).
    if (_host.isConnectionDead) {
      _host.logStaleEvent(
        'terminal_response',
        generation,
        method: terminalWaitForExitMethod,
        requestId: request.id,
        reason: 'connection_lost',
      );
      return;
    }
    if (_host.runner == null) {
      await _host.sendError(
        request.id,
        generation: generation,
        lossEpoch: lossEpoch,
        method: terminalWaitForExitMethod,
        error: const AcpProtocolError.internalError(
          'terminal/wait_for_exit is not supported by this client.',
        ),
      );
      return;
    }

    try {
      final waitRequest =
          decodeAcpRequestParams(request) as WaitForTerminalExitRequest;
      final handle = _requireTerminal(
        waitRequest.sessionId,
        waitRequest.terminalId,
      );

      final exited = await handle.waitForExit();
      final status = switch (exited) {
        TerminalProcessExited(:final exitCode, :final signal) => (
          exitCode: exitCode,
          signal: signal,
        ),
        // По контракту `waitForExit()` завершается только после выхода
        // процесса. `running()` здесь — ошибка адаптера, поэтому о ней
        // сообщаем как о любом неожиданном сбое, а не подменяем статус.
        TerminalProcessRunning() => throw const AcpClientApplicationException(
          'terminal process runner resolved waitForExit() while still '
          'running.',
        ),
      };
      await _host.sendResponse(
        generation,
        lossEpoch: lossEpoch,
        terminalWaitForExitMethod,
        encodeAcpResponse(
          id: request.id,
          method: terminalWaitForExitMethod,
          result: WaitForTerminalExitResponse(
            exitCode: status.exitCode,
            signal: status.signal,
          ),
        ),
      );
    } on UnknownTerminalFailure catch (error) {
      await _host.sendError(
        request.id,
        generation: generation,
        lossEpoch: lossEpoch,
        method: terminalWaitForExitMethod,
        error: AcpProtocolError.invalidAcpParams(
          method: terminalWaitForExitMethod,
          message: error.toString(),
        ),
      );
    } on Object catch (error) {
      _host.recordDiagnostic(
        message: 'Failed to handle ACP terminal/wait_for_exit request.',
        severity: DiagnosticSeverity.error,
        source: 'application.terminal',
        cause: error,
        context: {'requestId': request.id.toJsonValue()},
      );
      await _host.sendError(
        request.id,
        generation: generation,
        lossEpoch: lossEpoch,
        method: terminalWaitForExitMethod,
        error: AcpProtocolError.internalError(
          'Failed to wait for terminal exit: $error',
        ),
      );
    }
  }

  /// Обрабатывает входящий `terminal/kill`: завершает процесс, не удаляя
  /// [TerminalId] из реестра.
  ///
  /// Почему не ошибка для вышедшего процесса: `TerminalProcessHandle.kill`
  /// для него no-op и сам гарантирует атомарность (design.md, Risks).
  /// `SIGTERM`, затем `SIGKILL` не позже ~2 с (D4). Ответ уходит только в
  /// соединение запроса (D15, §9). После kill агент всё ещё читает вывод и
  /// должен вызвать `terminal/release`.
  Future<void> handleKill(JsonRpcRequest request) async {
    // Поколение запроса: ответ уходит только в его соединение (D15).
    final generation = _host.generation;
    // Эпоха потери соединения на момент запроса: обрыв без смены поколения
    // за время ожидания процесса делает ответ устаревшим (§9).
    final lossEpoch = _host.connectionLossEpoch;
    // Кадр дождался в очереди после обрыва: отвечать некому (как у
    // `terminal/create`, см. [TerminalRequestHost.isConnectionDead]).
    if (_host.isConnectionDead) {
      _host.logStaleEvent(
        'terminal_response',
        generation,
        method: terminalKillMethod,
        requestId: request.id,
        reason: 'connection_lost',
      );
      return;
    }
    if (_host.runner == null) {
      await _host.sendError(
        request.id,
        generation: generation,
        lossEpoch: lossEpoch,
        method: terminalKillMethod,
        error: const AcpProtocolError.internalError(
          'terminal/kill is not supported by this client.',
        ),
      );
      return;
    }

    try {
      final killRequest =
          decodeAcpRequestParams(request) as KillTerminalCommandRequest;
      final handle = _requireTerminal(
        killRequest.sessionId,
        killRequest.terminalId,
      );

      await handle.kill();

      await _host.sendResponse(
        generation,
        lossEpoch: lossEpoch,
        terminalKillMethod,
        encodeAcpResponse(
          id: request.id,
          method: terminalKillMethod,
          result: const KillTerminalCommandResponse(),
        ),
      );
    } on UnknownTerminalFailure catch (error) {
      await _host.sendError(
        request.id,
        generation: generation,
        lossEpoch: lossEpoch,
        method: terminalKillMethod,
        error: AcpProtocolError.invalidAcpParams(
          method: terminalKillMethod,
          message: error.toString(),
        ),
      );
    } on Object catch (error) {
      _host.recordDiagnostic(
        message: 'Failed to handle ACP terminal/kill request.',
        severity: DiagnosticSeverity.error,
        source: 'application.terminal',
        cause: error,
        context: {'requestId': request.id.toJsonValue()},
      );
      await _host.sendError(
        request.id,
        generation: generation,
        lossEpoch: lossEpoch,
        method: terminalKillMethod,
        error: AcpProtocolError.internalError(
          'Failed to kill terminal: $error',
        ),
      );
    }
  }

  /// Обрабатывает входящий `terminal/release`: завершает процесс и удаляет
  /// [TerminalId] из реестра сессии.
  ///
  /// В отличие от `kill`, любой следующий вызов с этим id, включая повторный
  /// `release`, даёт [UnknownTerminalFailure] (design.md, Decision 3). Запись
  /// удаляется только если в ней тот же handle: пока `kill()` шёл, Reconnect
  /// мог очистить реестр, а новый агент — создать процесс с тем же id (D15, §9).
  Future<void> handleRelease(JsonRpcRequest request) async {
    // Поколение запроса: ответ уходит только в его соединение (D15).
    final generation = _host.generation;
    // Эпоха потери соединения на момент запроса: обрыв без смены поколения
    // за время ожидания процесса делает ответ устаревшим (§9).
    final lossEpoch = _host.connectionLossEpoch;
    // Кадр дождался в очереди после обрыва: отвечать некому (как у
    // `terminal/create`, см. [TerminalRequestHost.isConnectionDead]).
    if (_host.isConnectionDead) {
      _host.logStaleEvent(
        'terminal_response',
        generation,
        method: terminalReleaseMethod,
        requestId: request.id,
        reason: 'connection_lost',
      );
      return;
    }
    if (_host.runner == null) {
      await _host.sendError(
        request.id,
        generation: generation,
        lossEpoch: lossEpoch,
        method: terminalReleaseMethod,
        error: const AcpProtocolError.internalError(
          'terminal/release is not supported by this client.',
        ),
      );
      return;
    }

    try {
      final releaseRequest =
          decodeAcpRequestParams(request) as ReleaseTerminalRequest;
      final handle = _requireTerminal(
        releaseRequest.sessionId,
        releaseRequest.terminalId,
      );

      await handle.kill();
      // За время `kill()` Reconnect мог очистить реестр, а новый агент —
      // создать процесс с тем же `terminalId` (id запросов нумеруются заново):
      // удаляем запись только если в ней всё ещё наш handle (D15, §9).
      final sessionTerminals = _terminals[releaseRequest.sessionId];
      if (identical(sessionTerminals?[releaseRequest.terminalId], handle)) {
        sessionTerminals!.remove(releaseRequest.terminalId);
      }
      _outputs.markReleased(
        releaseRequest.sessionId,
        releaseRequest.terminalId,
        handle,
      );

      await _host.sendResponse(
        generation,
        lossEpoch: lossEpoch,
        terminalReleaseMethod,
        encodeAcpResponse(
          id: request.id,
          method: terminalReleaseMethod,
          result: const ReleaseTerminalResponse(),
        ),
      );
    } on UnknownTerminalFailure catch (error) {
      await _host.sendError(
        request.id,
        generation: generation,
        lossEpoch: lossEpoch,
        method: terminalReleaseMethod,
        error: AcpProtocolError.invalidAcpParams(
          method: terminalReleaseMethod,
          message: error.toString(),
        ),
      );
    } on Object catch (error) {
      _host.recordDiagnostic(
        message: 'Failed to handle ACP terminal/release request.',
        severity: DiagnosticSeverity.error,
        source: 'application.terminal',
        cause: error,
        context: {'requestId': request.id.toJsonValue()},
      );
      await _host.sendError(
        request.id,
        generation: generation,
        lossEpoch: lossEpoch,
        method: terminalReleaseMethod,
        error: AcpProtocolError.internalError(
          'Failed to release terminal: $error',
        ),
      );
    }
  }

  TerminalProcessHandle _requireTerminal(
    SessionId sessionId,
    TerminalId terminalId,
  ) {
    final handle = _terminals[sessionId]?[terminalId];
    if (handle == null) {
      throw UnknownTerminalFailure(terminalId);
    }
    return handle;
  }

  /// Строит [TerminalId] из id JSON-RPC запроса `terminal/create`: он уже
  /// уникален в пределах соединения, поэтому свой генератор id не нужен (так
  /// же устроен id одобрения в `AcpClientApplication`).
  TerminalId _newTerminalId(JsonRpcId requestId) {
    return TerminalId('term-${requestId.toJsonValue()}');
  }

  /// Завершает terminal-процессы всех сессий, не освобождая их записи в
  /// реестре как `terminal/release`.
  ///
  /// Почему: страховка при разрыве соединения (самопроизвольный обрыв, новый
  /// `connect()`/`reconnect()` поверх прежнего) и при [shutdown], а не
  /// корректный `terminal/release` от имени агента (design.md, Decision 6
  /// `add-acp-terminal-client-support`).
  ///
  /// Как работает (D15 change `add-client-process-shutdown-on-exit`): реестр
  /// очищается один раз; сначала запускаются все `kill()`, затем в `try`
  /// пишется событие журнала, затем ожидаются `kill()`. Так сбой логгера не
  /// оставит процессы живыми (реестр уже пуст, повторный вызов их не найдёт)
  /// и не выйдет исключением из [shutdown]. Событие `terminal_processes_killed`
  /// содержит только число и причину — без команд, `cwd` и `terminalId` (D6).
  Future<void> _killAll(_TerminalKillReason reason) async {
    final handles = _terminals.values
        .expand((session) => session.values)
        .toList(growable: false);
    _terminals.clear();
    if (handles.isEmpty) {
      return;
    }

    final kills = [for (final handle in handles) _killIsolated(handle)];
    try {
      _logger
          .bind({logComponentKey: clientComponent})
          .withCorrelation(connectionGeneration: _host.generation)
          .info(
            'terminal_processes_killed',
            context: {'count': handles.length, 'reason': reason.logName},
          );
    } on Object {
      // Писать о сбое журнала некуда (как в `CodeLabRootLifecycle._step`,
      // D5): процессы уже завершаются, выход не должен упасть из-за логгера.
    }
    await Future.wait(kills);
  }

  /// Завершает один процесс, изолируя сбой адаптера.
  ///
  /// Почему: сбой одного `kill()` не должен помешать остальным, а
  /// fire-and-forget вызов из `killOnConnectionLoss` не должен порождать
  /// необработанную асинхронную ошибку. Первый `kill()` вызывается
  /// синхронно, до первого `await`.
  Future<void> _killIsolated(TerminalProcessHandle handle) async {
    try {
      await handle.kill();
    } on Object catch (error) {
      _host.recordDiagnostic(
        message: 'Failed to kill a terminal process during teardown.',
        severity: DiagnosticSeverity.warning,
        source: 'application.terminal',
        cause: error,
      );
    }
  }
}

/// Причина массового завершения terminal-процессов (D15).
///
/// Почему enum, а не строка: закрытый набор значений, который попадает в
/// журнал как поле `reason` события `terminal_processes_killed`.
enum _TerminalKillReason {
  /// Разрыв или замена соединения.
  connectionClosed('connection_closed'),

  /// Закрытие ядра клиента ([TerminalRequestHandler.shutdown]).
  dispose('dispose');

  const _TerminalKillReason(this.logName);

  /// Значение поля `reason` в журнале.
  final String logName;
}
