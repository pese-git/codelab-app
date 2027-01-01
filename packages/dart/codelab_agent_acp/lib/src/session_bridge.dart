import 'dart:async';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart' as acp;
import 'package:codelab_agent_core/codelab_agent_core.dart';

import 'acp_client_env.dart';
import 'background_extension.dart';
import 'config_options.dart';
import 'connection/acp_error.dart';
import 'connection/client_requests.dart';
import 'event_projection.dart';
import 'replay.dart';
import 'session_actions.dart';
import 'session_paths.dart';
import 'subagent_chain.dart';
import 'usage_accounting.dart';

/// Куда мост ставит уведомления сессии: очередь соединения-владельца.
typedef SessionUpdateSink = void Function(acp.SessionNotification update);

/// Куда мост ставит кадры вне `session/update` — уведомления
/// `_codelab/session/usage`: та же очередь соединения-владельца, что у
/// [SessionUpdateSink] (D18 Т5), поэтому порядок с `session/update` держит
/// очередь, а не дисциплина моста (R7).
typedef SessionFrameSink = void Function(acp.JsonRpcMessage frame);

/// Сессия ACP поверх `AgentSession` (§13.7).
///
/// Почему отдельный объект: у сессии ACP есть состояние, которого нет в
/// ядре, — соединение-владелец, идущий `session/prompt`, флаг отмены,
/// подписка проекции, отсоединение. Сервер хранит мосты по `sessionId`,
/// чтобы новое соединение нашло сессию и продолжило её (§13.5, шаг 3).
///
/// Для чего: проецирует каждое событие сессии в [sink] в порядке событий
/// ядра; [prompt] запускает ход в фоне и завершается ответом по
/// `TurnEnded` — после всех уведомлений хода (ACP-3); [cancel] отменяет ход
/// и ожидания клиента; [detach], [reattach] и [resume] — отсоединение и
/// переподключение по D7.
///
/// Как использовать: соединение создаёт мост до сессии, передаёт
/// [markInProgress] в хуки сессии, затем вызывает [attach] с созданной или
/// загруженной сессией. Ход, опции и отмена идут через мост; [close]
/// закрывает сессию.
final class SessionBridge {
  SessionBridge({
    required this.owner,
    required this.sink,
    required ClientLink link,
    required Clock clock,
    required Logger logger,
    AcpClientExecutionEnv? clientEnv,
    this.paths,
    required this.usageSink,
  }) : _link = link,
       _clock = clock,
       _logger = logger,
       _clientEnv = clientEnv;

  /// Исходящие пути сессии (design.md change `unify-host-paths`, D6, D14):
  /// проекция и повтор истории переводят `locations` и `Diff.path` в форму
  /// хоста. Мост владеет значением на время жизни сессии: буква диска в нём
  /// обновляется `session/load` в живую сессию. `null` — пути как есть.
  final SessionPaths? paths;

  /// Соединение-владелец: его запросы и его очередь получают кадры сессии.
  Object owner;

  /// Очередь соединения-владельца; меняется при переподключении.
  SessionUpdateSink sink;

  /// Очередь соединения-владельца для кадров вне `session/update`:
  /// `_codelab/session/usage` и `_codelab/background/*` (design.md change
  /// `stream-background-job-output`, D14); меняется при переподключении вместе
  /// с [sink] и глохнет в [detach]. Обязателен: хост без расширений передаёт
  /// явную пустую функцию.
  SessionFrameSink usageSink;
  final ClientLink _link;

  final Clock _clock;
  final Logger _logger;

  /// Env через клиента: его `fs/*` прекращаются при отмене хода.
  final AcpClientExecutionEnv? _clientEnv;

  late final AgentSession session;
  late final acp.SessionId _id;

  /// Агрегаты usage сессии сервера и `seq` (D4, D7): живут столько же, сколько
  /// мост, и переживают `reattach` без сброса (Q11 (а)).
  final _usage = UsageAccounting();

  /// Модель сессии на момент последней сверки заметки §2.12.3: смену командой
  /// `/model` мост видит только по `ModelOptionsChanged`, `before` у него нет.
  late ModelRef _knownModel;
  StreamSubscription<AgentEvent>? _events;

  /// Идущий ход: завершается по `TurnEnded`.
  Completer<TurnEnded>? _turn;
  AgentError? _failure;
  var _cancelRequested = false;

  /// Токен идущего хода: `session/cancel`, пришедший до старта цикла, не
  /// теряется (ход стартует уже отменённым).
  CancelTokenSource? _turnCancel;

  /// Ход закончился (`TurnEnded`) и новый ещё не начат: события потомков в
  /// это время запоздалые и не проецируются (AGENTS.md §9). Снимается в
  /// [prompt].
  var _turnEnded = false;

  /// Соединение закрыто, сессия ждёт переподключения (D7).
  var _detached = false;
  ClockTimer? _grace;

  /// Идущий ход подхвачен новым соединением, но ответ на его `session/load`
  /// ещё не ушёл: вопросы пользователю ждут [resume].
  var _loading = false;

  /// Различает последовательные загрузки даже у одного владельца (D11).
  var _generation = 0;
  int get generation => _generation;

  /// Ожидающие разрешения ждут переподключения; [resume] их отпускает.
  Completer<void>? _reconnected;

  /// Ход пережил переподключение: его итог уходит новому соединению
  /// `session_info_update` (§13.5, шаг 9).
  var _turnMoved = false;

  /// Заметка о смене на модель без рассуждения: первым
  /// `agent_message_chunk` следующего хода (§2.12.3).
  String? _effortNote;

  // Журнал хранит карточку только после результата. На время исполнения
  // сохраняем исходный порядок открытых вызовов корня, независимо от
  // порядка, в котором после загрузки повторятся запросы разрешений.
  // В параллельной группе ToolCallFinished может опередить запись
  // результата на всё время ожидания разрешения соседнего вызова.
  final _unjournaledCalls = <String, acp.ToolCall>{};

  // Только уже показанные корневые дельты до записи сообщения.
  final _liveChunks = <acp.SessionUpdate>[];

  /// Вызовы, о которых клиент уже знает (`tool_call` ушёл).
  ///
  /// Цепочки вызовов потомков (D47 Т3) попадают сюда ВСЕГДА, независимо от
  /// согласия: `AcpPermissionGate` читает согласие из `ClientLink` в момент
  /// запроса, и после переподключения оно может смениться.
  final _announced = <String>{};

  /// Цепочки `toolCallId` потомков (D47 Т2); общий алгоритм с реплеем.
  final _chains = SubagentChains();

  /// Открытые вызовы потомков: цепочка вызова → префикс (цепочка вызова
  /// `agent`, чьё поддерево он составляет). Из них строится закрытие
  /// висящих вызовов (D21, D47 Т3).
  final _descendantOpen = <String, String>{};

  /// Вызовы `agent` хода (корня и вложенные, по цепочке): только их
  /// завершение закрывает поддерево.
  final _agentCalls = <String>{};

  /// Закрытые цепочки текущего хода: поздний кадр такой цепочки или кадр
  /// потомка закрытого вызова `agent` не отправляется (ядро их уже не
  /// переизлучает, D5, — это вторая защита). Очищается в начале `prompt`:
  /// id вызова `agent` может повториться в новом ходе (ветки, импорт
  /// журнала), и потомки нового вызова не должны отбрасываться.
  final _closed = <String>{};

  /// Итоги вложенных потомков по цепочке их вызова `agent`: итог внука
  /// приходит внутри обёртки ребёнка до `ToolCallFinished(agent)` (D47 Т3).
  final _nestedDone = <String, SubagentFinished>{};

  /// `markInProgress` сработал раньше, чем `tool_call` дошёл до проекции.
  final _earlyInProgress = <String>{};

  /// Ожидающие проекции `tool_call` своего вызова (запрос разрешения).
  final _awaitingAnnounce = <String, Completer<void>>{};

  /// Терминалы, встроенные в вызов, и ожидающие этого `exec`.
  final _shownTerminals = <String>{};
  final _awaitingTerminal = <String, Completer<void>>{};

  /// Клиенты независимо нумеруют терминалы. До проекции через ядро
  /// проходит локальный ключ экземпляра, включая ожидание показа (D12).
  var _nextTerminal = 0;
  final _terminals = <String, ({String id, ClientRequests owner})>{};

  String terminalCreated(String terminalId, ClientRequests requests) {
    final key = 'terminal-${++_nextTerminal}';
    _terminals[key] = (id: terminalId, owner: requests);
    return key;
  }

  String? _visibleId(String key) {
    final terminal = _terminals[key];
    if (terminal == null) return _clientEnv == null ? key : null;
    return identical(terminal.owner, _link.requests) ? terminal.id : null;
  }

  /// Событие прогресса без терминалов других соединений: у текущего клиента
  /// их нет или под тем же id идёт другая команда. `null` — кроме них
  /// показывать нечего: уходит только статус, потому что пустой `content` стёр
  /// бы у клиента уже показанное.
  ToolCallProgress? _visible(ToolCallProgress event) {
    if (!event.content.any((item) => item is ToolCallTerminal)) return event;
    final content = [
      for (final item in event.content)
        if (item is! ToolCallTerminal)
          item
        else if (_visibleId(item.terminalId) case final id?)
          ToolCallTerminal(id),
    ];
    return content.isEmpty
        ? null
        : ToolCallProgress(
            event.sessionId,
            toolCallId: event.toolCallId,
            content: content,
          );
  }

  /// Отпускает только ожидание экземпляра, чей прогресс обработан.
  Future<void> terminalShown(String terminalId) {
    if (_shownTerminals.remove(terminalId)) {
      return Future.value();
    }
    return (_awaitingTerminal[terminalId] ??= Completer<void>()).future;
  }

  bool get turnActive => _turn != null;

  /// `TurnEnded` идущего хода; ответ строится по нему, когда `prompt`
  /// вернулся.
  TurnEnded? _ended;

  /// Ядро начало ход текущего `prompt` (`TurnStarted` получен).
  ///
  /// Отличает гонку «сессию закрыли до начала хода» от сбоя идущего хода:
  /// второй остаётся в логе ошибкой, даже если сессию закрывают.
  var _turnStarted = false;

  void _finishTurn(Completer<TurnEnded> turn) {
    final ended = _ended;
    _ended = null;
    if (turn.isCompleted) {
      return;
    }
    if (ended == null) {
      final error = StateError('the turn ended without TurnEnded');
      _logTurnFailed(error, StackTrace.current);
      turn.completeError(error);
      return;
    }
    if (_turnMoved) {
      _turnMoved = false;
      _send(_turnEndedInfo(ended));
    }
    turn.complete(ended);
  }

  /// Пишется здесь, а не роутером: после `session/cancel` клиент получает
  /// `cancelled`, и до лога роутера ошибка не доходит.
  void _logTurnFailed(Object error, StackTrace stack) => _logger.log(
    LogLevel.error,
    'acp.turn.failed',
    fields: {'session_id': _id.value},
    error: error,
    stack: stack,
  );

  /// Соединение-владелец закрыто, а сессия ещё не переподключена.
  bool get detached => _detached;

  /// Засевает агрегаты usage отчётом журнала в памяти при открытии сессии
  /// `session/load` (design.md change `add-usage-ledger`, D8, Q3 (а)).
  ///
  /// Почему вместо `markLoadedFromJournal`: причина `beforeLoad` говорила, что
  /// ранние ходы в сумму не вошли; теперь они входят, и `session` снимка
  /// `load` равна `total` ответа журнала по построению
  /// ([UsageLedgerProjection]). Файл `usage.json` не читается и не пишется:
  /// засев идёт по уже открытым записям, `O(records)` без ввода-вывода (R7).
  ///
  /// Как использовать: один раз веткой `session/load`, создавшей мост, сразу
  /// после [attach]; `reattach` и мост `session/new` не засеваются. Пишет
  /// debug `acp.usage.seeded {session_id, turns, steps, duration_ms}` без
  /// токенов и денег (D12).
  Future<void> seedUsage() async {
    final started = _clock.now();
    try {
      final projection = UsageLedgerProjection.of(
        await session.usageLedgerInMemory(),
      );
      _usage.seed(projection);
      _logger.log(
        LogLevel.debug,
        'acp.usage.seeded',
        fields: {
          'session_id': _id.value,
          'turns': projection.turns,
          'steps': projection.steps,
          'duration_ms': _clock.now().difference(started).inMilliseconds,
        },
      );
    } on Object catch (error) {
      // Сбой свёртки не должен ронять `session/load`: сессия регистрируется, а
      // сумма честно помечается неполной (`beforeLoad`, откат по Migration
      // Plan). В лог — только класс исключения, без текста и путей (D15).
      _usage.beforeLoad = true;
      _logger.log(
        LogLevel.warning,
        'acp.usage.seed_failed',
        fields: {
          'session_id': _id.value,
          'error_class': error.runtimeType.toString(),
        },
      );
    }
  }

  /// Снимок `trigger: "load"` после ответа на `session/load` (D8): только если
  /// в сумме сессии есть хотя бы один шаг; объявившему `usage` его уходит
  /// очередь [_sendUsage]. Зовётся и при `reattach`: новый владелец получает
  /// текущую сумму с очередным `seq`.
  void sendLoadSnapshot() {
    if (_usage.hasSteps) {
      _sendUsage('load', _usage.loadSnapshot);
    }
  }

  /// Идущие запросы журнала по значению `rebuild`: одновременные запросы с
  /// одинаковым `rebuild` получают один результат и одну проекцию (D6).
  final _ledgerInFlight = <bool, Future<UsageLedgerResult>>{};

  /// Отчёт журнала для запроса `_codelab/session/usage/ledger` (D6): отчёт
  /// ядра (свежий файл или пересчёт), проекция в wire и `seq` моста; число
  /// ходов и шагов — для лога без повторного разбора результата.
  Future<UsageLedgerResult> usageLedgerResult({required bool rebuild}) {
    final running = _ledgerInFlight[rebuild];
    if (running != null) {
      // Запрос присоединился к идущему построению: проекцию и кодирование
      // второй раз не делаем. Запись нужна диагностике и тесту склейки, без
      // токенов, денег и подписей (D12, §16).
      _logger.log(
        LogLevel.debug,
        'acp.usage.ledger.coalesced',
        fields: {'session_id': _id.value, 'rebuild': rebuild},
      );
      return running;
    }
    return _ledgerInFlight[rebuild] = _buildLedger(rebuild).whenComplete(() {
      // Блок, а не `=> remove(...)`: `remove` вернул бы сам этот `Future`, и
      // `whenComplete` ждал бы собственного завершения.
      _ledgerInFlight.remove(rebuild);
    });
  }

  Future<UsageLedgerResult> _buildLedger(bool rebuild) async {
    final report = await session.usageLedger(rebuild: rebuild);
    final projection = UsageLedgerProjection.of(report);
    // `running`: ход сессии идёт и в журнале уже есть шаги сверх шагов
    // завершённых ходов. Сравнение по шагам, а не по ходам: ход от
    // уведомления субагента сливается в журнале с предыдущим (R2), и число
    // ходов расходится навсегда. У хода без записанных шагов последний ход
    // журнала закончен (D6).
    return (
      result: projection.result(
        sessionId: _id.value,
        seq: _usage.seq,
        running: turnActive && projection.steps > _usage.completedSteps,
      ),
      turns: projection.turns,
      steps: projection.steps,
    );
  }

  /// Подключает созданную или загруженную сессию и начинает проекцию.
  void attach(AgentSession session) {
    this.session = session;
    _knownModel = session.model;
    _id = acp.SessionId(session.id.value);
    _events = session.events.listen(_onEvent);
  }

  /// Текущий снимок `configOptions` (§13.6).
  ///
  /// Каталог — `AgentSession.models`, читается при каждой сборке: у сессии
  /// папки вне корня запуска он свой (design.md change
  /// `require-project-folder`, D21), а у сессии корня заменяется целиком
  /// перезагрузкой конфигурации (design.md change
  /// `add-config-writer-and-reload`, D8, ACP-8), поэтому снимок на момент
  /// `session/new` устарел бы.
  List<acp.SessionConfigOption> get configOptions =>
      sessionConfigOptions(session, session.models);

  /// Команды сессии для `available_commands_update` (`14-Slash Commands.md`;
  /// design.md change `add-agent-project-files`, D9).
  ///
  /// Почему здесь: и `session/new`, и реплей `session/load` публикуют один
  /// и тот же список `AgentSession.commands`, а он не меняется за жизнь
  /// сессии (D7). `input` есть только при подсказке ввода, `_meta` не
  /// добавляется. Инструменты модели в список не входят (R-07): их в
  /// `AgentSession.commands` нет.
  acp.SessionUpdate get availableCommandsUpdate =>
      acp.SessionUpdate.availableCommandsUpdate(
        availableCommands: [
          for (final command in session.commands)
            acp.AvailableCommand(
              name: command.name,
              description: command.description,
              input: switch (command.inputHint) {
                final hint? => acp.AvailableCommandInput(hint: hint),
                null => null,
              },
            ),
        ],
      );

  /// Хук `beforeToolCall` последним в цепочке (§10.7): вызов прошёл
  /// разрешения и хуки — клиент получает `in_progress` (§13.7).
  ///
  /// События сессии приходят подписчику асинхронно, а хук вызывается в
  /// цикле синхронно, поэтому `in_progress` может опередить `tool_call`
  /// своего вызова; тогда он откладывается до проекции `tool_call`.
  ///
  /// У вызова потомка `call.id` — цепочка (D48 п. 1; хук хоста у потомков
  /// даёт задача 5.3). `in_progress` цепочки уходит только клиенту с
  /// согласием `subagentToolCalls`: у остальных этого вызова нет (SUB-12),
  /// а `_announced` по цепочке ведётся для всех (D47 Т3).
  Future<Block?> markInProgress(
    ToolCall call,
    Map<String, Object?> args,
    ToolContext ctx,
  ) async {
    if (_announced.contains(call.id)) {
      if (!_descendantOpen.containsKey(call.id) || _consent) {
        _send(inProgressUpdate(call.id));
      }
    } else {
      _earlyInProgress.add(call.id);
    }
    return null;
  }

  /// Согласие текущего соединения на вызовы потомков (D47 Т3): читается из
  /// `ClientLink.capabilities` при каждом событии, а не при создании моста.
  bool get _consent => subagentToolCallsConsent(_link.capabilities);

  /// Запускает ход и ждёт его итога; ответ — по §13.8, сбой хода —
  /// `AcpRequestError` `-32603`.
  ///
  /// Сессию могут закрыть или удалить, пока запрос ждёт фоновое сжатие, смену
  /// MCP-серверов или конфигурации: хода и `TurnEnded` тогда нет. Ответ —
  /// `-32002`, как у `session/load` в той же гонке (DEL-2), а после
  /// `session/cancel` — `cancelled` (ACP-5).
  Future<acp.PromptResponse> prompt(List<ContentBlock> content) async {
    final turn = _turn = Completer<TurnEnded>();
    _turnEnded = false;
    _turnStarted = false;
    _closed.clear();
    _failure = null;
    _ended = null;
    _cancelRequested = false;
    _turnMoved = false;
    // Ход идёт в фоне: обработчик ждёт возврата prompt, а не TurnEnded, —
    // после TurnEnded сессия ещё пишет автозаголовок, и его
    // session_info_update идёт до ответа, как в фикстурах этапа 0 (D15).
    // События сессии доставлены подписчику раньше: их микрозадачи
    // поставлены до завершения prompt.
    unawaited(
      _runTurn(content, (_turnCancel = CancelTokenSource()).token).then<void>(
        (_) => _finishTurn(turn),
        onError: (Object error, StackTrace stack) {
          if (session.isClosed && !_turnStarted) {
            // Штатная гонка с закрытием, а не сбой хода.
            _logger.log(
              LogLevel.info,
              'acp.prompt.rejected',
              fields: {'session_id': _id.value, 'reason': 'sessionClosed'},
            );
          } else {
            _logTurnFailed(error, stack);
          }
          if (!turn.isCompleted) {
            turn.completeError(error, stack);
          }
        },
      ),
    );
    try {
      final TurnEnded ended;
      try {
        ended = await turn.future;
      } on Object {
        if (_cancelRequested) {
          return const acp.PromptResponse(stopReason: acp.StopReason.cancelled);
        }
        if (session.isClosed && !_turnStarted) {
          throw AcpRequestError.notFound('Session not found: ${_id.value}');
        }
        rethrow;
      }
      return turnResponse(
        ended,
        failure: _failure,
        cancelRequested: _cancelRequested,
      );
    } finally {
      _turn = null;
      // Кадры смены режима, придержанные клиентским запросом, уходят до
      // ответа на `session/prompt` (ACP-3).
      if (_heldConfigUpdates.isNotEmpty) {
        await _configQueue;
      }
    }
  }

  /// Дожидается смен конфигурации, присланных клиентом раньше запроса, и
  /// отдаёт промпт ядру.
  ///
  /// Почему: ядро ждёт только смены, которые до него дошли, а вторая и
  /// следующие стоят в [_configQueue]. Без ожидания первый шаг пошёл бы по
  /// прежнему, возможно более мягкому режиму (design.md change
  /// `apply-agent-mode-atomically`, D4). [_turn] и токен к этому времени уже
  /// созданы, поэтому `turnActive` и `session/cancel` действуют и здесь.
  /// Смены, пришедшие во время ожидания, — уже после запроса; ждёт ли их ход,
  /// решает ядро.
  Future<void> _runTurn(List<ContentBlock> content, CancelToken cancel) async {
    if (_queuedChanges > 0) {
      await _configQueue;
    }
    // Заметку могла оставить смена, которой мы только что дождались.
    if (_effortNote case final note?) {
      _effortNote = null;
      _send(
        acp.SessionUpdate.agentMessageChunk(
          content: acp.ContentBlock.text(text: note),
        ),
      );
    }
    await session.prompt(content, cancel: cancel);
  }

  /// Завершается вместе с идущим ходом; без хода — сразу.
  Future<void> get idle async {
    final turn = _turn;
    if (turn != null) {
      await turn.future.then<void>((_) {}, onError: (Object _) {});
    }
  }

  /// `session/cancel` (§13.7): токен хода, ожидающие разрешения (через
  /// токен), `fs/*` и терминалы. `false` — хода нет.
  bool cancel() {
    if (_turn == null) {
      return false;
    }
    _cancelRequested = true;
    _turnCancel?.cancel();
    unawaited(session.cancel());
    _clientEnv?.abortPending();
    return true;
  }

  /// Ставит запрос смены конфигурации в очередь моста (design.md change
  /// `add-agent-project-files`, D12).
  ///
  /// Почему: запросы `session/set_config_option` и `session/set_mode`
  /// обрабатываются параллельно, а эхо `ModeChanged` своего запроса надо
  /// отличать от чужого. Очередь даёт не больше одного клиентского запроса
  /// смены за раз: эхо однозначно принадлежит ему, на каждый запрос —
  /// ровно один ответ, итог сессии — результат последнего запроса.
  /// Ошибка запроса (`-32602`, сбой ядра) очередь не останавливает.
  Future<T> _queued<T>(Future<T> Function() operation) {
    final done = _configQueue.then<T>((_) => operation());
    _queuedChanges++;
    void finish() => _queuedChanges--;
    _configQueue = done.then<void>(
      (_) => finish(),
      onError: (Object _) => finish(),
    );
    return done;
  }

  /// Хвост очереди запросов смены конфигурации (D12).
  var _configQueue = Future<void>.value();

  /// Число запросов смены, ещё не законченных в [_configQueue].
  var _queuedChanges = 0;

  /// Идёт клиентский запрос смены: `ModeChanged` с `changeId` — его эхо.
  var _clientChangeActive = false;

  /// `changeId` эхо, уже пришедших в проекцию во время запроса (эхо может
  /// опередить завершение `await` вызова ядра).
  final _echoedChanges = <int>{};

  /// Ожидание эха режима с данным `changeId`.
  final _echoWaiters = <int, Completer<void>>{};

  /// `config_option_update` смен режима, пришедших во время клиентского
  /// запроса, по `changeId`.
  ///
  /// Почему: `changeId` своего вызова клиентский запрос узнаёт только после
  /// возврата ядра, а `ModeChanged` встроенной команды (`/mode`) может прийти
  /// раньше и тоже несёт `changeId`. Подавлять нужно только эхо запроса
  /// (ACP-11), поэтому кадры держатся до `result.changeId`: чужие уходят
  /// клиенту при завершении запроса, эхо — отбрасывается. Гонка редкая;
  /// цена — кадр команды приходит позже её текста, но до ответа на
  /// `session/prompt` (ACP-3, см. [prompt]).
  final _heldConfigUpdates = <int, acp.SessionUpdate>{};

  /// Выполняет смену ядра под очередью; если вызов изменил режим, ждёт его
  /// эха (`current_mode_update` уже в очереди кадров), чтобы ответ встал
  /// после него. `config_option_update` на эхо запроса не шлётся (ACP-11).
  Future<void> _clientChange(Future<ConfigChangeResult> Function() change) =>
      _queued(() async {
        _clientChangeActive = true;
        _echoedChanges.clear();
        int? ownChangeId;
        try {
          final result = await change();
          ownChangeId = result.changeId;
          if (result.mode != null &&
              !_echoedChanges.contains(result.changeId)) {
            await (_echoWaiters[result.changeId] = Completer<void>()).future;
          }
        } on Object {
          // Смена могла подействовать, но не записаться в журнал: тогда
          // `ModeChanged` уже опубликован, а `changeId` ядро не вернуло. Один
          // оборот цикла событий доставляет его в проекцию, и клиент видит
          // настоящий режим до ответа с ошибкой (design.md change
          // `persist-mode-after-journal-failure`, D2).
          await Future<void>(() {});
          rethrow;
        } finally {
          // Эхо запроса (`ownChangeId`) отбрасывается, кадры чужих смен —
          // например, `/mode` во время запроса — уходят клиенту. При ошибке
          // `ownChangeId` нет, и кадр своей смены тоже уходит: ответ с ошибкой
          // опций не несёт.
          for (final MapEntry(key: id, value: update)
              in _heldConfigUpdates.entries) {
            if (id != ownChangeId) {
              _send(update);
            }
          }
          _heldConfigUpdates.clear();
          _clientChangeActive = false;
          _echoedChanges.clear();
          _echoWaiters.clear();
        }
      });

  /// Режим по запросу клиента: `current_mode_update` без дублирующего
  /// `config_option_update` (§13.6, шаг 4); возвращается, когда уведомление
  /// уже в очереди — ответ встанет после него.
  Future<void> setMode(ModeId mode) =>
      _clientChange(() => session.setMode(mode));

  /// Агент по запросу клиента (D12): `current_mode_update` уходит, только
  /// если вызов изменил режим (режим определения мягче режима конфигурации
  /// не применяется), и до ответа; `config_option_update` не дублирует
  /// ответ (ACP-11). Смена модели агентом ставит ту же заметку §2.12.3, что
  /// [setModel]. Неизвестное имя отсекает вызывающий по `session.agents` до
  /// любых изменений.
  Future<void> setAgent(String name) => _clientChange(() async {
    final before = session.model;
    try {
      return await session.setAgent(name);
    } finally {
      // И при ошибке: модель могла смениться, а не записаться только журнал.
      _noteEffort(before);
    }
  });

  /// Модель по запросу клиента; смена на модель без рассуждения оставляет
  /// заметку для следующего хода (§2.12.3).
  Future<void> setModel(ModelId id) => _clientChange(() async {
    final before = session.model;
    final result = await session.setModel(id);
    _noteEffort(before);
    return result;
  });

  /// Уровень рассуждения по запросу клиента — под той же очередью, чтобы
  /// ответ видел снимок после своей смены (D12).
  Future<void> setEffort(ReasoningEffort effort) =>
      _queued(() => session.setEffort(effort));

  /// Заметка §2.12.3: переход с модели с рассуждением на модель без него —
  /// заметка первым `agent_message_chunk` следующего хода; переход на модель
  /// с рассуждением её снимает.
  void _noteEffort(ModelRef before) {
    final after = _knownModel = session.model;
    if (before.supportsReasoning && !after.supportsReasoning) {
      _effortNote =
          'Reasoning effort is not supported by '
          '${after.provider}/${after.id}; the setting is kept and applies '
          'again after switching to a model with reasoning.';
    } else if (after.supportsReasoning) {
      _effortNote = null;
    }
  }

  /// Отдаёт кадры `session/load` до ответа через [emit]: история и хвост
  /// (§13.5, шаги 5–6).
  ///
  /// Клиенту с согласием `subagentToolCalls` история — `session.replayTree()`
  /// с вызовами потомков, клиенту без согласия — прежний синхронный
  /// `session.replay()`, журналы потомков не читаются (D47 Т6). Пока читаются
  /// журналы и пока [emit] отдаёт кадры, кадры живого хода (переподключение
  /// идущего хода) придерживаются и уходят после кадров реплея: живой кадр не
  /// опережает реплей (ACP-3, AGENTS.md §9).
  ///
  /// Почему один метод: двухшаговый «кадры, затем `finishReplay`» оставлял
  /// сессию молчащей при исключении между шагами, а реплеи двух соединений
  /// одного моста перекрывались, и конец первого отпускал буфер второго.
  /// Теперь буфер держит счётчик [_replayHolds]: он отпускается в `finally`
  /// последнего реплея текущей привязки, на любом пути, включая ошибки [emit].
  Future<void> replayInto(void Function(acp.SessionUpdate update) emit) async {
    final generation = _generation;
    final tree = _consent;
    // Новый владелец наследует очередь, в том числе без согласия на дерево.
    final held = tree || _replayHeld != null;
    if (held) {
      _replayHeld ??= [];
      _replayHolds++;
    }
    try {
      // Снимок до await. Новые события за время чтения получим из held.
      final heldAtSnapshot = _replayHeld?.length ?? 0;
      final chunks = _liveChunks.toList();
      final open = Map.of(_unjournaledCalls);
      final events = tree
          ? await session.replayTree()
          : session.replay().toList();
      if (generation != _generation) return;
      final plan = events.whereType<TaskListChanged>().lastOrNull;
      final title = events.whereType<SessionTitleChanged>().lastOrNull;
      final backgrounds = _replayBackgrounds(events, open.keys);
      final frames = [
        ...replayUpdates(
          events,
          paths: paths,
          backgrounds: backgrounds.labels,
          terminalResults: backgrounds.terminalResults,
        ),
        ...chunks,
        for (final MapEntry(key: id, value: call) in open.entries)
          acp.SessionUpdate.toolCall(
            toolCall: call.copyWith(
              meta: withBackgroundMeta(call.meta, backgrounds.labels[id]),
              content: switch (backgrounds.terminalResults[id]) {
                final String result => [
                  ...?call.content,
                  acp.ToolCallContent.content(
                    content: acp.ContentBlock.text(text: result),
                  ),
                ],
                null => call.content,
              },
            ),
          ),
        if (plan != null)
          ...projectEvent(
            plan,
            configOptions: () => configOptions,
            replay: true,
          ),
        acp.SessionUpdate.currentModeUpdate(
          currentModeId: acp.SessionModeId(session.mode.value),
        ),
        acp.SessionUpdate.configOptionUpdate(configOptions: configOptions),
        // Список команд шаблонов на прежнем месте последовательности (D9).
        availableCommandsUpdate,
        if (title != null)
          acp.SessionUpdate.sessionInfoUpdate(
            title: title.title,
            updatedAt: formatJournalTime(title.updatedAt),
          ),
      ];
      frames.forEach(emit);
      // Только успешно отправленный снимок заменяет дельты в очереди.
      // Перекрытые чтения могут завершиться в обратном порядке.
      if (generation == _generation && heldAtSnapshot > _replayedPrefix) {
        _replayedPrefix = heldAtSnapshot;
        _replayedCalls = {
          for (final frame in frames.whereType<acp.ToolCallSessionUpdate>())
            frame.toolCall.toolCallId: frame.toolCall.status,
        };
      }
    } finally {
      if (held && generation == _generation && --_replayHolds == 0) {
        _releaseReplayHeld();
      }
    }
  }

  /// Метки задач для реплея (D14): `toolCallId` вызова `exec` → `{jobId, kind,
  /// state}` по последней записи `job` журнала. Только клиенту с согласием
  /// `background`; без него карта пуста и журнал `job` не читается.
  ({
    Map<String, Map<String, Object?>> labels,
    Map<String, String> terminalResults,
  })
  _replayBackgrounds(Iterable<AgentEvent> events, Iterable<String> openIds) {
    if (!_backgroundAgreed) {
      return (labels: const {}, terminalResults: const {});
    }
    // toolCallId может повторяться в разных ходах и ветках. При
    // неоднозначности не приписываем чужие вывод и кнопку остановки.
    final calls = openIds.toSet();
    final ambiguous = <String>{};
    for (final start in events.whereType<ToolCallStarted>()) {
      if (!calls.add(start.toolCallId)) ambiguous.add(start.toolCallId);
    }
    final labels = <String, Map<String, Object?>>{};
    final terminalResults = <String, String>{};
    for (final record in session.jobRecords) {
      if (!calls.contains(record.toolCallId) ||
          ambiguous.contains(record.toolCallId)) {
        continue;
      }
      if (labels.containsKey(record.toolCallId)) {
        ambiguous.add(record.toolCallId);
        labels.remove(record.toolCallId);
        terminalResults.remove(record.toolCallId);
        continue;
      }
      labels[record.toolCallId] = backgroundLabel(
        jobId: record.jobId,
        kind: record.kind,
        state: record.status,
      );
      if (record.kind == 'terminal' && record.status != 'running') {
        terminalResults[record.toolCallId] = _terminalResult(record);
      }
    }
    // Запоминаем, чьи метки отданы этому соединению: по ним догон решает, чей
    // вывод уже можно слать (см. [startBackgroundCatchUp]).
    _replayedLabelCalls = labels.keys.toSet();
    return (labels: labels, terminalResults: terminalResults);
  }

  // Старый terminalId нельзя привязать к новому соединению. Передаём
  // итог как текст результата exec, без terminal/* и без сдвига job_output.
  String _terminalResult(JobRecord record) {
    final status = [
      '[${record.jobId} ${record.status}',
      if (record.exitCode case final code?) 'exit code $code',
      ?record.signal,
    ].join(', ');
    final jobs = session.backgroundJobs;
    final job = jobs?.lookup(record.jobId);
    if (jobs == null ||
        job == null ||
        job.toolCallId != record.toolCallId ||
        job.kind != BackgroundEnvKind.terminal ||
        job.state.wire != record.status) {
      return '$status, output unavailable]';
    }
    final tail = jobs.slice(
      job.id,
      from: job.outputBytes - backgroundOutputMaxBytes,
      maxBytes: backgroundOutputMaxBytes,
    );
    final clipped = tail.from > 0 || tail.gaps.isNotEmpty;
    // Desktop показывает последние строки блока. Итог должен оставаться
    // виден даже у команды с большим объёмом вывода.
    return [
      if (tail.text.isNotEmpty) tail.text.trimRight(),
      '$status${clipped ? ', output truncated' : ''}]',
    ].join('\n');
  }

  /// `toolCallId` вызовов, метку которых последний реплей отдал клиенту.
  Set<String> _replayedLabelCalls = const {};

  /// Кадры живого хода, придержанные на время реплея дерева (D47 Т6).
  ///
  /// Хранит и `session/update`, и `_codelab/session/usage`: снимок не должен
  /// опережать кадры реплея и меняться местами с кадрами хода (D18 Т5).
  List<void Function()>? _replayHeld;

  /// Число реплеев, удерживающих очередь в текущем поколении.
  var _replayHolds = 0;

  // До этой позиции снимок покрывает дельты корня и состояния карточек.
  var _replayedPrefix = 0;

  // Карточки, действительно переданные получателю вместе со снимком.
  Map<acp.ToolCallId, acp.ToolCallStatus> _replayedCalls = const {};

  /// Придержанные кадры живого хода уходят в порядке прихода.
  void _releaseReplayHeld() {
    final held = _replayHeld;
    _replayHeld = null;
    try {
      for (final frame in held ?? const <void Function()>[]) {
        frame();
      }
    } finally {
      _replayedPrefix = 0;
      _replayedCalls = const {};
    }
  }

  /// Соединение-владелец закрыто (§13.10, «Отсоединение»): кадры больше
  /// некуда отправлять, ход ждёт переподключения [grace], затем
  /// отменяется. Без хода сессия просто ждёт следующего `session/load`.
  ///
  /// Повторный вызов ничего не делает: после [loadFailed] владелец ещё жив, и
  /// его закрытие завело бы второй таймер, который никто не отменит.
  void detach(Duration grace) {
    if (_detached) {
      return;
    }
    _detached = true;
    _loading = false;
    // События остаются в журнале, реплей отдаст их новому соединению.
    sink = (_) {};
    usageSink = (_) {};
    // Поток вывода — только наблюдение: курсоры соединения выбрасываются,
    // задачи не трогаются (D14).
    _background?.reset();
    if (_turn == null) {
      return;
    }
    _logger.log(
      LogLevel.info,
      'acp.session.detached',
      fields: {'session_id': _id.value, 'grace_ms': grace.inMilliseconds},
    );
    if (grace == Duration.zero) {
      _expire();
      return;
    }
    _grace = _clock.timer(grace, _expire);
  }

  /// Новое соединение загружает сессию (§13.5, шаг 3): запросы, очередь и
  /// возможности клиента — его. Возвращает `true`, если это
  /// переподключение идущего хода.
  bool reattach({
    required Object owner,
    required ClientRequests requests,
    required acp.ClientCapabilities capabilities,
    required SessionUpdateSink sink,
    required SessionFrameSink usageSink,
  }) {
    // Старые чтения больше не удерживают и не выпускают живые кадры.
    _generation++;
    _replayHolds = 0;
    final moved = _detached && _turn != null;
    _grace?.cancel();
    _grace = null;
    _detached = false;
    // Не только при `moved`: если ход закончился, пока прежний клиент загружал
    // сессию, тот уже не вызовет `resume`, и вопрос следующего хода висел бы.
    _loading = moved;
    if (!identical(this.owner, owner)) {
      _logger.log(
        LogLevel.warning,
        'acp.session.owner_changed',
        fields: {'session_id': _id.value},
      );
    }
    this.owner = owner;
    this.sink = sink;
    this.usageSink = usageSink;
    _link
      ..requests = requests
      ..capabilities = capabilities;
    // Поток прежнего соединения не переносится: догон строит курсоры заново
    // после ответа на `session/load` (D14, «Двойной подписки нет»).
    _background?.reset();
    if (moved) {
      _turnMoved = true;
      _logger.log(
        LogLevel.info,
        'acp.session.reconnected',
        fields: {'session_id': _id.value},
      );
    }
    return moved;
  }

  /// Для `AcpPermissionGate`: завершается, когда `tool_call` вызова уже в
  /// очереди. События сессии приходят подписчику асинхронно, а вопрос
  /// политики может быть готов раньше (§13.7, «Статусы вызова»).
  Future<void> announced(String toolCallId) {
    if (_announced.contains(toolCallId)) {
      return Future.value();
    }
    return (_awaitingAnnounce[toolCallId] ??= Completer<void>()).future;
  }

  /// `session/load`, подхвативший идущий ход, завершился ошибкой: сессия
  /// снова ждёт переподключения [grace].
  ///
  /// Почему не просто [detach]: соединение живо, и запросы хода уходили бы
  /// клиенту, который сессию не получил. [disconnected] — уже закрытые
  /// запросы: ход видит то же, что при обычном разрыве. Если ход успел
  /// закончиться, ждать нечего.
  void loadFailed(Duration grace, {required ClientRequests disconnected}) {
    _loading = false;
    if (_turn == null) {
      return;
    }
    _link.requests = disconnected;
    detach(grace);
  }

  /// После ответа `session/load`: ожидающие разрешения уходят новому
  /// соединению с новым id и тем же `toolCallId` (§13.5, шаг 8; PERM-4).
  void resume() {
    _loading = false;
    final reconnected = _reconnected;
    _reconnected = null;
    reconnected?.complete();
  }

  /// Для `AcpPermissionGate` перед каждой отправкой вопроса: ждёт, пока у
  /// сессии появится клиент, получивший ответ на `session/load`. `true` —
  /// можно спрашивать; `false` — ход отменён (в том числе по grace) или
  /// соединение владельца закрыто: повтор по нему зациклился бы.
  ///
  /// Почему до отправки, а не только после разрыва: вопрос, возникший во
  /// время загрузки, ушёл бы клиенту, который может её не закончить, и тот
  /// решал бы за следующего (change `handle-late-terminal-create`, D11).
  Future<bool> waitForReconnect(CancelToken cancel) async {
    while (!cancel.isCancelled && (_detached || _loading)) {
      final reconnected = _reconnected ??= Completer<void>();
      await Future.any([reconnected.future, cancel.onCancel]);
    }
    return !cancel.isCancelled && !_link.requests.isDisconnected;
  }

  Future<void> close() async {
    _grace?.cancel();
    // Закрытие сессии останавливает задачи, и `JobSettled` не должен породить
    // кадры в закрывающееся соединение.
    _background?.dispose();
    try {
      await session.close();
    } finally {
      // Мост закрыт и при сбое журнала: событий он больше не проецирует.
      await _events?.cancel();
    }
  }

  /// Снимает мост, чья сессия уже закрыта и удалена рантаймом
  /// (`AgentRuntime.deleteSession`; design.md change
  /// `add-session-management-actions`, D5).
  ///
  /// Почему не [close]: рантайм закрыл сессию до удаления файлов, а повторное
  /// `session.close()` после стирания не должно трогать хранилище. Остаётся
  /// отменить таймер ожидания переподключения и подписку на события.
  Future<void> release() async {
    _grace?.cancel();
    _background?.dispose();
    await _events?.cancel();
  }

  void _expire() {
    if (!_detached) {
      return;
    }
    _logger.log(
      LogLevel.info,
      'acp.session.grace_expired',
      fields: {'session_id': _id.value},
    );
    cancel();
  }

  /// Итоги детей по `toolCallId` вызова `agent` до его `ToolCallFinished`.
  final _subagentDone = <String, SubagentFinished>{};

  /// Терминалы, встроенные в вызовы верхнего уровня хода, по id вызова в
  /// порядке встраивания, и вызовы, запустившие фоновую задачу
  /// (design.md change `add-background-jobs`, D15.5): финальное
  /// `tool_call_update` обязано повторить блоки терминала, иначе `content`
  /// заменит их и клиент потеряет живой вывод.
  ///
  /// Фоновым вызов признаётся по событию ядра `JobStarted` (`job.toolCallId`),
  /// а не по сырому `run_in_background` во входе: в сессии без фонового режима
  /// `exec` с этим ключом выполняется обычным, и блока терминала в финальном
  /// кадре быть не должно. Порядок надёжен: `ToolCallProgress` (во время
  /// `spawn`) → `JobStarted` → `ToolCallFinished` идут одной очередью событий
  /// агента. Потомки в учёте не участвуют: у дочерних сессий фона нет (JOB-10).
  final _backgroundCalls = <String>{};

  /// Локальные ключи в порядке встраивания, до финального кадра.
  final _callTerminals = <String, Set<String>>{};

  /// Задачи, запущенные вызовами этого хода, по `toolCallId`: из них строится
  /// метка `_meta.codelab.background` финального кадра вызова (D14).
  final _jobsByCall = <String, JobSnapshot>{};

  /// Отправитель потока вывода задач `local` (D14); создаётся при первой
  /// задаче или на догоне, а не при [attach]: у сессий без фона и у двойников
  /// сессии `backgroundJobs` не читается.
  BackgroundOutputSender? _background;

  /// Согласие текущего соединения на расширение `background` (D14): читается
  /// из `ClientLink.capabilities` в момент события, а не при создании моста.
  bool get _backgroundAgreed => backgroundConsent(_link.capabilities);

  BackgroundOutputSender? get _backgroundSender {
    final existing = _background;
    if (existing != null) {
      return existing;
    }
    final jobs = session.backgroundJobs;
    if (jobs == null) {
      return null;
    }
    return _background = BackgroundOutputSender(
      jobs: jobs,
      clock: _clock,
      sessionId: _id.value,
      send: _sendBackground,
      isActive: () => !_detached && _backgroundAgreed,
      logger: _logger,
    );
  }

  /// Догон вывода фоновых задач после ответа на `session/load` (D14): вызывает
  /// соединение из `after` ответа, когда реплей и ответ уже в очереди. Клиенту
  /// без согласия и отсоединённой сессии ничего не уходит.
  ///
  /// Возвращает число задач в догоне. Задача, запущенная при соединении без
  /// согласия (метка тогда не уходила), вооружается по записи журнала: реплей
  /// этого соединения отдал её метку ([_replayedLabelCalls]), значит клиент
  /// сопоставит `output` с вызовом. Выбрано вместо «вооружать всё local»:
  /// задача без записи `job` меткой не снабжена, и вывод без метки нарушил бы
  /// ACP-3.
  int startBackgroundCatchUp() {
    if (_detached || !_backgroundAgreed) {
      return 0;
    }
    return _backgroundSender?.catchUp(replayedCalls: _replayedLabelCalls) ?? 0;
  }

  /// Останавливает задачу [jobId] по просьбе пользователя (`_codelab/
  /// background/kill`, D14): `JobKillReason.user` для задач обеих моделей.
  ///
  /// `jobId` не из задач сессии в памяти менеджера (в том числе известный
  /// только по журналу и забытый менеджером после 32 более поздних
  /// завершений, design.md `bound-background-job-memory`, D4/Q3) — `-32602` с
  /// `data.codelab.reason: "unknownJob"`. Повтор и завершённая задача, которую
  /// менеджер ещё держит в памяти, дают итоговый снимок без действий.
  Future<JobSnapshot> stopBackgroundJob(String jobId) async {
    final jobs = session.backgroundJobs;
    if (jobs == null || jobs.list().every((job) => job.id != jobId)) {
      throw const AcpRequestError.invalidParams(
        'unknown background job',
        data: {
          'codelab': {'reason': 'unknownJob'},
        },
      );
    }
    // `exit` остановленной задачи уходит после ответа на запрос: удержание
    // снимает [releaseBackgroundExit] после того, как ответ поставлен в очередь.
    _background?.holdExit();
    try {
      return await jobs.stopByUser(jobId);
    } on Object {
      releaseBackgroundExit();
      rethrow;
    }
  }

  /// Снимает удержание `exit`, взятое [stopBackgroundJob].
  void releaseBackgroundExit() => _background?.releaseExit();

  void _rememberTerminals(String call, List<ToolCallContent> content) {
    final known = _callTerminals[call] ??= {};
    for (final item in content.whereType<ToolCallTerminal>()) {
      known.add(item.terminalId);
    }
    if (known.isEmpty) {
      _callTerminals.remove(call);
    }
  }

  /// Терминалы фонового вызова к его финальному кадру; запись вызова
  /// забывается, у непомеченного вызова список пуст (D15.5). Терминалы
  /// прежнего соединения не повторяются (D12).
  List<String> _takeTerminals(String call) {
    final terminals = _callTerminals.remove(call);
    if (!_backgroundCalls.remove(call) || terminals == null) {
      return const [];
    }
    return [for (final key in terminals) ?_visibleId(key)];
  }

  void _onEvent(AgentEvent event) {
    if (event is SubagentActivity) {
      _onActivity(event);
      return;
    }
    switch (event) {
      case MessageStarted(message: AssistantMessage()) ||
          MessageEnded(message: AssistantMessage()):
        _liveChunks.clear();
      case MessageEnded(message: ToolResultMessage(:final toolCallId)):
        _unjournaledCalls.remove(toolCallId);
      case AgentError(retrying: false):
        _failure = event;
      case ToolCallStarted(:final toolCallId, :final tool, :final subagent):
        _announced.add(toolCallId);
        if (tool == 'agent' || subagent != null) {
          _agentCalls.add(toolCallId);
        }
      case JobStarted(:final job):
        // Признак фонового вызова (D15.5); `JobStarted` не проецируется.
        _backgroundCalls.add(job.toolCallId);
        _jobsByCall[job.toolCallId] = job;
        _backgroundSender?.started(job);
      case JobSettled(:final job):
        // Итог задачи: `exit` потока уходит после её последнего `output`.
        _background?.settled(job);
      case ToolCallFinished(:final toolCallId):
        // Висящие вызовы поддерева закрываются до итога самого вызова
        // `agent` (D21, D47 Т3).
        _closeSubtree(toolCallId);
      case _:
    }
    // Возможное эхо клиентского запроса: решение, чьё это `changeId`,
    // принимает `_clientChange` по результату вызова ядра.
    final maybeEcho =
        event is ModeChanged && event.changeId != null && _clientChangeActive;
    // Метка задачи на финальном кадре вызова, запустившего её (D14): только
    // клиенту с согласием; согласие читается в момент события.
    final labeledJob = event is ToolCallFinished
        ? _jobsByCall.remove(event.toolCallId)
        : null;
    final label = labeledJob != null && _backgroundAgreed
        ? backgroundLabel(jobId: labeledJob.id, kind: labeledJob.kind.name)
        : null;
    // Итог ребёнка приходит до `ToolCallFinished(agent)` (SUB-10): запомнить
    // по вызову и выложить в финальном обновлении (D24).
    if (event is SubagentFinished) {
      _subagentDone[event.parentToolCallId] = event;
    }
    // Кадр `archived` уходит только клиенту с согласием `sessionActions`:
    // стороннему клиенту новый `session_info_update` не нужен
    // (`15-Extensibility.md`; agent-acp-server, «Расширения
    // _codelab/session/*»). Согласие читается в момент события.
    final skipArchived =
        event is SessionArchivedChanged &&
        !sessionActionsConsent(_link.capabilities);
    final shown = event is ToolCallProgress ? _visible(event) : event;
    for (final update
        in skipArchived
            ? const <acp.SessionUpdate>[]
            : shown == null
            ? [inProgressUpdate((event as ToolCallProgress).toolCallId)]
            : projectEvent(
                shown,
                configOptions: () => configOptions,
                paths: paths,
                subagentResult: event is ToolCallFinished
                    ? _subagentDone.remove(event.toolCallId)
                    : null,
                embeddedTerminals: event is ToolCallFinished
                    ? _takeTerminals(event.toolCallId)
                    : const [],
                background: label,
              )) {
      if (event is MessageDelta || event is ThoughtDelta) {
        _liveChunks.add(update);
      }
      if (event is ToolCallFinished &&
          update is acp.ToolCallUpdateSessionUpdate) {
        final call = _unjournaledCalls[event.toolCallId];
        final result = update.toolCallUpdate;
        if (call != null) {
          _unjournaledCalls[event.toolCallId] = call.copyWith(
            status: result.status ?? call.status,
            content: result.content
                ?.where((item) => !_isTerminal(item))
                .toList(),
            // Метка background принадлежит соединению. При повторной
            // загрузке получим её и актуальный статус из записи job.
            meta: labeledJob == null
                ? result.meta ?? call.meta
                : finishedMeta(event),
          );
        }
      }
      if (event is ToolCallStarted && update is acp.ToolCallSessionUpdate) {
        _unjournaledCalls[event.toolCallId] = update.toolCall;
      }
      if (maybeEcho && update is acp.ConfigOptionUpdate) {
        _heldConfigUpdates[event.changeId!] = update;
        continue;
      }
      _send(update, rootDelta: event is MessageDelta || event is ThoughtDelta);
    }
    if (label != null) {
      // Кадр с меткой уже в очереди (или придержан реплеем в том же порядке):
      // вывод задачи `local` идёт только после него (ACP-3, D14).
      _background?.arm(labeledJob!.id);
    }
    switch (event) {
      case ModeChanged(:final changeId?) when maybeEcho:
        _echoedChanges.add(changeId);
        _echoWaiters.remove(changeId)?.complete();
      case ModelOptionsChanged():
        // Модель могла смениться командой `/model` (agent-slash-commands,
        // правила `effort` §13.6, п. 1); при перезагрузке каталога модель
        // прежняя, и заметка не меняется.
        _noteEffort(_knownModel);
      case ToolCallStarted(:final toolCallId):
        _awaitingAnnounce.remove(toolCallId)?.complete();
        if (_earlyInProgress.remove(toolCallId)) {
          _send(inProgressUpdate(toolCallId));
        }
      case ToolCallProgress(:final toolCallId, :final content):
        _terminalsShown(content);
        _rememberTerminals(toolCallId, content);
      case ToolCallFinished(:final toolCallId):
        _announced.remove(toolCallId);
        if (_agentCalls.remove(toolCallId)) {
          // Поздние кадры потомков этого вызова `agent` отсекаются.
          _closed.add(toolCallId);
        }
      case TurnStarted(:final turnId):
        _turnStarted = true;
        _usage.turnStarted(turnId);
      case StepEnded():
        // Снимок `step` — только если шаг учтён: шаг вне хода кадра не даёт
        // и `seq` не тратит, как `TurnEnded` ниже (AGENTS.md §9).
        if (_usage.stepEnded(event)) {
          _sendUsage('step', _usage.stepSnapshot);
        }
      case ContextCompacted(:final tokensAfter, :final usage, :final model):
        // Usage суммаризатора входит в сумму сессии до построения снимка, но
        // не в ход (D4, Q6 (а)); цена — по каталогу сессии (Q4).
        if (usage != null) {
          _usage.summarizerEnded(
            usage,
            priced:
                model != null &&
                session.models.resolve(ModelId(model))?.cost != null,
          );
        }
        _sendUsage(
          'compaction',
          (sessionId) => _usage.compactionSnapshot(sessionId, tokensAfter),
        );
      case CompactionDiscarded(:final tokensBefore, :final usage, :final model):
        // Проход отброшен (CMP-10, CMP-12), но суммаризатор оплачен: usage
        // входит в сумму сессии, а не хода, по тому же правилу цены, что у
        // `ContextCompacted` (D5 change `fix-discarded-compaction-usage`).
        // Снимок уходит всегда, когда пришло событие, даже при нулевом usage;
        // кадров `session/update` событие не даёт. Реплей события не
        // эмитит: после загрузки сумму даёт засев журналом (D2, D3).
        _usage.summarizerEnded(
          usage,
          priced: session.models.resolve(ModelId(model))?.cost != null,
        );
        _sendUsage(
          'compactionDiscarded',
          (sessionId) =>
              _usage.compactionDiscardedSnapshot(sessionId, tokensBefore),
        );
      case TurnEnded():
        // Снимок `turn` строится из `TurnEnded` и уходит до `_finishTurn`:
        // ответ `session/prompt` (в том числе `-32603`) и `session_info_update`
        // перенесённого хода идут после него (D7, D18 Т5, ACP-3). Ход без
        // шагов (`/status`) снимка не даёт (D4 п. 5).
        if (_usage.turnEnded(event)) {
          _sendUsage('turn', _usage.turnSnapshot);
        }
        // Ожидающие объявления вызова не переживают ход: вызов уже не будет
        // объявлен. Ошибка `CancelledException` превращается шлюзом в
        // решение `cancelled`, а не в отправку запроса по завершённому ходу.
        for (final waiting in _awaitingAnnounce.values) {
          waiting.completeError(const CancelledException('turn ended'));
        }
        _awaitingAnnounce.clear();
        _announced.clear();
        _liveChunks.clear();
        _unjournaledCalls.clear();
        _earlyInProgress.clear();
        _chains.clear();
        _descendantOpen.clear();
        _agentCalls.clear();
        _nestedDone.clear();
        for (final waiting in _awaitingTerminal.values) {
          waiting.completeError(const CancelledException('turn ended'));
        }
        _awaitingTerminal.clear();
        _shownTerminals.clear();
        _backgroundCalls.clear();
        _callTerminals.clear();
        _terminals.clear();
        _jobsByCall.clear();
        // `_closed` держится до начала следующего `prompt` (там он очищается):
        // поздний кадр закрытой цепочки отсекается и им, и признаком
        // `_turnEnded`.
        _turnEnded = true;
        _ended = event;
      case _:
    }
  }

  /// Терминалы, встроенные в вызов: освобождают ожидающий `exec` (корня или
  /// потомка; независимо от согласия клиента, дефект D47 Т4).
  void _terminalsShown(List<ToolCallContent> content) {
    for (final item in content.whereType<ToolCallTerminal>()) {
      final waiting = _awaitingTerminal.remove(item.terminalId);
      if (waiting == null) {
        _shownTerminals.add(item.terminalId);
      } else {
        waiting.complete();
      }
    }
  }

  /// Событие потомка (`SubagentActivity`) по цепочке (D47 Т2, Т3).
  ///
  /// Состояние моста — `_announced`, терминалы, открытые вызовы — ведётся
  /// для всех клиентов: gate читает согласие в момент запроса, а `exec`
  /// потомка ждёт `terminalShown`. Кадры уходят только клиенту с согласием
  /// `subagentToolCalls` (SUB-12).
  void _onActivity(SubagentActivity activity) {
    // Терминал потомка освобождает ожидающий `exec` до любых отсевов: кадр
    // могут отбросить (закрытая цепочка, неизвестный предок), а `exec`
    // потомка ждёт `terminalShown` и держит терминал клиента (D47 Т4).
    if (activity.event case ToolCallProgress(:final content)) {
      _terminalsShown(content);
    }
    if (_turnEnded) {
      // Поздний кадр потомка после конца хода: ядро его уже не ждёт (D5).
      return;
    }
    final prefix = _chains.prefixOf(activity);
    if (prefix == null) {
      // Так быть не должно: события ребёнка приходят раньше событий внука.
      // Молча терять вызов или слать кадр с неверной цепочкой нельзя.
      _logger.log(
        LogLevel.warning,
        'acp.subagent.unknown_parent',
        fields: {
          'session_id': _id.value,
          'subagent_id': activity.subagentId,
          'parent_tool_call_id': activity.parentToolCallId,
        },
      );
      return;
    }
    if (_closed.contains(prefix)) {
      return;
    }
    final inner = activity.event;
    if (inner is SubagentFinished) {
      _nestedDone[SubagentChains.chainOf(prefix, inner.parentToolCallId)] =
          inner;
      return;
    }
    final consent = _consent;
    // Фона у потомков нет (JOB-10): блоков терминала в их финальных
    // кадрах не бывает.
    void project({SubagentFinished? result, ToolCallProgress? shown}) {
      if (!consent) {
        return;
      }
      for (final update in projectEvent(
        shown == null ? activity : _withEvent(activity, shown),
        configOptions: () => configOptions,
        subagentPrefix: prefix,
        paths: paths,
        subagentResult: result,
      )) {
        _send(update);
      }
    }

    switch (inner) {
      case ToolCallStarted(:final toolCallId, :final tool, :final subagent):
        final chain = SubagentChains.chainOf(prefix, toolCallId);
        if (_closed.contains(chain) || _descendantOpen.containsKey(chain)) {
          return;
        }
        _descendantOpen[chain] = prefix;
        _announced.add(chain);
        if (tool == 'agent' || subagent != null) {
          _agentCalls.add(chain);
        }
        project();
        _awaitingAnnounce.remove(chain)?.complete();
        if (_earlyInProgress.remove(chain) && consent) {
          _send(inProgressUpdate(chain));
        }
      case ToolCallProgress(:final toolCallId):
        final chain = SubagentChains.chainOf(prefix, toolCallId);
        if (_closed.contains(chain)) {
          return;
        }
        switch (_visible(inner)) {
          case null when consent:
            _send(inProgressUpdate(chain));
          case null:
            break;
          case final shown:
            project(shown: shown);
        }
      case ToolCallFinished(:final toolCallId):
        final chain = SubagentChains.chainOf(prefix, toolCallId);
        if (_closed.contains(chain)) {
          return;
        }
        _closeSubtree(chain);
        project(result: _nestedDone.remove(chain));
        _descendantOpen.remove(chain);
        _announced.remove(chain);
        _agentCalls.remove(chain);
        _closed.add(chain);
      case _:
    }
  }

  static SubagentActivity _withEvent(
    SubagentActivity activity,
    AgentEvent event,
  ) => identical(activity.event, event)
      ? activity
      : SubagentActivity(
          activity.sessionId,
          subagentId: activity.subagentId,
          parentToolCallId: activity.parentToolCallId,
          path: activity.path,
          depth: activity.depth,
          event: event,
        );

  /// Закрывает висящие вызовы поддерева вызова `agent` [agentCall] (корня
  /// или вложенного; D21, D47 Т3): `failed` с `outcome: cancelled`, рекурсивно,
  /// до его собственного итога. Ядро после терминального состояния потомка
  /// его события не переизлучает (D5), поэтому иначе у клиента остались бы
  /// вызовы в статусе `pending`/`in_progress` навсегда.
  void _closeSubtree(String agentCall) {
    if (!_agentCalls.contains(agentCall)) {
      return;
    }
    final consent = _consent;
    var closedCalls = 0;
    void close(String parent) {
      final children = [
        for (final MapEntry(:key, :value) in _descendantOpen.entries)
          if (value == parent) key,
      ];
      for (final chain in children) {
        _descendantOpen.remove(chain);
        _announced.remove(chain);
        final isAgent = _agentCalls.remove(chain);
        _closed.add(chain);
        closedCalls++;
        if (consent) {
          _send(closedDescendantUpdate(chain, parent, isAgentCall: isAgent));
        }
        close(chain);
      }
    }

    close(agentCall);
    if (closedCalls > 0) {
      // §16: цепочки и тексты вызовов в журнал не идут, только счёт.
      _logger.log(
        LogLevel.info,
        'acp.subagent.subtree_closed',
        fields: {
          'session_id': _id.value,
          'tool_call_id': agentCall,
          'closed_calls': closedCalls,
        },
      );
    }
  }

  /// Итог хода, чей `session/prompt` остался у закрытого соединения
  /// (§13.5, шаг 9; расширение `_meta.codelab.turnEnded`, D10).
  acp.SessionUpdate _turnEndedInfo(TurnEnded event) {
    Map<String, Object?> ended;
    try {
      final response = turnResponse(
        event,
        failure: _failure,
        cancelRequested: _cancelRequested,
      );
      ended = {'stopReason': response.stopReason.wireName};
    } on AcpRequestError catch (error) {
      ended = {'error': (error.data! as Map<String, Object?>)['codelab']};
    }
    return acp.SessionUpdate.sessionInfoUpdate(
      meta: {
        'codelab': {'turnEnded': ended},
      },
    );
  }

  void _send(acp.SessionUpdate update, {bool rootDelta = false}) {
    // Не переносим content живого прогресса, в частности terminalId
    // прежнего соединения. Для восстановления нужен только статус.
    if (update is acp.ToolCallUpdateSessionUpdate &&
        update.toolCallUpdate.status == acp.ToolCallStatus.inProgress) {
      final id = update.toolCallUpdate.toolCallId.value;
      final call = _unjournaledCalls[id];
      if (call != null && call.status == acp.ToolCallStatus.pending) {
        _unjournaledCalls[id] = call.copyWith(
          status: acp.ToolCallStatus.inProgress,
        );
      }
    }
    if (_replayHeld case final held?) {
      final requests = _link.requests;
      final position = held.length;
      held.add(() {
        final frame = identical(requests, _link.requests)
            ? update
            : _forNewConnection(update);
        if (position < _replayedPrefix &&
            (rootDelta || _coveredByReplay(frame))) {
          return;
        }
        _send(frame);
      });
      return;
    }
    sink(acp.SessionNotification(sessionId: _id, update: update));
  }

  // В открытой карточке хранится статус, но не содержимое прогресса.
  // У завершённой карточки сохранён итог, старый прогресс его бы затёр.
  bool _coveredByReplay(acp.SessionUpdate frame) {
    if (frame is acp.ToolCallSessionUpdate) {
      return _replayedCalls.containsKey(frame.toolCall.toolCallId);
    }
    if (frame is! acp.ToolCallUpdateSessionUpdate) return false;
    final change = frame.toolCallUpdate;
    return switch (_replayedCalls[change.toolCallId]) {
      acp.ToolCallStatus.completed || acp.ToolCallStatus.failed => true,
      acp.ToolCallStatus.inProgress =>
        change.status == acp.ToolCallStatus.inProgress &&
            change.content == null &&
            change.meta == null,
      _ => false,
    };
  }

  // Права на расширение определяет текущий получатель, в том числе
  // когда чтение дерева не удалось и нового снимка нет.
  acp.SessionUpdate _forNewConnection(acp.SessionUpdate update) {
    if (update is! acp.ToolCallUpdateSessionUpdate) return update;
    final change = update.toolCallUpdate;
    var content = change.content;
    if (content != null && content.any(_isTerminal)) {
      final visible = content.where((item) => !_isTerminal(item)).toList();
      content = visible.isEmpty ? null : visible;
    }
    var meta = change.meta;
    if (meta?['codelab'] case final Map<String, Object?> ext
        when !_backgroundAgreed) {
      if (ext.containsKey('background')) {
        final kept = {...ext}..remove('background');
        final rest = {...?meta}..remove('codelab');
        if (kept.isNotEmpty) rest['codelab'] = kept;
        meta = rest.isEmpty ? null : rest;
      }
    }
    return acp.SessionUpdate.toolCallUpdate(
      toolCallUpdate: change.copyWith(content: content, meta: meta),
    );
  }

  static bool _isTerminal(acp.ToolCallContent item) =>
      item is acp.ToolCallTerminal;

  /// Ставит снимок usage в очередь владельца тем же путём, что [_send]:
  /// придерживается на время реплея, молчит после [detach], а получатель —
  /// соединение, текущее на момент отправки (D18 Т5).
  ///
  /// Агрегаты ведутся всегда, а снимок строится (и тратит `seq`) только если
  /// кадр уйдёт: согласие читается из `ClientLink.capabilities` в момент
  /// события, как у `subagentToolCallsConsent` (D3, D18 Т4); у отсоединённой
  /// сессии кадр некому доставить — пропуск `seq` клиент считает нормой (D7).
  /// Запись `acp.usage.sent` — без токенов и денег (D14, Q14 (б), §16);
  /// `turn_id` — если снимок относится к ходу (у `compaction` и
  /// `compactionDiscarded` его нет).
  void _sendUsage(
    String trigger,
    Map<String, Object?> Function(String sessionId) build,
  ) {
    if (_detached || !usageConsent(_link.capabilities)) {
      return;
    }
    final params = build(_id.value);
    _logger.log(
      LogLevel.debug,
      'acp.usage.sent',
      fields: {
        'session_id': _id.value,
        'seq': params['seq'],
        'trigger': trigger,
        if (params['turnId'] case final String turnId) 'turn_id': turnId,
      },
    );
    _sendFrame(
      acp.JsonRpcMessage.notification(
        method: usageNotificationMethod,
        params: params,
      ),
    );
  }

  /// Ставит кадр потока `_codelab/background/*` тем же путём, что [_send]:
  /// придерживается на время реплея (чтобы не опередить кадр с меткой вызова),
  /// молчит после [detach]; согласие и привязка перечитываются при выпуске.
  void _sendBackground(acp.JsonRpcMessage frame) {
    if (_replayHeld case final held?) {
      held.add(() {
        if (!_detached && _backgroundAgreed) {
          _sendBackground(frame);
        }
      });
      return;
    }
    usageSink(frame);
  }

  void _sendFrame(acp.JsonRpcMessage frame) {
    if (_replayHeld case final held?) {
      // Согласие перечитывается при выпуске: за время реплея владелец мог
      // смениться, а кадр уходит только объявившему `usage` (D3).
      held.add(() {
        if (!_detached && usageConsent(_link.capabilities)) {
          _sendFrame(frame);
        }
      });
      return;
    }
    usageSink(frame);
  }
}
