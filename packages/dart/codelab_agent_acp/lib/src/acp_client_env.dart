import 'dart:async';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart' as acp;
import 'package:codelab_agent_core/codelab_agent_core.dart';

import 'agent_server.dart' show AcpTimeouts;
import 'connection/client_requests.dart';
import 'session_paths.dart';
import 'terminal_events.dart';

/// Env сессии, в котором файлы и команды исполняет ACP-клиент
/// (`agent-core-architecture` §4.7, §13.9).
///
/// Почему: клиент показывает пользователю правки и терминалы и держит
/// containment рабочей папки (`AGENTS.md` §10), а агент по WebSocket может
/// вообще не видеть файлов. Поэтому встроенные инструменты пишутся один раз
/// над `ExecutionEnv`, а этот env переводит его в `fs/*` и `terminal/*`.
///
/// Для чего: `readText` → `fs/read_text_file`, `writeText` →
/// `fs/write_text_file`, `stat` → чтение одной строки (в ACP нет stat),
/// `exec` → `terminal/create` → `wait_for_exit` → `output` → `release`.
/// Метод без объявленной клиентом возможности отвечает отказом без кадра.
/// `listDir`, `readBytes`, `realpath` не реализуются: таких методов в ACP нет.
///
/// Как использовать: соединение создаёт env в `session/new` и отдаёт его в
/// порты сессии (сессия сама ставит `BoundedEnv` поверх). При отмене хода
/// мост сессии зовёт [abortPending]: у `fs/*` нет токена отмены в порте, а
/// ожидание ответа клиента должно прекратиться (§13.7, `session/cancel`).
final class AcpClientExecutionEnv implements ExecutionEnv {
  AcpClientExecutionEnv({
    required ClientLink link,
    required String cwd,
    required AcpTimeouts timeouts,
    required Clock clock,
    required Logger logger,
    required SessionPaths paths,
  }) : _link = link,
       _cwd = cwd,
       _timeouts = timeouts,
       _clock = clock,
       _logger = logger,
       _paths = paths;

  final ClientLink _link;
  final String _cwd;
  final AcpTimeouts _timeouts;
  final Clock _clock;
  final Logger _logger;

  /// Исходящие пути: `fs/*` `path` и `terminal/create` `cwd` уходят клиенту в
  /// форме хоста (design.md change `unify-host-paths`, D6, D14). Путь, который
  /// на хосте непредставим, до клиента не доходит: `FileError(unsupported)` или
  /// `ExecError(spawnFailed)` и лог `acp.path.unrepresentable`. Соединение
  /// передаёт [paths] сессии (единственный способ задать стиль путей и букву
  /// диска), чтобы буква диска обновлялась в одном месте (D14).
  final SessionPaths _paths;

  /// Завершается, когда терминал уже встроен в вызов на стороне клиента
  /// (`tool_call_update` с `{"type":"terminal"}` в очереди): `wait_for_exit`
  /// не должен его опередить. Ставит мост сессии; `null` — не ждать.
  Future<void> Function(String terminalId)? terminalShown;

  /// Мост возвращает ключ экземпляра для `onTerminal` и `terminalShown`.
  /// В запросах к клиенту остаётся исходный идентификатор терминала
  /// (`handle-late-terminal-create`, D12). `null` — учёт не нужен.
  String Function(String terminalId, ClientRequests requests)? terminalCreated;

  /// Отмена ожидающих `fs/*`: по одному источнику на запрос.
  final _fsInFlight = <CancelTokenSource>{};

  @override
  String get cwd => _cwd;

  acp.FileSystemCapabilities get _fs => _link.capabilities.fs;

  /// Прекращает ожидание всех идущих `fs/*`: они завершаются `io`
  /// «aborted»; запрос клиенту не отзывается — в ACP нечем.
  void abortPending() {
    for (final source in [..._fsInFlight]) {
      source.cancel();
    }
  }

  @override
  Future<Result<String, FileError>> readText(
    String path, {
    int? line,
    int? limit,
  }) async {
    final abs = _absolute(path);
    if (!_fs.readTextFile) {
      return Err(FileError(FileErrorCode.unsupported, abs));
    }
    final hostPath = _paths.tryPath(abs, 'fs/read_text_file.path');
    if (hostPath == null) {
      return Err(FileError(FileErrorCode.unsupported, abs));
    }
    final result = await _fsRequest(
      abs,
      acp.acpFsReadTextFile,
      acp.ReadTextFileRequest(
        sessionId: acp.SessionId(_link.sessionId),
        path: hostPath,
        line: line,
        limit: limit,
      ),
    );
    return switch (result) {
      Ok(:final value) => switch (_decode(acp.acpFsReadTextFile, value)) {
        Ok(value: final response) => Ok(response.content),
        Err(error: final malformed) => Err(
          FileError(FileErrorCode.io, abs, malformed),
        ),
      },
      Err(:final error) => Err(error),
    };
  }

  @override
  Future<Result<void, FileError>> writeText(String path, String content) async {
    final abs = _absolute(path);
    if (!_fs.writeTextFile) {
      return Err(FileError(FileErrorCode.unsupported, abs));
    }
    final hostPath = _paths.tryPath(abs, 'fs/write_text_file.path');
    if (hostPath == null) {
      return Err(FileError(FileErrorCode.unsupported, abs));
    }
    final result = await _fsRequest(
      abs,
      acp.acpFsWriteTextFile,
      acp.WriteTextFileRequest(
        sessionId: acp.SessionId(_link.sessionId),
        path: hostPath,
        content: content,
      ),
      // Таймаут записи не значит, что её не было: модель узнаёт об этом из
      // текста (§13.9).
      timeoutNote: 'the write may have completed',
    );
    return switch (result) {
      Ok() => const Ok(null),
      Err(:final error) => Err(error),
    };
  }

  /// В ACP нет stat: успешное чтение одной строки — файл без размера
  /// (§4.7). Каталоги через клиента не видны.
  @override
  Future<Result<FileStat, FileError>> stat(String path) async {
    final abs = _absolute(path);
    return switch (await readText(abs, limit: 1)) {
      Ok() => Ok(FileStat(path: abs, type: FileType.file)),
      Err(:final error) => Err(error),
    };
  }

  @override
  Future<Result<ExecResult, ExecError>> exec(
    String command,
    ExecOptions options,
  ) async {
    final String cwdHost;
    switch (_terminalCwd(options.cwd)) {
      case Ok(:final value):
        cwdHost = value;
      case Err(:final error):
        return Err(error);
    }
    final started = _clock.now();
    // Запросы захватываются до первого кадра, как в `spawn`: `terminalId`
    // действует только на соединении, создавшем терминал, а `reattach`
    // подменяет `_link.requests`. Иначе `kill` и `output` ушли бы новому
    // клиенту и задели его терминал с тем же id. После разрыва шаги сразу
    // завершаются `ClientDisconnected` (`handle-late-terminal-create`, D10).
    final requests = _link.requests;
    final sessionId = acp.SessionId(_link.sessionId);
    final acp.TerminalId terminal;
    switch (await _createTerminal(
      requests,
      sessionId,
      command,
      cwdHost: cwdHost,
      env: options.env,
      outputByteLimit: options.outputByteLimit,
      cancel: options.cancel,
    )) {
      case Ok(:final value):
        terminal = value;
      case Err(:final error):
        return Err(error);
    }
    try {
      if (options.onTerminal case final onTerminal?) {
        final key =
            terminalCreated?.call(terminal.value, requests) ?? terminal.value;
        onTerminal(key);
        // Показ терминала ждёт кадр моста, а мост может его отбросить (ход
        // отменён, `cancel_grace` истёк, D47 Т4): гонка с отменой не даёт
        // `exec` повиснуть, а `finally` ниже освобождает терминал и тогда.
        final shown = terminalShown?.call(key);
        if (shown != null) {
          try {
            await raceCancel(shown, options.cancel);
          } on CancelledException {
            return Err(
              ExecError(
                ExecErrorCode.aborted,
                duration: _clock.now().difference(started),
              ),
            );
          }
        }
      }
      return await _awaitTerminal(
        requests,
        sessionId,
        terminal,
        options,
        started,
      );
    } finally {
      // ENV-7: терминал освобождается на любом пути, включая ошибки,
      // таймаут и отмену.
      await _release(requests, sessionId, terminal);
    }
  }

  /// Рабочая папка команды в виде хоста клиента — общая проверка [exec] и
  /// фонового `spawn` до первого запроса `terminal/*`: клиент объявил
  /// терминалы, а путь представим на его хосте.
  Result<String, ExecError> _terminalCwd(String cwd) {
    if (!_link.capabilities.terminal) {
      return const Err(
        ExecError(
          ExecErrorCode.shellUnavailable,
          message: 'the client does not support terminals',
        ),
      );
    }
    final host = _paths.tryPath(_absolute(cwd), 'terminal/create.cwd');
    return host == null
        ? const Err(
            ExecError(
              ExecErrorCode.spawnFailed,
              message: 'path is not representable on this host',
            ),
          )
        : Ok(host);
  }

  /// `terminal/create` с командой в `/bin/sh -c`; отказ, отмена и ответ
  /// неверной формы — значение `ExecError` (ENV-1).
  ///
  /// Почему общий: [exec] и фоновый `spawn` создают терминал одинаково, и
  /// разбор ошибок не должен расходиться.
  ///
  /// Как использовать: [requests] передаёт вызывающий — терминал привязан к
  /// соединению, которое его создало (`add-background-jobs`, D15.1), и
  /// остальные шаги идут по нему. С [cancel] отмена даёт `aborted`; фон его
  /// не передаёт. `terminal/release` — забота вызывающего и только после
  /// `Ok`: при `Err` принятого `terminalId` нет.
  Future<Result<acp.TerminalId, ExecError>> _createTerminal(
    ClientRequests requests,
    acp.SessionId sessionId,
    String command, {
    required String cwdHost,
    required Map<String, String> env,
    required int? outputByteLimit,
    Map<String, Object?>? meta,
    CancelToken? cancel,
  }) async {
    final started = _clock.now();
    try {
      final response = await requests.createTerminal(
        acp.CreateTerminalRequest(
          sessionId: sessionId,
          command: '/bin/sh',
          args: ['-c', command],
          env: [
            for (final MapEntry(:key, :value) in env.entries)
              acp.EnvVariable(name: key, value: value),
          ],
          cwd: cwdHost,
          outputByteLimit: outputByteLimit,
          meta: meta,
        ),
        timeout: _timeouts.terminalCreate,
        releaseTimeout: _timeouts.terminalRelease,
        cancel: cancel,
      );
      // `pid` из ответа не читается: версия 1 его не использует (design.md
      // change `stream-background-job-output`, D4, Q4).
      return switch (_decode(acp.acpTerminalCreate, response)) {
        Ok(:final value) => Ok(value.terminalId),
        Err(:final error) => Err(
          ExecError(ExecErrorCode.spawnFailed, message: error),
        ),
      };
    } on ClientCallCancelled {
      return Err(
        ExecError(
          ExecErrorCode.aborted,
          duration: _clock.now().difference(started),
        ),
      );
    } on ClientCallFailure catch (failure) {
      return Err(ExecError(ExecErrorCode.spawnFailed, message: failure.reason));
    }
  }

  /// Шаги 2–4 §4.7: ожидание выхода против таймаута и отмены, `kill` при
  /// любом из них, затем `output`.
  Future<Result<ExecResult, ExecError>> _awaitTerminal(
    ClientRequests requests,
    acp.SessionId sessionId,
    acp.TerminalId terminal,
    ExecOptions options,
    DateTime started,
  ) async {
    final stop = CancelTokenSource();
    var timedOut = false;
    final timer = options.timeout == null
        ? null
        : _clock.timer(options.timeout!, () {
            timedOut = true;
            stop.cancel();
          });
    unawaited(options.cancel.onCancel.then((_) => stop.cancel()));
    final params = acp.WaitForTerminalExitRequest(
      sessionId: sessionId,
      terminalId: terminal,
    );
    acp.WaitForTerminalExitResponse? exited;
    String? waitFailure;
    try {
      final response = await requests.request(
        acp.acpTerminalWaitForExit,
        params,
        prefix: 'term',
        cancel: stop.token,
      );
      switch (_decode(acp.acpTerminalWaitForExit, response)) {
        case Ok(:final value):
          exited = value;
        case Err(:final error):
          waitFailure = error;
      }
    } on ClientCallCancelled {
      await _kill(requests, sessionId, terminal);
    } on ClientCallFailure catch (failure) {
      waitFailure = 'terminal/wait_for_exit failed: ${failure.reason}';
    } finally {
      timer?.cancel();
    }
    final output = await _output(requests, sessionId, terminal);
    final duration = _clock.now().difference(started);
    if (waitFailure != null) {
      return Err(
        ExecError(
          ExecErrorCode.unknown,
          message: waitFailure,
          outputTail: output?.output ?? '',
          duration: duration,
        ),
      );
    }
    if (exited == null) {
      return Err(
        ExecError(
          timedOut ? ExecErrorCode.timeout : ExecErrorCode.aborted,
          outputTail: output?.output ?? '',
          duration: duration,
        ),
      );
    }
    final status = output?.exitStatus;
    return Ok(
      ExecResult(
        exitCode: exited.exitCode ?? status?.exitCode,
        signal: exited.signal ?? status?.signal,
        output: output?.output ?? '[output unavailable]',
        truncated: output?.truncated ?? false,
        duration: duration,
      ),
    );
  }

  Future<void> _kill(
    ClientRequests requests,
    acp.SessionId sessionId,
    acp.TerminalId terminal,
  ) async {
    try {
      await requests.request(
        acp.acpTerminalKill,
        acp.KillTerminalCommandRequest(
          sessionId: sessionId,
          terminalId: terminal,
        ),
        prefix: 'term',
        timeout: _timeouts.terminalKill,
      );
    } on ClientCallFailure catch (failure) {
      _log('acp.terminal.kill_failed', terminal, failure.logReason);
    }
  }

  /// Вывод терминала; `null` — клиент его не отдал (результат получает
  /// пометку вместо вывода, §13.9).
  Future<acp.TerminalOutputResponse?> _output(
    ClientRequests requests,
    acp.SessionId sessionId,
    acp.TerminalId terminal,
  ) async {
    try {
      final response = await requests.request(
        acp.acpTerminalOutput,
        acp.TerminalOutputRequest(sessionId: sessionId, terminalId: terminal),
        prefix: 'term',
        timeout: _timeouts.terminalOutput,
      );
      switch (_decode(acp.acpTerminalOutput, response)) {
        case Ok(:final value):
          return value;
        case Err():
          _log(
            'acp.terminal.output_failed',
            terminal,
            'malformed terminal/output response',
          );
          return null;
      }
    } on ClientCallFailure catch (failure) {
      _log('acp.terminal.output_failed', terminal, failure.logReason);
      return null;
    }
  }

  Future<void> _release(
    ClientRequests requests,
    acp.SessionId sessionId,
    acp.TerminalId terminal,
  ) async {
    try {
      await requests.request(
        acp.acpTerminalRelease,
        acp.ReleaseTerminalRequest(sessionId: sessionId, terminalId: terminal),
        prefix: 'term',
        timeout: _timeouts.terminalRelease,
      );
    } on ClientCallFailure catch (failure) {
      _log('acp.terminal.release_failed', terminal, failure.logReason);
    }
  }

  /// Запрос `fs/*` с таймаутом §13.9 и отменой [abortPending]; отказ
  /// клиента — значение `FileError` (ENV-1).
  ///
  /// [timeoutNote] дописывается к тексту, только если клиент не ответил в
  /// срок. Таймаут узнаётся по типу [ClientTimedOut], а не по тексту: слова
  /// «timed out» могут прийти и в ответе самого клиента.
  Future<Result<Object?, FileError>> _fsRequest<P extends Object>(
    String path,
    acp.AcpMethodDefinition<P, Object> method,
    P params, {
    String? timeoutNote,
  }) async {
    final abort = CancelTokenSource();
    _fsInFlight.add(abort);
    try {
      return Ok(
        await _link.requests.request(
          method,
          params,
          prefix: 'fs',
          timeout: _timeouts.fs,
          cancel: abort.token,
        ),
      );
    } on ClientRejected catch (rejected) {
      return Err(
        rejected.error.code == acp.acpResourceNotFoundCode
            ? FileError(FileErrorCode.notFound, path, rejected.error.message)
            : FileError(FileErrorCode.io, path, rejected.error.message),
      );
    } on ClientTimedOut catch (timeout) {
      return Err(
        FileError(
          FileErrorCode.io,
          path,
          timeoutNote == null ? '$timeout' : '$timeout; $timeoutNote',
        ),
      );
    } on ClientCallFailure catch (failure) {
      return Err(FileError(FileErrorCode.io, path, '$failure'));
    } finally {
      _fsInFlight.remove(abort);
    }
  }

  void _log(String event, acp.TerminalId terminal, String reason) =>
      _logger.log(
        LogLevel.warning,
        event,
        fields: {
          'session_id': _link.sessionId,
          'terminal_id': terminalLogId(terminal),
          'reason': reason,
        },
      );

  /// Разбирает ответ клиента; неверная форма — текст ошибки, а не исключение
  /// (ENV-1).
  ///
  /// Почему `decodeAcpResult`, а не `method.decodeResult`: незнакомое поле в
  /// ответе новой версии клиента (`pid` у `terminal/create`) не повод терять
  /// уже созданный терминал или результат выполненной команды. Отсутствие
  /// обязательного поля и неверный тип — по-прежнему ошибка.
  static Result<R, String> _decode<P extends Object, R extends Object>(
    acp.AcpMethodDefinition<P, R> method,
    Object? response,
  ) {
    try {
      return Ok(acp.decodeAcpResult(method.method, response) as R);
    } on acp.JsonRpcProtocolException catch (error) {
      return Err('malformed ${method.method} response: ${error.message}');
    }
  }

  /// Абсолютный нормализованный путь: относительный — от корня сессии.
  String _absolute(String path) {
    final segments = <String>[];
    final joined = path.startsWith('/') ? path : '$_cwd/$path';
    for (final segment in joined.split('/')) {
      switch (segment) {
        case '' || '.':
          break;
        case '..':
          if (segments.isNotEmpty) {
            segments.removeLast();
          }
        default:
          segments.add(segment);
      }
    }
    return '/${segments.join('/')}';
  }
}

/// Env клиента ACP с фоновыми командами: `terminal/*` как [BackgroundShell]
/// (design.md change `add-background-jobs`, D3, D15, D15.1).
///
/// Почему отдельный тип, а не метод базового: `env is BackgroundShell` —
/// единственный способ ядра узнать, что у сессии есть фоновый режим (D3), а
/// клиент без `terminal` его иметь не должен (`10-Terminal.md`, «Checking
/// Support»). Базовый [AcpClientExecutionEnv] остаётся env соединения без
/// `terminal`; этот тип сервер выбирает при `session/new` и `session/load`
/// сессии, не открытой в сервере, по `clientCapabilities.terminal` (D15.1).
///
/// Для чего: [spawn] создаёт терминал клиента (`terminal/create`) и отдаёт
/// менеджеру задач [BackgroundProcess] — закрытый `_AcpTerminalProcess`.
/// Терминал встраивается в вызов `exec` через `onTerminal`; ожидания выхода
/// (`terminal/wait_for_exit`) нет — вывод и выход менеджер берёт опросом
/// `terminal/output` (D15).
///
/// Как использовать: сервер создаёт его вместо [AcpClientExecutionEnv] и
/// оборачивает как обычно (`ListingOverlayEnv`, `BoundedEnv`: обёртки
/// реализуют порт, только если его реализует внутренний env, ENV-4). Если
/// сессию позже подхватило соединение без `terminal` (`reattach` подменил
/// `ClientLink.capabilities`), [spawn] отвечает `shellUnavailable` без запроса.
final class AcpClientBackgroundEnv extends AcpClientExecutionEnv
    implements BackgroundShell {
  AcpClientBackgroundEnv({
    required super.link,
    required super.cwd,
    required super.timeouts,
    required super.clock,
    required super.logger,
    required super.paths,
  });

  @override
  Future<Result<BackgroundProcess, ExecError>> spawn(
    String command,
    BackgroundExecOptions options,
  ) async {
    final String cwdHost;
    switch (_terminalCwd(options.cwd)) {
      case Ok(:final value):
        cwdHost = value;
      case Err(:final error):
        return Err(error);
    }
    // Запросы соединения, создавшего терминал, захватываются здесь: `reattach`
    // подменит `_link.requests` запросами нового соединения, а терминал
    // принадлежит старому, и `terminal/*` по нему новому клиенту — запрос по
    // чужому `terminalId` (D15.1).
    final requests = _link.requests;
    final sessionId = acp.SessionId(_link.sessionId);
    // Поток `terminalEvents` — только при согласии клиента (design.md change
    // `stream-background-job-output`, D4). Регистрация ДО `terminal/create`:
    // уведомление может обработаться раньше, чем продолжение `await` ответа.
    final stream = terminalEventsConsent(_link.capabilities)
        ? TerminalOutputStream(logger: _logger, sessionId: sessionId.value)
        : null;
    final streamId = stream == null
        ? null
        : requests.streams.register(sessionId.value, stream);
    final acp.TerminalId terminal;
    // Поток снимается с реестра при любом исходе, кроме успешного ответа с
    // `terminalId` (D4, «Снятие с реестра при неуспехе»): `finally` с
    // признаком успеха, а не перечень типов ошибок — иначе непривязанный
    // поток копил бы очередь до закрытия соединения.
    var created = false;
    try {
      switch (await _createTerminal(
        requests,
        sessionId,
        command,
        cwdHost: cwdHost,
        env: options.env,
        outputByteLimit: options.outputByteLimit,
        meta: streamId == null
            ? null
            : {
                'codelab': {
                  terminalEventsKey: {'stream': streamId},
                },
              },
      )) {
        case Ok(:final value):
          terminal = value;
          created = true;
        case Err(:final error):
          return Err(error);
      }
    } finally {
      if (!created && streamId != null) {
        requests.streams.unregister(streamId);
      }
    }
    final process = _AcpTerminalProcess(
      requests: requests,
      sessionId: sessionId,
      terminal: terminal,
      timeouts: _timeouts,
      logger: _logger,
      stream: stream,
      streamId: streamId,
    );
    if (streamId != null) {
      requests.streams.bind(streamId, terminal.value);
    }
    // Встраивание в `tool_call` (`08-Tool Calls.md`, «Terminals»): клиент
    // показывает живой вывод и после `terminal/release`. Ждать кадр моста, как
    // `exec`, незачем: `wait_for_exit` у фона нет, а опрос не зависит от
    // порядка кадров.
    options.onTerminal?.call(
      terminalCreated?.call(terminal.value, requests) ?? terminal.value,
    );
    return Ok(process);
  }
}

/// Процесс фоновой задачи в терминале клиента ACP (D15.2).
///
/// Почему закрытый класс: контракт — порт [BackgroundProcess]; менеджер задач
/// не должен знать про `terminal/*`.
///
/// Для чего: [snapshot] — `terminal/output`, [kill] — `terminal/kill`,
/// [release] — `terminal/release` ровно один раз; [exited] у процесса с
/// опросом завершается `ExecExit.lost()` при разрыве соединения, создавшего
/// терминал (D15.4), либо пустым `ExecExit()` после [release] (design.md change
/// `bound-background-job-memory`, D6: иначе подписка на разрыв держит менеджер
/// и закрытую сессию до разрыва соединения). Выход самого процесса виден
/// менеджеру в `TerminalSnapshot.exit`, а не в [exited].
///
/// С потоком `terminalEvents` ([_stream] не `null`, согласован в `initialize`)
/// процесс отдаёт вывод и выход потоком — `outputSource: stream`: [chunks] и
/// [exited] берутся из приёмника, `terminal/output` не отправляется, а
/// остановка — `terminal/kill`, ожидание `exit` у менеджера и один
/// `terminal/release` (design.md change `stream-background-job-output`, D4,
/// D6).
///
/// Как использовать: создаёт `AcpClientBackgroundEnv.spawn`; владелец —
/// `JobManager`. После разрыва соединения процесс не шлёт запросов: клиент
/// завершает терминалы при отключении (acp-terminal-client, «Завершение
/// активных процессов при disconnect/dispose»), а новое соединение этот
/// `terminalId` не знает (D15).
final class _AcpTerminalProcess implements BackgroundProcess {
  _AcpTerminalProcess({
    required ClientRequests requests,
    required acp.SessionId sessionId,
    required acp.TerminalId terminal,
    required AcpTimeouts timeouts,
    required Logger logger,
    TerminalOutputStream? stream,
    String? streamId,
  }) : _requests = requests,
       _sessionId = sessionId,
       _terminal = terminal,
       _timeouts = timeouts,
       _logger = logger,
       _stream = stream,
       _streamId = streamId {
    // Сигнал разрыва — сразу `lost`, не ждём опроса (D15.4).
    unawaited(
      _requests.disconnected.then((_) {
        _lost = true;
        // После `release` менеджер задачу уже закрыл: сигналить некому.
        if (!_released && !_exited.isCompleted) {
          _exited.complete(const ExecExit.lost());
          _stream?.markLost();
        }
      }),
    );
  }

  /// Приёмник потока `terminalEvents`; `null` — запасной путь с опросом (D5).
  final TerminalOutputStream? _stream;
  final String? _streamId;

  final ClientRequests _requests;
  final acp.SessionId _sessionId;
  final acp.TerminalId _terminal;
  final AcpTimeouts _timeouts;
  final Logger _logger;

  final _exited = Completer<ExecExit>();

  /// Соединение закрыто: запросов по терминалу больше нет.
  bool _lost = false;
  bool _released = false;
  Future<void>? _killing;
  Future<void>? _releasing;

  /// Нет ни запроса, ни сигнала: соединение закрыто.
  bool get _disconnected => _lost || _requests.isDisconnected;

  @override
  BackgroundEnvKind get kind => BackgroundEnvKind.terminal;

  @override
  BackgroundOutputSource get outputSource => _stream == null
      ? BackgroundOutputSource.poll
      : BackgroundOutputSource.stream;

  @override
  int? get pid => null;

  @override
  String? get terminalId => _terminal.value;

  /// Вывод терминала приходит опросом [snapshot], потока нет (D15.2).
  @override
  Stream<String> get chunks => _stream?.chunks ?? const Stream.empty();

  /// С потоком выход и `lost` даёт приёмник (`exit` клиента или разрыв); без
  /// потока — `lost` при разрыве или пустой выход после [release] (выход
  /// процесса виден в [snapshot]).
  @override
  Future<ExecExit> get exited => _stream?.exited ?? _exited.future;

  @override
  Future<Result<TerminalSnapshot, ExecError>> snapshot() async {
    if (_disconnected) {
      return const Err(
        ExecError(ExecErrorCode.unknown, message: 'client connection lost'),
      );
    }
    try {
      final response = await _requests.request(
        acp.acpTerminalOutput,
        acp.TerminalOutputRequest(sessionId: _sessionId, terminalId: _terminal),
        prefix: 'term',
        timeout: _timeouts.terminalOutput,
      );
      switch (AcpClientExecutionEnv._decode(acp.acpTerminalOutput, response)) {
        case Ok(value: final answer):
          final status = answer.exitStatus;
          return Ok(
            TerminalSnapshot(
              output: answer.output,
              truncated: answer.truncated,
              exit: status == null
                  ? null
                  : ExecExit(exitCode: status.exitCode, signal: status.signal),
            ),
          );
        case Err(:final error):
          return Err(ExecError(ExecErrorCode.unknown, message: error));
      }
    } on ClientCallFailure catch (failure) {
      return Err(ExecError(ExecErrorCode.unknown, message: failure.reason));
    }
  }

  /// `terminal/kill`; сбой запроса — исключение: `JobManager` пишет
  /// `job.kill_failed` и всё равно делает финальный опрос и `release` (D15.3).
  @override
  Future<void> kill() => _killing ??= _kill();

  Future<void> _kill() async {
    if (_disconnected) {
      return;
    }
    await _requests.request(
      acp.acpTerminalKill,
      acp.KillTerminalCommandRequest(
        sessionId: _sessionId,
        terminalId: _terminal,
      ),
      prefix: 'term',
      timeout: _timeouts.terminalKill,
    );
    // Ответ на `kill` — не выход: хвост вывода и `exit` придут после него,
    // поток закрывают только `exit`, разрыв и `release` (D6 change
    // `stream-background-job-output`, «Ответ `terminal/kill` — не выход»).
  }

  /// `terminal/release` ровно один раз (JOB-8, ENV-7); после разрыва запроса
  /// нет: освобождение терминала — забота клиента при отключении (D15.4).
  @override
  Future<void> release() => _releasing ??= _release();

  Future<void> _release() async {
    _released = true;
    // `exit` после `release` не придёт: закрыть приёмник, чтобы
    // `process.exited` менеджера не висел (D6, «После `release()`»). Раньше
    // `unregister`, иначе тот закрыл бы поток как потерянный.
    _stream?.closeOnRelease();
    // Процесс с опросом: подписка на `disconnected` из конструктора держит
    // процесс, а через его `exited` — менеджер и закрытую сессию до разрыва
    // соединения (design.md change `bound-background-job-memory`, D6). Пустой
    // `ExecExit` — не `lost`: соединение живо, терминал отпущен. Менеджер
    // задачу уже закрыл, поэтому поздний `exited` снимок не меняет.
    if (!_exited.isCompleted) {
      _exited.complete(const ExecExit());
    }
    // Поток кончается после `release` (D4): поздние уведомления отбрасываются.
    if (_streamId case final id?) {
      _requests.streams.unregister(id);
    }
    if (_disconnected) {
      return;
    }
    try {
      await _requests.request(
        acp.acpTerminalRelease,
        acp.ReleaseTerminalRequest(
          sessionId: _sessionId,
          terminalId: _terminal,
        ),
        prefix: 'term',
        timeout: _timeouts.terminalRelease,
      );
    } on ClientCallFailure catch (failure) {
      _logger.log(
        LogLevel.warning,
        'acp.terminal.release_failed',
        fields: {
          'session_id': _sessionId.value,
          'terminal_id': terminalLogId(_terminal),
          'reason': failure.logReason,
        },
      );
    }
  }
}
