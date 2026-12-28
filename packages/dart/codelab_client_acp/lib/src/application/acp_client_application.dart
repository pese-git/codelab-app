import 'dart:async';
import 'dart:convert';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_acp_transports/codelab_acp_transports.dart';

import '../domain/approval_policy.dart';
import '../domain/codelab_extensions.dart';
import '../domain/domain_models.dart';
import '../domain/fs_access.dart';
import '../domain/logger.dart';
import '../domain/prompt_failure.dart';
import '../domain/secret_redaction.dart';
import '../domain/state_machines.dart';
import '../domain/terminal_access.dart';
import '../domain/terminal_output.dart';
import '../infrastructure/structured_log_logger.dart';
import 'application_models.dart';
import 'background_extension.dart';
import 'failure_metadata.dart';
import 'protocol_frame.dart';
import 'protocol_frame_recorder.dart';
import 'session_actions.dart';
import 'usage_ledger_reply.dart';
import 'usage_notification.dart';

final class AcpClientApplicationException implements Exception {
  const AcpClientApplicationException(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() => 'AcpClientApplicationException: $message';
}

/// Запрос снят, потому что транспорт соединения неожиданно отказал.
///
/// Почему: после отказа транспорта ответа на запрос уже не будет, а
/// ожидающий `session/prompt` должен завершиться, чтобы ход получил
/// `PromptFailure.connectionLost`, а не остался `running` (design D2 change
/// `add-connection-and-error-states`).
///
/// Для чего: типизированная причина ошибки ожидающих запросов при потере
/// соединения; по ней `sendPrompt` отличает обрыв от ответа-ошибки агента.
///
/// Как использовать: бросается из методов [AcpClientApplication], чей запрос
/// ждал ответа в момент отказа транспорта состояния `ready`.
final class AcpConnectionLostException extends AcpClientApplicationException {
  const AcpConnectionLostException(super.message);
}

final class MissingAcpSessionException extends AcpClientApplicationException {
  const MissingAcpSessionException({
    required this.sessionId,
    required String message,
  }) : super(message);

  final SessionId sessionId;
}

/// Агент не ответил на запрос клиента за отведённое время.
///
/// Почему: без таймаута зависший агент оставляет запрос висеть навсегда —
/// кнопка, ждущая ответа на `session/new` или `session/load`, не
/// разблокируется (design D2 change `add-session-list-and-reload`).
///
/// Для чего: типизированный исход запроса, снятого по таймауту; хост
/// показывает его как обычную ошибку запроса.
///
/// Как использовать: бросается из методов [AcpClientApplication], которые
/// отправляют запрос, кроме [AcpClientApplication.sendPrompt]; время
/// задаёт `requestTimeout` конструктора.
final class AcpRequestTimeoutException extends AcpClientApplicationException {
  AcpRequestTimeoutException({required this.method, required this.timeout})
    : super(
        'ACP request $method timed out after ${timeout.inMilliseconds} ms.',
      );

  /// Метод ACP снятого запроса.
  final String method;
  final Duration timeout;
}

final class UnsupportedProtocolVersionException
    extends AcpClientApplicationException {
  UnsupportedProtocolVersionException({
    required this.requestedVersion,
    required this.agentVersion,
  }) : super(
         'Agent negotiated unsupported ACP protocol version '
         '${agentVersion.value} (client supports '
         '${requestedVersion.value}).',
       );

  final ProtocolVersion requestedVersion;
  final ProtocolVersion agentVersion;
}

final class AcpClientApplication {
  AcpClientApplication({
    this.resumeAfterReload = const bool.fromEnvironment('CODELAB_TEST_RESUME'),
    required AcpTransport transport,
    AcpTransportFactory? reconnectTransport,
    Implementation? clientInfo,
    TextFileReader? textFileReader,
    TextFileWriter? textFileWriter,
    TerminalProcessRunner? terminalProcessRunner,

    /// Флаг хоста: показывает ли он вывод фоновых задач агента (change
    /// `stream-background-job-output`, D14, D17). Только при `true` клиент
    /// объявляет `_meta.codelab.background`; CLI флаг не включает (Q10).
    bool showBackgroundOutput = false,
    Duration requestTimeout = defaultRequestTimeout,
    Logger? logger,

    /// Базовая политика payload кадров и записи `protocol_message` (D3 change
    /// `redesign-protocol-pane`): `full` только по явному решению хоста
    /// (debug-сборка, `--verbose`); по умолчанию — безопасная `metadataOnly`.
    ProtocolPayloadPolicy protocolPayloads = ProtocolPayloadPolicy.metadataOnly,

    /// Часы для `ProtocolFrame.time`; по умолчанию `DateTime.now`.
    DateTime Function()? clock,

    /// Окно склейки публикаций вывода терминала на сессию (D5 change
    /// `show-terminal-output-in-tool-call`); тесты задают `Duration.zero` или
    /// очень большое окно, чтобы порядок событий не зависел от времени.
    Duration terminalOutputInterval = defaultTerminalOutputInterval,

    /// Фабрика таймера окна объединения потока `_codelab/terminal/output`
    /// (change `stream-background-job-output`, D4, `defaultTerminalStreamInterval`
    /// = 50 мс). Тесты подставляют ручной таймер вместо реального времени
    /// («часы теста»). Без него окно идёт на реальном [Timer].
    Timer Function(Duration interval, void Function() callback)?
    terminalStreamTimer,
  }) : _transport = transport,
       _terminalStreamTimer = terminalStreamTimer ?? Timer.new,
       _terminalOutputInterval = terminalOutputInterval,
       _basePayloadPolicy = protocolPayloads,
       _frameRecorder = ProtocolFrameRecorder(clock: clock ?? DateTime.now),
       _requestTimeout = requestTimeout,
       _reconnectTransport = reconnectTransport,
       _clientInfo = clientInfo,
       _constructorReader = textFileReader,
       _constructorWriter = textFileWriter,
       _terminalProcessRunner = terminalProcessRunner,
       _constructorTerminalRunner = terminalProcessRunner,
       _showBackgroundOutput = showBackgroundOutput,
       _rawLogger = logger ?? StructuredLogLogger('codelab_client_acp') {
    _bindTransport();
  }

  /// The ACP protocol version CodeLab implements and requires the agent to
  /// negotiate during `initialize`.
  static const supportedProtocolVersion = ProtocolVersion(1);

  /// Таймаут исходящего запроса по умолчанию (`09-10`, задача 5.2).
  static const defaultRequestTimeout = Duration(seconds: 60);

  /// Сколько ждать ответа на исходящий запрос, кроме `session/prompt`: ход
  /// длится сколько угодно и прерывается `session/cancel`, а не таймером
  /// (design D2 change `add-session-list-and-reload`).
  final Duration _requestTimeout;

  AcpTransport _transport;
  final AcpTransportFactory? _reconnectTransport;
  final Implementation? _clientInfo;

  // D3 add-client-remote-workspace: решение едино для initialize и RPC.
  // Адаптеры конструктора сохраняются до следующего локального подключения.
  final TextFileReader? _constructorReader;
  final TextFileWriter? _constructorWriter;
  bool _remoteWorkspace = false;
  TextFileReader? get _textFileReader =>
      _remoteWorkspace ? null : _constructorReader;
  TextFileWriter? get _textFileWriter =>
      _remoteWorkspace ? null : _constructorWriter;

  /// Раннер терминалов текущего поколения соединения; `null` — терминалов нет.
  ///
  /// Почему `null`: если composition root не подключил адаптер терминала (или
  /// выбрано [NoTerminalRunner]), `initialize` честно объявляет
  /// `clientCapabilities.terminal: false`, а входящий `terminal/*` получает
  /// протокольную ошибку, а не исполняется. Те же причины, что у
  /// [_textFileReader]/[_textFileWriter].
  ///
  /// Не `final`: раннер принадлежит поколению соединения и выбирается при
  /// `connect`/`reconnect` (D6 change `show-embedded-exec-output`). Меняется
  /// только в [_replaceTransport], синхронно с привязкой нового транспорта;
  /// запросы прежнего поколения до раннера не доходят (§9).
  TerminalProcessRunner? _terminalProcessRunner;

  /// Раннер из конструктора: действует, пока соединению не задан свой раннер
  /// и выбор не [NoTerminalRunner] ([_runnerFor]).
  final TerminalProcessRunner? _constructorTerminalRunner;

  /// Хост объявил показ вывода фоновых задач (`showBackgroundOutput`);
  /// расширение `background` согласовано, только если и агент ответил
  /// ключом ([_backgroundNegotiated]).
  final bool _showBackgroundOutput;

  /// Session-scoped registry of terminal processes started via
  /// `terminal/create`, keyed first by the owning [SessionId] then by
  /// [TerminalId] — see `add-acp-terminal-client-support/design.md`,
  /// Decision 3. A [TerminalId] absent from its session's map is
  /// indistinguishable from one that was never created or already released
  /// via `terminal/release` (both surface as [UnknownTerminalFailure]).
  final _terminals = <SessionId, Map<TerminalId, TerminalProcessHandle>>{};

  /// Снимки вывода терминалов по сессиям (D1): отдельно от [_terminals],
  /// потому что переживают `terminal/release`. Единственный владелец —
  /// это приложение; в [AcpSession.terminals] их подставляет [_storeSession].
  final _terminalOutputs = <SessionId, Map<TerminalId, _TerminalOutputEntry>>{};

  /// Таймеры окна склейки (D5): по одному на сессию; ключ есть, пока окно
  /// открыто.
  final _terminalWindows = <SessionId, Timer>{};
  final Duration _terminalOutputInterval;

  /// Фабрика таймера окна потока `_codelab/terminal/output` (D4).
  final Timer Function(Duration interval, void Function() callback)
  _terminalStreamTimer;
  var _terminalReleaseSeq = 0;

  /// Окно склейки публикаций вывода терминала по умолчанию (`streaming.md`
  /// §15, как `ProtocolPaneCubit.publishInterval`).
  static const defaultTerminalOutputInterval = Duration(milliseconds: 100);

  /// Окно объединения уведомлений `_codelab/terminal/output` одного
  /// терминала: не чаще одного в 50 мс (D4 change
  /// `stream-background-job-output`).
  static const defaultTerminalStreamInterval = Duration(milliseconds: 50);

  /// Предел `text` одного уведомления потока терминала и одного чтения
  /// `outputSince`: 64 КиБ (D4).
  static const terminalStreamMaxBytes = 65536;

  /// Предел снимков освобождённых терминалов на сессию (D6).
  static const maxReleasedTerminalOutputs = 32;
  final _pendingRequests = <JsonRpcId, _PendingAcpRequest>{};
  final _pendingPermissionRequests =
      <ApprovalRequestId, _PendingPermissionRequest>{};
  final _handledPermissionRequests = <ApprovalRequestId>{};
  final _sessions = <SessionId, AcpSession>{};

  /// Буферы реплея `session/load` по id загружаемой сессии.
  ///
  /// Почему: агент повторяет историю уведомлениями `session/update` до ответа
  /// на `session/load` (`03-Session Setup.md#loading-a-session`), а сессия
  /// клиента появляется только по ответу (`session-lifecycle.md` §19).
  ///
  /// Для чего: [_handleSessionUpdate] складывает сюда обновления загружаемой
  /// сессии вместо применения к прежнему состоянию; [loadSession] после
  /// ответа раскладывает их в ходы (`SessionStateMachine.replayHistory`) и
  /// убирает буфер при любом исходе запроса.
  final _sessionReplays = <SessionId, List<_BufferedUpdate>>{};

  /// Число `session/new` в полёте и обновления неизвестных сессий, пришедшие
  /// за это время.
  ///
  /// Почему: агент вправе прислать `session/update` сразу за ответом на
  /// `session/new` (`available_commands_update`, `14-Slash Commands.md`), и
  /// транспорт доставляет оба кадра раньше, чем [createSession] вернёт
  /// управление после `await` и заведёт сессию. Без буфера такие обновления
  /// терялись (design D7 change `add-command-palette-agent-commands`).
  ///
  /// Для чего: [_handleSessionUpdate] складывает сюда обновления сессии, которой
  /// ещё нет, пока идёт хоть один `session/new`; [createSession] применяет
  /// обновления своей сессии после ответа, а когда запросов в полёте не
  /// остаётся, буфер очищается — обновления так и не созданных сессий
  /// отбрасываются, как прежде.
  var _sessionsBeingCreated = 0;
  final _earlyUpdates = <SessionId, List<_BufferedUpdate>>{};

  /// Сессии, чей ход прервала замена транспорта.
  ///
  /// Почему: обрыв соединения отменяет ход на стороне агента (у stdio
  /// умирает процесс, у `codelab-agent serve --ws` `detachGrace` ноль), но
  /// ACP об этом не сообщает: реплей `session/load` не передаёт
  /// `stopReason`, и прерванный ход выглядел бы «завершённым неизвестно как»
  /// (design D2 change `cancel-turn-on-ws-disconnect`).
  ///
  /// Для чего: метку ставят [reconnect] до фабрики транспорта (с откатом у
  /// сессий с идущим ходом при сбое фабрики, D22 change
  /// `require-project-folder`) и [_replaceTransport] для сессий с активным
  /// ходом. Успешный [loadSession] помечает последний ход реплея отменённым
  /// и убирает id. [sendPrompt] снимает метку в начале нового хода и при
  /// ответе с `stopReason` не `cancelled`. Ошибка `session/load` метку
  /// сохраняет до следующей загрузки.
  final _interruptedTurns = <SessionId>{};

  /// Только для стенда с агентом, который удерживает ход при разрыве.
  /// Обычный клиент сохраняет поведение cancel-turn-on-ws-disconnect.
  final bool resumeAfterReload;

  /// Загруженные сессии, которые ждут продолжения прерванного хода: первый
  /// признак хода от агента его возобновляет ([_resumeTurnIfAwaited], D2).
  final _resumableSessions = <SessionId>{};

  /// Сессии, чей активный ход возобновлён после переподключения: только его
  /// закрывает `_meta.codelab.turnEnded` ([_settleResumedTurn], D3). У
  /// живого хода этого соединения итог — ответ на `session/prompt`.
  final _resumedTurns = <SessionId>{};

  /// Bounded ring buffer — see `docs/architecture/observability.md` §28.
  /// Only bounds this in-memory list (used by the UI inspector); the full
  /// structured-logging output is unaffected, see `_logDiagnosticEntry`.
  static const _maxDiagnostics = 500;
  final _diagnostics = <DiagnosticEntry>[];
  final _redactor = const SecretRedactor();

  /// Unbound base logger, injected or defaulted to the `structured_log`
  /// adapter (`design.md` Decision 7 — global singleton, deliberately not
  /// an injected `StructlogConfiguration` instance).
  final Logger _rawLogger;

  /// Application-level structured events (`category=application`).
  late final Logger _logger = _rawLogger.bind({
    logCategoryKey: applicationLogCategory,
  });

  /// Developer-only full ACP payload tracing (`category=protocol`),
  /// off by default — see `design.md` Decision 4.
  late final Logger _protocolTraceLogger = _rawLogger.bind({
    logCategoryKey: protocolTraceLogCategory,
  });
  final _sessionController = StreamController<AcpSession>.broadcast(sync: true);

  /// Базовая политика payload (D3): единственный источник решения для
  /// `protocol_message`; Trace её не меняет (D17).
  final ProtocolPayloadPolicy _basePayloadPolicy;

  /// Режим Trace кадров (D17): выключен при создании, включается только
  /// явным [setFrameTrace], никогда автоматически и не сохраняется.
  var _frameTrace = false;
  final ProtocolFrameRecorder _frameRecorder;

  /// Поток кадров ACP (D2): `sync: false`, чтобы подписчик не мог войти
  /// обратно в ядро из обработчика транспорта; закрывается в [dispose].
  final _frameController = StreamController<ProtocolFrame>.broadcast();

  /// Снимки `_codelab/session/usage` (D8, D21 Т2); владелец — ядро клиента,
  /// закрывается в [dispose]. `sync: true`, как у [sessionChanges]: порядок
  /// доставки совпадает с порядком кадров.
  final _usageController = StreamController<UsageNotification>.broadcast(
    sync: true,
  );

  /// Уведомления `_codelab/background/output|exit` при согласованном
  /// расширении (D14, D17); владелец — ядро клиента, закрывается в
  /// [dispose]. `sync: true`, как у [usageNotifications]: порядок доставки
  /// совпадает с порядком кадров, а `offset` проверяет потребитель.
  final _backgroundController =
      StreamController<BackgroundNotification>.broadcast(sync: true);
  final _diagnosticController = StreamController<DiagnosticEntry>.broadcast(
    sync: true,
  );
  final _connectionStateController =
      StreamController<ClientConnectionState>.broadcast(sync: true);

  /// Ядро закрыто: ставится первым синхронным действием [dispose] (D12 change
  /// `add-client-process-shutdown-on-exit`).
  ///
  /// Почему флаг, а не состояние: это окончательный односторонний переход,
  /// который операции, уже идущие в другом `Future` (Connect, Reconnect,
  /// старт `terminal/create`), проверяют после каждого `await`, чтобы не
  /// привязать и не запустить транспорт и не оставить процесс без владельца.
  var _disposed = false;

  /// Мемоизированный проход [dispose]: повторный вызов ждёт тот же `Future`.
  Future<void>? _disposing;

  /// Незавершённые старты `terminal/create` (D12): [dispose] ждёт их, чтобы
  /// процесс, запущенный в момент закрытия, был завершён, а не осиротел.
  final _pendingTerminalStarts = <Future<void>>{};

  /// Массовые завершения terminal-процессов, запущенные разрывом соединения
  /// (D4, D12): [dispose] ждёт их так же, как старты. Иначе выход в течение
  /// 2 с после Reconnect или падения агента не дождался бы `SIGKILL` процессу,
  /// игнорирующему `SIGTERM`. Элемент убирает сам завершившийся `Future`.
  final _pendingTerminalKills = <Future<void>>{};

  late StreamSubscription<JsonRpcMessage> _inboundSubscription;
  late StreamSubscription<AcpTransportEvent> _eventSubscription;

  var _nextRequestId = 1;
  var _nextTurnId = 1;
  var _nextDiagnosticId = 1;

  ClientConnectionState _connectionState =
      const ClientConnectionState.disconnected();

  /// Поколение соединения: растёт на единицу при каждой замене транспорта,
  /// то есть при каждом [connect] и [reconnect] (0 — до первой замены).
  ///
  /// Почему: ответы и события прежнего транспорта не должны менять состояние,
  /// созданное более новым (AGENTS.md §9).
  ///
  /// Для чего: поколение — номер попытки подключения. Долгие операции
  /// (промпт, отмена, одобрение) запоминают его при старте и после `await`
  /// отбрасывают результат, если поколение сменилось; попытка подключения
  /// ([_replaceTransport], [_establishConnection]) так же определяет, что её
  /// вытеснила более новая.
  var _generation = 0;

  /// Счётчик потерь соединения: растёт в [_transitionConnection] при каждом
  /// переходе в Disconnected/Failed.
  ///
  /// Почему отдельно от [_generation]: поколение меняется только в
  /// `_replaceTransport`, а самопроизвольный обрыв его не трогает, поэтому по
  /// одному поколению не отличить «соединение живо» от «оборвалось, пока
  /// шёл `runner.start`». Счётчик, а не проверка «состояние Ready»: после
  /// обрыва состояние может снова стать Ready (повторный connect), и
  /// опоздавший процесс прежнего соединения тогда прошёл бы проверку.
  /// Используется `terminal/create` (§9 AGENTS.md, acp-terminal-client).
  var _connectionLossEpoch = 0;

  int get generation => _generation;

  Stream<AcpSession> get sessionChanges => _sessionController.stream;

  /// Принятые уведомления `_codelab/session/usage` с сырыми `params` и
  /// поколением соединения (change `add-usage-extension`, D8, D21 Т2).
  ///
  /// Почему отдельный поток, а не часть [AcpSession]: расход не участвует в
  /// автомате хода (D7) и разбирается ядром клиента в одной реализации.
  /// Кадры прежнего транспорта сюда не попадают — их отбрасывает
  /// `_bindTransport` до маршрутизации.
  Stream<UsageNotification> get usageNotifications => _usageController.stream;

  /// Принятые уведомления `_codelab/background/output|exit` с сырыми
  /// `params` и поколением соединения (change `stream-background-job-output`,
  /// D14, D17).
  ///
  /// Почему отдельный поток: вывод фоновой задачи не участвует в автомате
  /// хода, а форму и идемпотентность по `offset` проверяет одна реализация в
  /// ядре клиента. Без согласования расширения (оба — клиент и агент) кадры
  /// сюда не попадают; кадры прежнего транспорта отбрасывает `_bindTransport`.
  Stream<BackgroundNotification> get backgroundNotifications =>
      _backgroundController.stream;

  /// Расширение `background` согласовано: хост его объявил и агент ответил
  /// ключом с версией 1 (D14). Иначе `false`, в том числе без соединения.
  bool get backgroundNegotiated => _backgroundNegotiated;

  bool get _backgroundNegotiated {
    final state = _connectionState;
    return _showBackgroundOutput &&
        state is ClientConnectionReady &&
        state.codelabExtensions.background;
  }

  /// Кадры ACP: по одному на каждое сообщение, отданное транспорту, и на
  /// каждое входящее сообщение текущего поколения (spec acp-protocol-client
  /// «Кадры ACP клиента»; design.md change `redesign-protocol-pane`, D2).
  ///
  /// Исходящий кадр публикуется до передачи транспорту: кадр — «что клиент
  /// отдал транспорту». Подписаться нужно до `connect`, поток broadcast.
  Stream<ProtocolFrame> get protocolFrames => _frameController.stream;

  /// Базовая политика payload, переданная в конструктор (D2, D3).
  ///
  /// Почему геттер: kit и app решают, что писать в диагностику о сбое, по
  /// единственному источнику — этому параметру ядра; второго параметра у них
  /// нет, рассинхронизация невозможна (D3, «Текст ошибки агента»).
  ///
  /// Это НЕ действующая политика кадров: режим Trace ([setFrameTrace]) её не
  /// меняет — он касается только кадров, а не журнала.
  ProtocolPayloadPolicy get protocolPayloads => _basePayloadPolicy;

  /// `true`, если базовая политика — `metadataOnly`, и режим Trace возможен
  /// (D17); при базовой `full` payload и так полные.
  bool get traceAvailable =>
      _basePayloadPolicy == ProtocolPayloadPolicy.metadataOnly;

  /// Включает или выключает режим Trace кадров (D17): пока он включён,
  /// действующая политика кадров — `full`. Запись `protocol_message` не
  /// меняется — её определяет только базовая политика.
  ///
  /// Идемпотентен; при базовой `full` — no-op без события и исключения. Смена
  /// политики пишется событием `protocol_frames.policy {policy, reason}`.
  void setFrameTrace(bool enabled) {
    if (!traceAvailable || _frameTrace == enabled) {
      return;
    }
    _frameTrace = enabled;
    _logger.info(
      'protocol_frames.policy',
      context: {
        'policy': _framePolicy.name,
        'reason': enabled ? 'trace_on' : 'trace_off',
      },
    );
  }

  /// Действующая политика кадров: базовая `full` или включённый Trace.
  ProtocolPayloadPolicy get _framePolicy =>
      _basePayloadPolicy == ProtocolPayloadPolicy.full || _frameTrace
      ? ProtocolPayloadPolicy.full
      : ProtocolPayloadPolicy.metadataOnly;

  Stream<DiagnosticEntry> get diagnosticChanges => _diagnosticController.stream;

  ClientConnectionState get connectionState => _connectionState;

  Stream<ClientConnectionState> get connectionStateChanges =>
      _connectionStateController.stream;

  List<AcpSession> get sessions => List.unmodifiable(_sessions.values);

  List<DiagnosticEntry> get diagnostics => List.unmodifiable(_diagnostics);

  AcpSession? sessionById(SessionId sessionId) => _sessions[sessionId];

  /// Переводит выбор раннера поколения в раннер или `null` (D6 change
  /// `show-embedded-exec-output`).
  ///
  /// Почему исчерпывающий `switch`: новый вариант [TerminalRunnerChoice] не
  /// скомпилируется, пока его не разберут здесь. `null` даёт
  /// `clientCapabilities.terminal: false`: [NoTerminalRunner] — встроенный
  /// агент без раннера моста исполняет команды сам, а не окружением
  /// приложения (ENV-6), даже если раннер конструктора есть.
  TerminalProcessRunner? _runnerFor(TerminalRunnerChoice choice) =>
      switch (choice) {
        ApplicationTerminalRunner() => _constructorTerminalRunner,
        ConnectionTerminalRunner(:final runner) => runner,
        NoTerminalRunner() => null,
      };

  /// Подключает [transport]; [terminal] — чей раннер исполняет `terminal/*` на
  /// время этого поколения соединения (по умолчанию — раннер конструктора).
  Future<ClientConnectionState> connect(
    AcpTransport transport, {
    Duration? closeTimeout,
    TerminalRunnerChoice terminal = const ApplicationTerminalRunner(),
    bool remoteWorkspace = false,
  }) async {
    final generation = await _replaceTransport(
      transport,
      closeTimeout: closeTimeout,
      terminalRunner: _runnerFor(terminal),
      remoteWorkspace: remoteWorkspace,
    );
    return _establishConnection(generation);
  }

  Future<AcpSession> createSession(CreateSessionCommand command) async {
    final generation = _generation;
    _sessionsBeingCreated += 1;
    final NewSessionResponse response;
    try {
      response = await _sendRequest<NewSessionResponse>(
        method: sessionNewMethod,
        params: NewSessionRequest(
          cwd: command.cwd,
          mcpServers: command.mcpServers,
          meta: command.meta,
        ),
      );
    } finally {
      _sessionsBeingCreated -= 1;
    }
    _requireCurrentGeneration(generation);
    final early = _earlyUpdates.remove(response.sessionId) ?? const [];
    if (_sessionsBeingCreated == 0) {
      _earlyUpdates.clear();
    }
    var session = AcpSession(
      id: response.sessionId,
      cwd: command.cwd,
      status: SessionLifecycleStatus.active,
      modes: response.modes,
      configOptions: response.configOptions,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );
    // Признак незнакомого вида лежит рядом с обновлением и доходит до домена
    // (D9 change `tolerate-unknown-tool-kind`). Обновление вызова здесь всё
    // равно будет отброшено: у новой сессии нет хода, а `_applyUpdate`
    // отбрасывает обновления вызовов без хода; признак сохраняется ради
    // единообразия с реплеем.
    for (final buffered in early) {
      session = SessionStateMachine.applyUpdate(
        session,
        buffered.update,
        toolKindUnrecognized: buffered.toolKindUnrecognized,
      ).stateOrThrow;
    }

    _storeSession(session);
    return session;
  }

  Future<AcpSession> loadSession(LoadSessionCommand command) async {
    final generation = _generation;
    // Буфер заводится до отправки: реплей может прийти раньше, чем `await`
    // вернёт управление.
    final replay = <_BufferedUpdate>[];
    _sessionReplays[command.sessionId] = replay;
    final LoadSessionResponse response;
    try {
      response = await _sendRequest<LoadSessionResponse>(
        method: sessionLoadMethod,
        params: LoadSessionRequest(
          sessionId: command.sessionId,
          cwd: command.cwd,
          mcpServers: command.mcpServers,
          meta: command.meta,
        ),
      );
    } on Object {
      // Сессия не загружена — продолжения ждать не к чему (D4).
      if (resumeAfterReload &&
          generation == _generation &&
          identical(_sessionReplays[command.sessionId], replay)) {
        _interruptedTurns.remove(command.sessionId);
        _resumableSessions.remove(command.sessionId);
      }
      rethrow;
    } finally {
      // Повторный `loadSession` той же сессии заменяет буфер — чужой не
      // трогаем.
      if (identical(_sessionReplays[command.sessionId], replay)) {
        _sessionReplays.remove(command.sessionId);
      }
    }

    _requireCurrentGeneration(generation);
    final replayed = SessionStateMachine.replayHistory(
      AcpSession(
        id: command.sessionId,
        cwd: command.cwd,
        status: SessionLifecycleStatus.active,
        modes: response.modes,
        configOptions: response.configOptions,
        createdAt: DateTime.now(),
        updatedAt: DateTime.now(),
      ),
      [for (final buffered in replay) buffered.update],
      previousSession: _sessions[command.sessionId],
      nextTurnId: () => PromptTurnId('turn-${_nextTurnId++}'),
      // Индексы признака стабильны: буфер реплея — список только для
      // добавления, которым владеет одна загрузка (D9).
      toolKindUnrecognizedAt: {
        for (var i = 0; i < replay.length; i++)
          if (replay[i].toolKindUnrecognized) i,
      },
    );
    // Ответ приходит после реплея и описывает итоговое состояние сессии,
    // поэтому его режимы и опции главнее обновлений из реплея.
    final merged = replayed.copyWith(
      modes: response.modes ?? replayed.modes,
      configOptions: response.configOptions ?? replayed.configOptions,
    );
    final interrupted = _interruptedTurns.remove(command.sessionId);
    _resumedTurns.remove(command.sessionId);
    _resumableSessions.remove(command.sessionId);
    if (interrupted && resumeAfterReload) {
      _resumableSessions.add(command.sessionId);
    }
    final session = interrupted && !resumeAfterReload
        ? _markInterruptedTurn(merged)
        : merged;

    _applySessionLoadToTerminalOutputs(command.sessionId);
    _storeSession(session);
    return session;
  }

  /// Последний ход реплея [session] — прерванный заменой транспорта ход:
  /// агент пишет реплику в журнал в начале хода (`agent-core` §8). Ход
  /// показывается отменённым, как его и закончил агент (D2 change
  /// `cancel-turn-on-ws-disconnect`).
  AcpSession _markInterruptedTurn(AcpSession session) {
    final last = session.turns.lastOrNull;
    if (last == null) {
      return session;
    }
    _logger
        .bind({logComponentKey: clientComponent})
        .withCorrelation(
          connectionGeneration: _generation,
          sessionId: session.id.value,
        )
        .info('turn_interrupted', context: {'turn_id': last.id.value});
    return session.copyWith(
      turns: [
        ...session.turns.take(session.turns.length - 1),
        last.copyWith(
          status: PromptTurnStatus.cancelled,
          stopReason: StopReason.cancelled,
        ),
      ],
    );
  }

  /// Страница сессий агента — `session/list` (`04-Session List.md`).
  ///
  /// [cwd] — абсолютный путь проекта, [cursor] — `nextCursor` прошлой
  /// страницы как есть: курсор непрозрачен, его не разбирают и не сохраняют
  /// между запусками. Без `sessionCapabilities.list` в ответе `initialize`
  /// (или до него) запрос не отправляется — ACP запрещает его — и бросается
  /// [AcpClientApplicationException] (design D1 change
  /// `add-session-list-and-reload`).
  Future<SessionListPage> listSessions({String? cwd, String? cursor}) async {
    final state = _connectionState;
    if (state is! ClientConnectionReady ||
        state.capabilities.sessionCapabilities.list == null) {
      throw const AcpClientApplicationException(
        'The ACP agent does not support session/list.',
      );
    }
    final response = await _sendRequest<ListSessionsResponse>(
      method: sessionListMethod,
      params: ListSessionsRequest(cwd: cwd, cursor: cursor),
    );
    return SessionListPage(
      sessions: response.sessions,
      nextCursor: response.nextCursor,
    );
  }

  /// Запрос журнала usage сессии `_codelab/session/usage/ledger` (change
  /// `add-usage-ledger`, D6, D7, D9).
  ///
  /// Без объявленного агентом `usageLedger` кадр не отправляется:
  /// [AcpClientApplicationException]. Ошибка JSON-RPC агента — то же
  /// исключение с `cause` `JsonRpcError` (код — `cause.code`), соединение
  /// остаётся живым. [rebuild] уходит на провод только при `true`.
  ///
  /// Почему сырой путь: `_codelab/session/usage/ledger` — расширение CodeLab,
  /// его нет в реестре методов ACP, а форму результата разбирает ядро клиента
  /// (D9; `codelab_client_core/AGENTS.md` §5). Поколение берётся ДО
  /// отправки: ответ, пришедший после `reconnect`, потребитель отличает по
  /// нему (`AGENTS.md` §9). Ожидающий запрос при замене транспорта
  /// завершается ошибкой — потребитель считает её устаревшим исходом.
  Future<UsageLedgerReply> requestUsageLedger({
    required SessionId sessionId,
    bool rebuild = false,
  }) async {
    final state = _connectionState;
    if (state is! ClientConnectionReady ||
        !state.codelabExtensions.usageLedger) {
      throw const AcpClientApplicationException(
        'The ACP agent does not support _codelab/session/usage/ledger.',
      );
    }
    final generation = _generation;
    final result = await _sendRawRequest(
      method: usageLedgerMethod,
      params: <String, Object?>{
        'sessionId': sessionId.value,
        if (rebuild) 'rebuild': true,
      },
    );
    return UsageLedgerReply(result: result, generation: generation);
  }

  /// `_codelab/session/rename` по id без загрузки сессии (change
  /// `add-session-management-actions`, D2, D14, D16).
  ///
  /// Только при согласованном `sessionActions`, иначе
  /// [AcpClientApplicationException] без кадра. Ошибка агента —
  /// [SessionActionException].
  Future<SessionActionReply> requestRenameSession({
    required SessionId sessionId,
    required String cwd,
    required String title,
  }) => _sessionAction(sessionRenameMethod, {
    'sessionId': sessionId.value,
    'cwd': cwd,
    'title': title,
  });

  /// `_codelab/session/archive` по id без загрузки; правила как у
  /// [requestRenameSession].
  Future<SessionActionReply> requestArchiveSession({
    required SessionId sessionId,
    required String cwd,
    required bool archived,
  }) => _sessionAction(sessionArchiveMethod, {
    'sessionId': sessionId.value,
    'cwd': cwd,
    'archived': archived,
  });

  /// `_codelab/session/delete` по id без загрузки; правила как у
  /// [requestRenameSession]. Занятая сессия — [SessionActionException.isBusy].
  Future<SessionActionReply> requestDeleteSession({
    required SessionId sessionId,
    required String cwd,
  }) async {
    final reply = await _sessionAction(sessionDeleteMethod, {
      'sessionId': sessionId.value,
      'cwd': cwd,
    });
    // Удалённая сессия снимки терминалов не хранит (D6 change
    // `show-terminal-output-in-tool-call`). Проверка поколения защитная: ответ
    // прежнего соединения до сюда не доходит (ожидающий запрос завершается
    // ошибкой при замене транспорта), поэтому отдельного теста у неё нет
    // (TEST-005 принят без теста); `AGENTS.md` §9.
    if (reply.generation == _generation) {
      _dropSessionTerminalOutputs(sessionId);
    }
    return reply;
  }

  /// Останавливает фоновую задачу пользователем: `_codelab/background/kill`
  /// (change `stream-background-job-output`, D13, D14).
  ///
  /// Только при согласованном `background` ([backgroundNegotiated]), иначе
  /// [AcpClientApplicationException] без кадра. Ответ — итоговое состояние
  /// задачи ([BackgroundKillReply.state]); повторная остановка уже
  /// завершённой задачи идемпотентна на стороне агента. Ошибка агента
  /// (`-32602` с `unknownJob` или без причины, `-32002`, `-32601`) —
  /// [BackgroundKillException], соединение остаётся живым.
  ///
  /// Поколение берётся ДО отправки (`AGENTS.md` §9): потребитель отличает
  /// ответ старого соединения; ожидающий запрос при замене транспорта
  /// завершается ошибкой.
  Future<BackgroundKillReply> requestKillBackgroundJob({
    required SessionId sessionId,
    required String jobId,
  }) async {
    if (!_backgroundNegotiated) {
      throw const AcpClientApplicationException(
        'The ACP agent does not support _codelab/background/kill.',
      );
    }
    final generation = _generation;
    final Map<String, Object?> result;
    try {
      result = await _sendRawRequest(
        method: backgroundKillMethod,
        params: <String, Object?>{'sessionId': sessionId.value, 'jobId': jobId},
      );
    } on AcpClientApplicationException catch (error) {
      final cause = error.cause;
      if (cause is JsonRpcError) {
        throw BackgroundKillException(
          code: cause.code,
          message: cause.message,
          reason: sessionActionReasonOf(cause),
          cause: cause,
        );
      }
      rethrow;
    }
    final state = result['state'];
    return BackgroundKillReply(
      state: state is String ? state : '',
      generation: generation,
    );
  }

  /// Общий путь трёх by-id запросов `sessionActions`.
  ///
  /// Почему: параметры — сырой map без типов в протоколе (D2); поколение
  /// берётся ДО отправки, как у [requestUsageLedger] (`AGENTS.md` §9);
  /// ответ старого соединения не приходит (ожидающий запрос завершается
  /// ошибкой при замене транспорта).
  Future<SessionActionReply> _sessionAction(
    String method,
    Map<String, Object?> params,
  ) async {
    final state = _connectionState;
    if (state is! ClientConnectionReady ||
        !state.codelabExtensions.sessionActions) {
      throw AcpClientApplicationException(
        'The ACP agent does not support $method.',
      );
    }
    final generation = _generation;
    try {
      await _sendRawRequest(method: method, params: params);
    } on AcpClientApplicationException catch (error) {
      final cause = error.cause;
      if (cause is JsonRpcError) {
        throw SessionActionException(
          code: cause.code,
          message: cause.message,
          reason: sessionActionReasonOf(cause),
          cause: cause,
        );
      }
      rethrow;
    }
    return SessionActionReply(generation: generation);
  }

  Future<AcpSession> setSessionConfigOption(
    SetSessionConfigOptionCommand command,
  ) async {
    final session = _requireSession(command.sessionId);
    final response = await _sendRequest<SetSessionConfigOptionResponse>(
      method: sessionSetConfigOptionMethod,
      params: SetSessionConfigOptionRequest(
        sessionId: command.sessionId,
        configId: command.configId,
        value: command.value,
        meta: command.meta,
      ),
    );
    final updatedSession = session.copyWith(
      configOptions: response.configOptions,
    );

    _storeSession(updatedSession);
    return updatedSession;
  }

  Future<PromptTurn> sendPrompt(SendPromptCommand command) async {
    final generation = _generation;
    final session = _requireSession(command.sessionId);
    // Новый ход — обновления после него принадлежат ему, а не прерванному
    // (D4 change `add-resumed-turn-after-reload`).
    _interruptedTurns.remove(command.sessionId);
    _resumableSessions.remove(command.sessionId);
    final turn = PromptTurn(
      id: PromptTurnId('turn-${_nextTurnId++}'),
      sessionId: command.sessionId,
      prompt: command.prompt,
    );
    final runningSession = SessionStateMachine.startTurn(
      session,
      turn,
      startedAt: DateTime.now(),
    ).stateOrThrow;

    _storeSession(runningSession);

    try {
      final response = await _sendRequest<PromptResponse>(
        method: sessionPromptMethod,
        params: PromptRequest(
          sessionId: command.sessionId,
          prompt: command.prompt,
          meta: command.meta,
        ),
      );
      _requireCurrentGeneration(generation);
      // Метку снимает лишь ответ с `stopReason` не `cancelled`: честно
      // законченный в окне `reconnect` ход не прерван, реплей покажет его
      // ответ. Отменённый агентом (выгрузка) остаётся с меткой; ошибка
      // запроса (ветка `catch` ниже) тоже считается прерыванием.
      if (response.stopReason != StopReason.cancelled) {
        _interruptedTurns.remove(command.sessionId);
      }
      final completedSession = SessionStateMachine.completeTurn(
        _requireSession(command.sessionId),
        stopReason: response.stopReason,
        budgetExceeded: _budgetExceededOf(response),
        completedAt: DateTime.now(),
      ).stateOrThrow;

      _storeSession(completedSession);
      return completedSession.turns.last;
    } on Object catch (error) {
      if (generation != _generation) {
        _logStaleEvent('send_prompt_result', generation);
        rethrow;
      }
      final failedSession = SessionStateMachine.failTurn(
        _requireSession(command.sessionId),
        // Текст для пользователя (транскрипт): текст агента сохраняется при
        // любой политике, но проходит через маскирование (D3).
        message: _redactor.redactText(error.toString()),
        failure: _redactPromptFailure(_promptFailureOf(error)),
        completedAt: DateTime.now(),
      ).stateOrThrow;

      _storeSession(failedSession);
      rethrow;
    }
  }

  /// Маскирует секреты в тексте типизированного сбоя хода.
  ///
  /// Почему: `PromptFailure.message` несёт текст агента, и его показывают
  /// заметка app и вывод CLI (в headless — stderr); spec structured-logging
  /// требует «после маскирования секретов» при любой политике (D3, «Текст
  /// ошибки агента»). Единственное место: значение строится здесь же, в
  /// ядре, потребители получают уже безопасный текст.
  PromptFailure _redactPromptFailure(PromptFailure failure) =>
      switch (failure) {
        AgentPromptFailure() => failure.copyWith(
          message: _redactor.redactText(failure.message),
        ),
        RequestPromptFailure() => failure.copyWith(
          message: _redactor.redactText(failure.message),
        ),
        UnknownPromptFailure() => failure.copyWith(
          message: _redactor.redactText(failure.message),
        ),
        ConnectionLostPromptFailure() => failure,
      };

  Future<PromptTurn> cancelTurn(CancelTurnCommand command) async {
    final generation = _generation;
    final session = _requireSession(command.sessionId);
    final activeTurn = session.activeTurn;
    if (activeTurn?.status == PromptTurnStatus.cancelling) {
      return activeTurn!;
    }
    if (activeTurn == null) {
      final lastTurn = session.turns.lastOrNull;
      if (lastTurn?.status == PromptTurnStatus.cancelled) {
        return lastTurn!;
      }

      throw const StateTransitionException(
        'session has no active prompt turn to cancel',
      );
    }

    final pendingApprovals = activeTurn.approvals.values
        .where((approval) => !approval.isResolved)
        .toList(growable: false);

    await _sendNotification(
      method: sessionCancelMethod,
      params: CancelNotification(
        sessionId: command.sessionId,
        meta: command.meta,
      ),
    );

    Object? permissionSendError;
    StackTrace? permissionSendStackTrace;
    for (final approval in pendingApprovals) {
      try {
        await _sendPermissionResponse(
          approval.id,
          const RequestPermissionResponse(
            outcome: RequestPermissionOutcome.cancelled(),
          ),
        );
      } on Object catch (error, stackTrace) {
        permissionSendError ??= error;
        permissionSendStackTrace ??= stackTrace;
      }
    }

    _requireCurrentGeneration(generation);
    final cancelled = SessionStateMachine.cancelTurn(
      _requireSession(command.sessionId),
      completedAt: DateTime.now(),
    ).stateOrThrow;

    _storeSession(cancelled);
    if (permissionSendError != null) {
      Error.throwWithStackTrace(
        permissionSendError,
        permissionSendStackTrace ?? StackTrace.current,
      );
    }

    return cancelled.turns.last;
  }

  /// Отключает прежнее назначение до открытия следующего (D4).
  /// Даже отказ фабрики нового транспорта не должен оставить агенту доступ
  /// к локальным операциям или привязать его сессии к другому проекту.
  Future<void> disconnectWorkspace({Duration? closeTimeout}) async {
    if (_disposed) return;
    _generation++;
    final previous = _transport;
    _dropPendingApprovals('ACP workspace was disconnected.');
    _pendingPermissionRequests.clear();
    _handledPermissionRequests.clear();
    _failPendingRequests(
      const AcpClientApplicationException('ACP workspace was disconnected.'),
    );
    _resetTerminalOutputs(reason: 'connection_changed', publish: false);
    _sessions.clear();
    _sessionReplays.clear();
    _earlyUpdates.clear();
    _interruptedTurns.clear();
    _resumableSessions.clear();
    _resumedTurns.clear();
    if (_connectionState is! ClientConnectionDisconnected) {
      _transitionConnection(const ConnectionStateEvent.disconnect());
    }
    await Future.wait([
      _inboundSubscription.cancel(),
      _eventSubscription.cancel(),
      previous.close(timeout: closeTimeout),
      ..._pendingTerminalKills,
    ]);
  }

  /// Переподключение на транспорт из фабрики.
  ///
  /// Параллельные вызовы не сериализуются очередью. Начиная с
  /// [_replaceTransport] ядро само вытесняет устаревшую попытку поколением:
  /// она закрывает свой транспорт, не делает переходов автомата соединения и
  /// завершается `StateTransitionException`. Окно самой фабрики
  /// `createTransport()` остаётся заботой вызывающего: kit вытесняет попытку
  /// номером `_attempt` (`ClientWorkspace._reconnect`, `_isStale`), а `open`
  /// встроенного агента сериализует `EmbeddedTransportResolver` (`_tail`).
  /// Откат метки при сбое фабрики закрывает основные случаи наложения.
  Future<ClientConnectionState> reconnect(ReconnectCommand command) async {
    final createTransport = command.transportFactory ?? _reconnectTransport;
    if (createTransport == null) {
      throw const StateTransitionException(
        'reconnect requires a replacement transport factory',
      );
    }

    // Фабрика транспорта может долго открывать нового агента и при этом
    // освобождать прежнего (встроенный агент, D22 change
    // `require-project-folder`): выгрузка отменяет ход, и ответ
    // `session/prompt` приходит до `_replaceTransport`. Метка ставится до
    // фабрики, иначе ход закончился бы раньше замены и после `session/load`
    // (реплей без `stopReason`) показался бы «unknown», а не отменённым.
    final marked = _markActiveTurnsInterrupted();
    _logInterruptMark('turn_interrupt_marked', marked);
    final AcpTransport replacement;
    try {
      replacement = await createTransport();
    } on Object {
      // Откат только у сессий, чей ход ещё идёт: он остался на прежнем
      // транспорте, и чужая метка перезагрузила бы его отменённым без
      // причины. Ход, уже закончившийся в окне фабрики (выгрузка старого
      // агента отменила его, `_openSerialized` встроенного агента падает
      // позже), сохраняет метку: следующий `reconnect` загрузит его
      // отменённым, а не «unknown». Так же сохраняется метка, поставленная
      // обработчиком обрыва в этом окне.
      final rollback = {
        for (final id in marked)
          if (_sessions[id]?.activeTurn != null) id,
      };
      _interruptedTurns.removeAll(rollback);
      _logInterruptMark('turn_interrupt_mark_rolled_back', rollback);
      rethrow;
    }
    // Ядро закрыли, пока фабрика открывала транспорт: привязывать и запускать
    // его нельзя (иначе stdio-процесс агента осиротеет), только закрыть
    // (D12 change `add-client-process-shutdown-on-exit`).
    if (_disposed) {
      await _closeUnusedTransport(replacement);
      throw const AcpClientApplicationException('ACP application disposed.');
    }
    final generation = await _replaceTransport(
      replacement,
      closeTimeout: command.closeTimeout,
      terminalRunner: _runnerFor(command.terminal),
      remoteWorkspace: command.remoteWorkspace,
    );

    return _establishConnection(generation);
  }

  /// Запускает привязанный транспорт и выполняет ACP `initialize`,
  /// обязательный до любой операции с сессией
  /// (`docs/protocols/acp/protocol/02-Initialization.md`).
  ///
  /// [generation] — поколение, которое вернул [_replaceTransport] этой
  /// попытке. Почему: повторный `connect()`/`reconnect()` вытесняет попытку в
  /// любой точке ожидания после [_replaceTransport], а автомат соединения
  /// общий; без проверки `fail`/`ready` устаревшей попытки попали бы в
  /// [connectionStateChanges] во время подключения новой, и хост показал бы
  /// чужой сбой или мигающее «подключено» (требование «Явный автомат
  /// соединения» спецификации `acp-client-kit`, AGENTS.md §9). Вытесненная
  /// попытка не делает переходов и завершается `StateTransitionException`
  /// ([_requireCurrentGeneration]); её транспорт закроет замена новой
  /// попытки. Исходная ошибка вытесненной попытки пишется в журнал
  /// ([_requireCurrentAttempt], §16), чтобы причина не терялась.
  Future<ClientConnectionState> _establishConnection(int generation) async {
    // Продолжение после `await _replaceTransport` могло выполниться уже после
    // вытеснения: до первого перехода проверяем поколение.
    _requireCurrentGeneration(generation);
    // Новое соединение: `terminalId` нового агента совпадут со старыми, поэтому
    // снимки прежнего соединения удаляются до любых событий нового (D6).
    _resetTerminalOutputs(reason: 'connection_changed');
    if (_connectionState is! ClientConnectionDisconnected) {
      _transitionConnection(const ConnectionStateEvent.disconnect());
    }
    _transitionConnection(const ConnectionStateEvent.connect());

    try {
      await _transport.start();
    } on Object catch (error) {
      _requireCurrentAttempt(generation, 'start', error);
      _transitionConnection(
        ConnectionStateEvent.fail(
          reason: ConnectionFailureReason.startFailed,
          message: 'Failed to start ACP transport.',
          cause: error,
        ),
      );
      throw AcpClientApplicationException(
        'Failed to connect ACP transport.',
        cause: error,
      );
    }
    // Процесс агента завершает сам транспорт: [dispose] уже вызвал его
    // `close`, и мемоизированное закрытие подхватило запуск (D12, D13).
    if (_disposed) {
      throw const AcpClientApplicationException('ACP application disposed.');
    }
    _requireCurrentGeneration(generation);

    _transitionConnection(const ConnectionStateEvent.initialize());

    final InitializeResponse response;
    try {
      response = await _sendRequest<InitializeResponse>(
        method: initializeMethod,
        params: InitializeRequest(
          protocolVersion: supportedProtocolVersion,
          clientInfo: _clientInfo,
          clientCapabilities: ClientCapabilities(
            fs: FileSystemCapabilities(
              readTextFile: _textFileReader != null,
              writeTextFile: _textFileWriter != null,
            ),
            terminal: _terminalProcessRunner != null,
            meta: codelabClientExtensionsMetaFor(
              showBackgroundOutput: _showBackgroundOutput,
              terminal: _terminalProcessRunner != null,
            ),
          ),
        ),
      );
    } on Object catch (error) {
      // Замена транспорта новой попыткой роняет ожидающий `initialize`
      // ошибкой «transport was replaced»: это не сбой соединения, а
      // вытеснение, и `fail` в автомат не попадает.
      _requireCurrentAttempt(generation, 'initialize', error);
      _transitionConnection(
        ConnectionStateEvent.fail(
          reason: ConnectionFailureReason.protocolViolation,
          message: 'Failed to negotiate ACP protocol version.',
          cause: error,
        ),
      );
      rethrow;
    }

    // Ответ мог прийти до вытеснения, а продолжение — после него.
    _requireCurrentGeneration(generation);

    if (response.protocolVersion != supportedProtocolVersion) {
      final failure = UnsupportedProtocolVersionException(
        requestedVersion: supportedProtocolVersion,
        agentVersion: response.protocolVersion,
      );
      _transitionConnection(
        ConnectionStateEvent.fail(
          reason: ConnectionFailureReason.unsupportedProtocolVersion,
          message: failure.message,
        ),
      );
      await _transport.close();
      throw failure;
    }

    _transitionConnection(
      ConnectionStateEvent.ready(
        protocolVersion: response.protocolVersion,
        agentInfo: response.agentInfo,
        capabilities: response.agentCapabilities,
      ),
    );

    return _connectionState;
  }

  /// Как [_requireCurrentGeneration], но для ошибки попытки подключения:
  /// если попытку вытеснили, исходная [error] пишется в журнал до того, как
  /// её заменит `StateTransitionException` (§16: причина не теряется).
  ///
  /// Ошибка проходит редакцию секретов: сообщения транспортов могут
  /// содержать командную строку или заголовки.
  ///
  /// Текст ошибки агента — payload (D3, «Текст ошибки агента»): при базовой
  /// `metadataOnly` запись несёт только `error_class` и `error_code` (если
  /// причина — `JsonRpcError`), без `error`; при `full` — `error` с текстом
  /// после маскирования.
  void _requireCurrentAttempt(int generation, String phase, Object error) {
    if (generation != _generation) {
      _logger
          .bind({logComponentKey: clientComponent})
          .withCorrelation(connectionGeneration: generation)
          .debug(
            'attempt_superseded',
            context: {
              'phase': phase,
              'current_generation': _generation,
              // Текст ошибки агента — payload (D3): при `metadataOnly` в
              // журнал идут только класс и код, а не `toString()`.
              if (_basePayloadPolicy == ProtocolPayloadPolicy.full)
                'error': _redactor.redactText('$error')
              else
                ...failureMetadataContext(error),
            },
          );
    }
    _requireCurrentGeneration(generation);
  }

  void _transitionConnection(ConnectionStateEvent event) {
    final previousState = _connectionState;
    _connectionState = ConnectionStateMachine.reduce(
      _connectionState,
      event,
    ).stateOrThrow;

    // Structured lifecycle event (OBS-001) — single choke point for every
    // connection state transition, see `docs/architecture/observability.md`
    // §6.
    final connectionLogger = _logger
        .bind({logComponentKey: clientComponent})
        .withCorrelation(connectionGeneration: _generation);
    final logContext = {
      'from': previousState.runtimeType.toString(),
      'to': _connectionState.runtimeType.toString(),
    };
    if (_connectionState is ClientConnectionFailed) {
      connectionLogger.warning('connection_state_changed', context: logContext);
    } else {
      connectionLogger.info('connection_state_changed', context: logContext);
    }

    if (!_connectionStateController.isClosed) {
      _connectionStateController.add(_connectionState);
    }
    // Any terminal process left running belongs to a connection that is
    // now gone or about to be replaced — kill it here rather than at each
    // individual call site that can reach disconnected/failed (spontaneous
    // failure, the defensive reset `_establishConnection` performs before
    // every connect()/reconnect(), ...), see design.md, Decision 6.
    if (_connectionState is ClientConnectionDisconnected ||
        _connectionState is ClientConnectionFailed) {
      // Потоки `_codelab/terminal/output|exit` закрываем сразу: после разрыва
      // соединения уведомления по терминалу не отправляются (спека
      // acp-terminal-client, §9 AGENTS.md). Поколение при самопроизвольном
      // обрыве не растёт (оно меняется только в `_replaceTransport`), так что
      // без этого каждый шаг бил бы в мёртвый транспорт и писал ложную
      // диагностику error. Снимки вывода остаются — они нужны UI; подписки
      // на `changes` снимет `_resetTerminalOutputs` при новом соединении.
      // Новые терминалы после обрыва возможны только после reconnect/connect.
      // Поздний результат `terminal/create`, стартовавшего до обрыва, покрыт
      // счётчиком [_connectionLossEpoch]: ветка устаревшего результата
      // убивает такой процесс, в реестр он не попадает.
      _connectionLossEpoch++;
      // Reconnect открывает потоки заново только через новые `terminal/create`
      // (новое поколение), дублей подписок не возникает.
      for (final entries in _terminalOutputs.values) {
        entries.values.forEach(_stopTerminalStream);
      }
      final killing = _killAllTerminalProcesses(
        _TerminalKillReason.connectionClosed,
      );
      _pendingTerminalKills.add(killing);
      // `_killAllTerminalProcesses` ошибок не бросает (сбои изолированы), так
      // что `unawaited` не теряет ошибок (§12).
      unawaited(
        killing.whenComplete(() => _pendingTerminalKills.remove(killing)),
      );
    }
  }

  /// Помечает сессии с идущим ходом прерванными и возвращает те, что
  /// помечены впервые, чтобы вызывающий мог снять метку при отказе.
  ///
  /// Почему общий метод: метка нужна и до открытия нового транспорта
  /// ([reconnect]), и при самой замене ([_replaceTransport]) (D2 change
  /// `cancel-turn-on-ws-disconnect`).
  void _logInterruptMark(String event, Set<SessionId> ids) {
    for (final id in ids) {
      _logger
          .bind({logComponentKey: clientComponent})
          .withCorrelation(
            connectionGeneration: _generation,
            sessionId: id.value,
          )
          .debug(event);
    }
  }

  Set<SessionId> _markActiveTurnsInterrupted() => {
    for (final session in _sessions.values)
      if (session.activeTurn != null && _interruptedTurns.add(session.id))
        session.id,
  };

  /// Заменяет транспорт и возвращает поколение этой замены.
  ///
  /// Замены не сериализуются очередью, вместо этого каждая запоминает своё
  /// поколение: вторая замена, начатая, пока первая ждёт закрытия прежнего
  /// транспорта, делает первую устаревшей. Устаревшая замена закрывает
  /// свой транспорт, не привязывая его, и бросает `StateTransitionException`;
  /// иначе она привязала бы транспорт, а победитель перезаписал бы `_transport`
  /// без отмены подписок и закрытия — процесс агента осиротел бы (§9: у
  /// подписки один owner, reconnect не плодит подписки).
  Future<int> _replaceTransport(
    AcpTransport transport, {
    Duration? closeTimeout,
    TerminalProcessRunner? terminalRunner,
    required bool remoteWorkspace,
  }) async {
    // Поколение растёт до первого `await` ниже: операции, ещё идущие на
    // старом транспорте, увидят новое поколение, как только продолжатся,
    // даже если их продолжение запланировано, пока этот метод закрывает
    // старый транспорт (§9, поздние события).
    final generation = ++_generation;
    // Ход, шедший в момент замены, агент отменил вместе с соединением; ход
    // остаётся `running` до `session/load`, который и покажет его
    // отменённым (D2 change `cancel-turn-on-ws-disconnect`).
    _markActiveTurnsInterrupted();
    // Одобрения и карты запросов снимаются синхронно, до первого `await`:
    // иначе ответ пользователя успел бы уйти в старый транспорт, а одобрение
    // потом стало бы `cancelled` (агент получил бы allow, состояние —
    // cancelled), а устаревший id попал бы в `_handledPermissionRequests` и
    // проглотил бы запрос нового соединения с тем же JSON-RPC id (ровно один
    // ответ, AGENTS.md §10).
    _dropPendingApprovals('ACP transport was replaced.');
    _pendingPermissionRequests.clear();
    _handledPermissionRequests.clear();
    // До первого живого кадра у загруженной сессии нет activeTurn.
    // Следующая загрузка должна продолжить ожидание и в этом случае.
    _interruptedTurns.addAll(_resumableSessions);
    _resumableSessions.clear();
    _resumedTurns.clear();
    await _inboundSubscription.cancel();
    await _eventSubscription.cancel();
    _failPendingRequests(
      const AcpClientApplicationException('ACP transport was replaced.'),
    );
    // Ошибка закрытия прежнего транспорта не должна оставить переданный
    // [transport] без владельца: сначала разбираются ветки «ядро закрыто» и
    // «попытку вытеснили», потом ошибка пробрасывается. Подписки прежнего
    // транспорта уже сняты, а ошибка закрытия остаётся ошибкой этой попытки
    // (как и раньше); транспорт, который не привязан, закрывается всегда.
    Object? closeError;
    StackTrace? closeStackTrace;
    try {
      await _transport.close(timeout: closeTimeout);
    } on Object catch (error, stackTrace) {
      closeError = error;
      closeStackTrace = stackTrace;
    }

    // [dispose] мог прийти, пока закрывался прежний транспорт: новый не
    // привязывается и не запускается (D12 change
    // `add-client-process-shutdown-on-exit`).
    if (_disposed) {
      await _closeUnusedTransport(transport);
      throw const AcpClientApplicationException('ACP application disposed.');
    }
    // Пока закрывался прежний транспорт, пришла более новая замена: этот
    // транспорт проиграл и никому не принадлежит.
    if (generation != _generation) {
      await _closeUnusedTransport(transport);
      // Ошибка закрытия прежнего транспорта вытесненной попытки не
      // пробрасывается (её заменяет вытеснение), но в журнал попадает.
      if (closeError != null) {
        _requireCurrentAttempt(generation, 'replace', closeError);
      }
      _requireCurrentGeneration(generation);
    }
    if (closeError != null) {
      await _closeUnusedTransport(transport);
      Error.throwWithStackTrace(closeError, closeStackTrace!);
    }

    _transport = transport;
    // Раннер меняется вместе с транспортом и поколением: `initialize` нового
    // соединения и `terminal/create` нового агента видят один раннер (D6).
    _remoteWorkspace = remoteWorkspace;
    _terminalProcessRunner = remoteWorkspace ? null : terminalRunner;
    _bindTransport();
    return generation;
  }

  /// Закрывает транспорт, который так и не был привязан к ядру.
  ///
  /// Почему ошибки глотаются: исключение закрытия не должно заслонять
  /// причину отказа подключения («ядро закрыто»); `close()` не запущенного
  /// транспорта мгновенный (D12).
  Future<void> _closeUnusedTransport(AcpTransport transport) async {
    try {
      await transport.close();
    } on Object {
      // Нечего делать: транспорт не использовался и не принадлежит ядру.
    }
  }

  Future<ApprovalRequest> respondToPermission(
    RespondToPermissionCommand command,
  ) async {
    final generation = _generation;
    final session = _requireSession(command.sessionId);
    final activeTurn = session.activeTurn;
    final approval = activeTurn?.approvals[command.approvalId];
    if (activeTurn == null || approval == null || approval.isResolved) {
      throw const StateTransitionException('permission request is not pending');
    }

    final response = switch (command) {
      SelectPermissionCommand(:final optionId, :final meta) => () {
        _requirePermissionOption(approval, optionId);
        return RequestPermissionResponse(
          outcome: RequestPermissionOutcome.selected(
            optionId: optionId,
            meta: meta,
          ),
        );
      }(),
      CancelPermissionCommand(:final meta) => RequestPermissionResponse(
        outcome: const RequestPermissionOutcome.cancelled(),
        meta: meta,
      ),
    };

    await _sendPermissionResponse(command.approvalId, response);
    _requireCurrentGeneration(generation);

    final resolved = switch (command) {
      SelectPermissionCommand(:final optionId) =>
        SessionStateMachine.selectApproval(
          _requireSession(command.sessionId),
          approvalId: command.approvalId,
          optionId: optionId,
          resolvedAt: DateTime.now(),
        ).stateOrThrow,
      CancelPermissionCommand() => SessionStateMachine.cancelApproval(
        _requireSession(command.sessionId),
        approvalId: command.approvalId,
        resolvedAt: DateTime.now(),
      ).stateOrThrow,
    };

    _storeSession(resolved);
    return resolved.turns.last.approvals[command.approvalId]!;
  }

  /// Закрывает ядро клиента: снимает подписки, завершает terminal-процессы и
  /// закрывает транспорт.
  ///
  /// Почему параллельно: завершение процесса может занять до ~2 s
  /// (`SIGTERM` → `SIGKILL`), закрытие stdio-транспорта — ещё до 2+2 s; вместе
  /// друг за другом они выходят за общий предел выхода приложения (D4 change
  /// `add-client-process-shutdown-on-exit`). Порядок между ними ACP не
  /// задаёт, а входящая подписка снята до обоих шагов — агент уже не пришлёт
  /// `terminal/*`.
  ///
  /// Почему мемоизирован и окончателен (D12): вызов может прийти во время
  /// Connect, Reconnect или старта `terminal/create`. Первым синхронным
  /// действием ставится флаг «закрыто»; идущие операции видят его после
  /// своего `await`, не привязывают новый транспорт, не регистрируют
  /// запущенный процесс и завершаются `AcpClientApplicationException`.
  /// Повторный вызов возвращает тот же `Future`.
  ///
  /// Как использовать: composition root передаёт [closeTimeout] — предел
  /// корректного закрытия транспорта (`AcpTransport.close(timeout:)`); без
  /// него поведение прежнее. Повторный вызов не шлёт сигналов: реестр пуст.
  Future<void> dispose({Duration? closeTimeout}) {
    _disposed = true;
    return _disposing ??= _dispose(closeTimeout);
  }

  Future<void> _dispose(Duration? closeTimeout) async {
    // Синхронно, до первого `await`: выход процессов при завершении ниже не
    // должен ничего публиковать (D5, acp-terminal-client «Dispose во время
    // окна»).
    _resetTerminalOutputs(reason: 'dispose', publish: false, log: false);
    await _inboundSubscription.cancel();
    await _eventSubscription.cancel();
    _failPendingRequests(
      const AcpClientApplicationException('ACP application disposed.'),
    );
    _pendingPermissionRequests.clear();
    _handledPermissionRequests.clear();
    await Future.wait([
      _killAllTerminalProcesses(_TerminalKillReason.dispose),
      Future.wait(_pendingTerminalStarts.toList(growable: false)),
      Future.wait(_pendingTerminalKills.toList(growable: false)),
      _transport.close(timeout: closeTimeout),
    ]);
    await _diagnosticController.close();
    await _sessionController.close();
    await _usageController.close();
    await _backgroundController.close();
    await _frameController.close();
    await _connectionStateController.close();
  }

  Future<T> _sendRequest<T>({required String method, required Object params}) =>
      _exchange<T>(
        method: method,
        frame: (id) => encodeAcpRequest(id: id, method: method, params: params),
      );

  /// Запрос расширения CodeLab вне реестра методов ACP: [params] — готовый
  /// объект JSON, результат возвращается как есть (`Map`), без кодека.
  Future<Map<String, Object?>> _sendRawRequest({
    required String method,
    required Map<String, Object?> params,
  }) => _exchange<Map<String, Object?>>(
    method: method,
    frame: (id) =>
        JsonRpcMessage.request(id: id, method: method, params: params),
    raw: true,
  );

  /// Общая часть запроса: регистрация ожидания, отправка кадра [frame],
  /// таймаут и ожидание ответа.
  Future<T> _exchange<T>({
    required String method,
    required JsonRpcMessage Function(JsonRpcId id) frame,
    bool raw = false,
  }) async {
    final id = JsonRpcId.integer(_nextRequestId++);
    final pending = _PendingAcpRequest(method, raw: raw);
    _pendingRequests[id] = pending;

    try {
      await _sendTracedMessage(frame(id));
    } on Object catch (error) {
      _pendingRequests.remove(id);
      _recordDiagnostic(
        message: 'Failed to send ACP request $method.',
        severity: DiagnosticSeverity.error,
        source: 'application.protocol',
        cause: error,
        context: {'method': method, 'requestId': id.toJsonValue()},
      );
      throw AcpClientApplicationException(
        'Failed to send ACP request $method.',
        cause: error,
      );
    }

    // Таймер снимает запрос, если агент молчит: ответ после этого
    // [_completePendingRequest] уже не найдёт и только запишет в журнал.
    final timer = method == sessionPromptMethod
        ? null
        : Timer(_requestTimeout, () {
            if (!identical(_pendingRequests[id], pending)) {
              return;
            }
            _pendingRequests.remove(id);
            _logger
                .bind({logComponentKey: protocolComponent})
                .withCorrelation(
                  connectionGeneration: _generation,
                  requestId: id.toJsonValue().toString(),
                )
                .warning(
                  'request_timeout',
                  context: {
                    'method': method,
                    'timeout_ms': _requestTimeout.inMilliseconds,
                  },
                );
            pending.completeError(
              AcpRequestTimeoutException(
                method: method,
                timeout: _requestTimeout,
              ),
            );
          });
    final Object result;
    try {
      result = await pending.future;
    } finally {
      timer?.cancel();
    }
    if (result is T) {
      return result as T;
    }

    throw AcpClientApplicationException(
      'ACP response for $method decoded to ${result.runtimeType}, expected $T.',
    );
  }

  Future<void> _sendNotification({
    required String method,
    required Object params,
  }) async {
    try {
      await _sendTracedMessage(
        encodeAcpNotification(method: method, params: params),
      );
    } on Object catch (error) {
      _recordDiagnostic(
        message: 'Failed to send ACP notification $method.',
        severity: DiagnosticSeverity.error,
        source: 'application.protocol',
        cause: error,
        context: {'method': method},
      );
      throw AcpClientApplicationException(
        'Failed to send ACP notification $method.',
        cause: error,
      );
    }
  }

  /// Отправляет [message] транспорту, предварительно записав кадр и запись
  /// трассы `protocol_message` (design.md change `redesign-protocol-pane`,
  /// D2): единственная точка для всех исходящих ACP-сообщений, вместо
  /// `_transport.send(...)` везде в этом классе.
  Future<void> _sendTracedMessage(JsonRpcMessage message) {
    _traceProtocolMessage(ProtocolFrameDirection.outbound, message);
    return _transport.send(message);
  }

  /// Строит кадр, публикует его и пишет запись `protocol_message`.
  ///
  /// Почему вместе: размер и поля кадра считаются один раз для кадра и
  /// трассы (D2). Запись `protocol_message` несёт `payload` только при
  /// базовой `full` — Trace её не меняет (D3, D17); при сбое построения
  /// кадра запись идёт без `size` и без `payload`, а кадр не публикуется.
  void _traceProtocolMessage(
    ProtocolFrameDirection direction,
    JsonRpcMessage message,
  ) {
    final recorded = _frameRecorder.record(
      direction,
      message,
      generation: _generation,
      payloads: _framePolicy,
    );
    final frame = recorded.frame;
    if (frame != null) {
      if (!_frameController.isClosed) {
        _frameController.add(frame);
      }
    } else {
      _logger.debug(
        'protocol_frame.build_failed',
        context: {
          'method': ?recorded.method,
          'error_class': recorded.failure.runtimeType.toString(),
        },
      );
    }
    _protocolTraceLogger
        .withCorrelation(
          connectionGeneration: _generation,
          sessionId: recorded.sessionId,
          requestId: recorded.requestId,
        )
        .trace(
          'protocol_message',
          context: {
            'direction': direction.name,
            'kind': recorded.kind.name,
            'method': ?recorded.method,
            'size': ?recorded.size,
            if (frame != null &&
                _basePayloadPolicy == ProtocolPayloadPolicy.full)
              'payload': message.toJson(),
          },
        );
  }

  void _bindTransport() {
    final boundGeneration = _generation;
    _inboundSubscription = _transport.inbound.listen((message) {
      if (boundGeneration != _generation) {
        _logStaleEvent('inbound_message', boundGeneration);
        return;
      }
      _traceProtocolMessage(ProtocolFrameDirection.inbound, message);
      _handleInboundMessage(message);
    });
    _eventSubscription = _transport.events.listen((event) {
      if (boundGeneration != _generation) {
        _logStaleEvent('transport_event', boundGeneration);
        return;
      }
      _handleTransportEvent(event);
    });
  }

  /// Logs an event discarded because it belongs to a superseded transport
  /// generation — see `docs/architecture/observability.md` §20. Tagged
  /// with [eventGeneration] (the stale event's own generation), not the
  /// current one, so it can be told apart from the connection that
  /// superseded it.
  ///
  /// Для устаревших ответов на `terminal/*` вызывающий добавляет [method] и
  /// [requestId] запроса (§16): без них нельзя понять, какой запрос остался
  /// без ответа. Оба поля — не секреты. [reason] по умолчанию
  /// `stale_generation`; `connection_lost` — обрыв без смены поколения.
  void _logStaleEvent(
    String kind,
    int eventGeneration, {
    String? method,
    JsonRpcId? requestId,
    String? reason,
  }) {
    _logger
        .bind({logComponentKey: transportComponent})
        .withCorrelation(connectionGeneration: eventGeneration)
        .debug(
          'event_ignored',
          context: {
            'reason': reason ?? 'stale_generation',
            'kind': kind,
            'method': ?method,
            'request_id': ?requestId?.toJsonValue().toString(),
          },
        );
  }

  /// Снимает ожидающие одобрения: запрос принадлежит оборванному соединению.
  ///
  /// Почему: ответ на `session/request_permission` возможен только в том
  /// соединении, которое его прислало (D22 change `require-project-folder`);
  /// без снятия сессия, не восстановленная в новом соединении, навсегда
  /// сохраняла бы одобрение, на которое некуда ответить, а позднее решение
  /// ушло бы в чужое соединение (AGENTS.md §9, §10).
  ///
  /// Для чего: источник истины сессии — одобрение становится `cancelled`
  /// (ход возвращается из `awaitingApproval`), поэтому проекции хостов,
  /// `respondToPermission` и `session/load` видят одно состояние. Следующий
  /// `session/load` пересоберёт ход по реплею агента. Журнал содержит только
  /// идентификаторы, без аргументов вызова.
  void _dropPendingApprovals(String reason) {
    final dropped = <(AcpSession, ApprovalRequest)>[];
    for (final session in _sessions.values.toList(growable: false)) {
      var updated = session;
      for (final turn in session.turns) {
        for (final approval in turn.approvals.values) {
          if (approval.status != ApprovalStatus.pending) {
            continue;
          }
          final result = SessionStateMachine.cancelApproval(
            updated,
            approvalId: approval.id,
            resolvedAt: DateTime.now(),
          );
          if (result is AppliedStateTransition<AcpSession>) {
            updated = result.state;
            dropped.add((session, approval));
          }
        }
      }
      if (!identical(updated, session)) {
        _storeSession(updated);
      }
    }
    // Журнал пишется после цикла: `_recordDiagnostic` пересохраняет сессии из
    // `_sessions`, и запись внутри цикла была бы затёрта последующим
    // `_storeSession(updated)` копией без неё.
    for (final (session, approval) in dropped) {
      _recordDiagnostic(
        message: 'Pending permission request dropped: $reason',
        severity: DiagnosticSeverity.warning,
        source: 'application.permission',
        sessionId: session.id.value,
        toolCallId: approval.toolCall.id.value,
        context: {
          'sessionId': session.id.value,
          'approvalId': approval.id.value,
          'toolCallId': approval.toolCall.id.value,
        },
      );
    }
  }

  void _failPendingRequests(Object error) {
    for (final pending in _pendingRequests.values) {
      pending.completeError(error);
    }
    _pendingRequests.clear();
  }

  void _handleInboundMessage(JsonRpcMessage message) {
    switch (message) {
      case JsonRpcResponse():
        _completePendingRequest(message);
      case JsonRpcRequest(method: sessionRequestPermissionMethod):
        _handlePermissionRequest(message);
      case JsonRpcRequest(method: fsReadTextFileMethod):
        unawaited(_handleReadTextFileRequest(message));
      case JsonRpcRequest(method: fsWriteTextFileMethod):
        unawaited(_handleWriteTextFileRequest(message));
      case JsonRpcRequest(method: terminalCreateMethod):
        unawaited(_handleCreateTerminalRequest(message));
      case JsonRpcRequest(method: terminalOutputMethod):
        unawaited(_handleTerminalOutputRequest(message));
      case JsonRpcRequest(method: terminalWaitForExitMethod):
        unawaited(_handleWaitForTerminalExitRequest(message));
      case JsonRpcRequest(method: terminalKillMethod):
        unawaited(_handleKillTerminalCommandRequest(message));
      case JsonRpcRequest(method: terminalReleaseMethod):
        unawaited(_handleReleaseTerminalRequest(message));
      case JsonRpcNotification(method: sessionUpdateMethod):
        _handleSessionUpdate(message);
      case JsonRpcNotification(method: usageNotificationMethod):
        _handleUsageNotification(message);
      case JsonRpcNotification(
        method: backgroundOutputNotificationMethod ||
            backgroundExitNotificationMethod,
      ):
        _handleBackgroundNotification(message);
      case JsonRpcNotification():
        // A notification gets no reply, so an unknown one (e.g. a custom
        // `_vendor/...` extension) is simply not our concern.
        break;
      case JsonRpcRequest():
        unawaited(_rejectUnsupportedRequest(message));
    }
  }

  /// Answers a request this client does not handle with `-32601 Method not
  /// found`. JSON-RPC requires a reply to every request, and ACP spells this
  /// out for unrecognized custom methods (`15-Extensibility.md`); staying
  /// silent would leave the agent waiting forever. Only the method and id are
  /// logged: the params of an unknown request may carry secrets.
  Future<void> _rejectUnsupportedRequest(JsonRpcRequest request) async {
    _recordDiagnostic(
      message: 'Rejected unsupported agent request ${request.method}.',
      severity: DiagnosticSeverity.warning,
      source: 'application.protocol',
      context: {
        'method': request.method,
        'requestId': request.id.toJsonValue(),
      },
    );
    await _sendAcpMethodError(
      request.id,
      method: request.method,
      error: AcpProtocolError.unknownMethod(request.method),
    );
  }

  void _completePendingRequest(JsonRpcResponse response) {
    final pending = _pendingRequests.remove(response.id);
    if (pending == null) {
      // Запрос уже снят — по таймауту или при замене транспорта; поздний
      // ответ состояние не меняет (spec acp-protocol-client «Таймаут
      // исходящих запросов»).
      _logger
          .bind({logComponentKey: protocolComponent})
          .withCorrelation(
            connectionGeneration: _generation,
            requestId: response.id.toJsonValue().toString(),
          )
          .debug('response_ignored', context: {'reason': 'no_pending_request'});
      return;
    }
    final agentError = response.error;
    if (agentError != null) {
      // Текст ответа-ошибки агента — payload (D3, «Текст ошибки агента»):
      // при `metadataOnly` запись журнала несёт метод, id, код и стандартное
      // имя, а текст агента получает только вызывающий через исключение.
      final metadataOnly =
          _basePayloadPolicy == ProtocolPayloadPolicy.metadataOnly;
      _recordDiagnostic(
        message:
            'ACP request ${pending.method} failed: '
            '${metadataOnly ? describeFailureMetadata(agentError) : agentError.message}',
        severity: DiagnosticSeverity.error,
        source: 'application.protocol',
        cause: agentError,
        requestId: response.id.toJsonValue().toString(),
        context: {
          'method': pending.method,
          'requestId': response.id.toJsonValue(),
          if (metadataOnly)
            ...failureMetadataContext(agentError)
          else
            'error': agentError.toJson(),
        },
      );
      pending.completeError(
        AcpClientApplicationException(
          'ACP request ${pending.method} failed: ${agentError.message}',
          cause: agentError,
        ),
      );
      return;
    }

    try {
      if (pending.raw) {
        final result = response.result;
        if (result is! Map) {
          throw JsonRpcProtocolException.invalidShape(
            'the result of ${pending.method} must be an object.',
          );
        }
        pending.complete(Map<String, Object?>.from(result));
        return;
      }
      pending.complete(
        decodeAcpResponseResult(method: pending.method, response: response),
      );
    } on Object catch (error) {
      _recordDiagnostic(
        message: 'Failed to decode ACP response for ${pending.method}.',
        severity: DiagnosticSeverity.error,
        source: 'application.protocol',
        cause: error,
        requestId: response.id.toJsonValue().toString(),
        context: {
          'method': pending.method,
          'requestId': response.id.toJsonValue(),
          ..._rawPayloadContext('result', response.result),
        },
      );
      pending.completeError(
        AcpClientApplicationException(
          'Failed to decode ACP response for ${pending.method}.',
          cause: error,
        ),
      );
    }
  }

  void _handlePermissionRequest(JsonRpcRequest request) {
    try {
      final permissionRequest =
          decodeAcpRequestParams(request) as RequestPermissionRequest;
      final approvalId = _approvalRequestId(request.id);
      if (_handledPermissionRequests.contains(approvalId)) {
        return;
      }

      // До проверки активного хода: запрос, отвеченный `cancelled` из-за
      // отсутствия хода, тоже фиксируется (D4).
      final toolKindUnrecognized = _logUnrecognizedToolKind(
        rawToolCall: _rawField(request.params, 'toolCall'),
        method: request.method,
        sessionId: permissionRequest.sessionId.value,
        toolCallId: permissionRequest.toolCall.toolCallId.value,
      );

      // После переподключения агент заново шлёт ожидающий запрос с новым id
      // (§13.5, шаг 8): он возобновляет прерванный ход (D5).
      final known = _sessions[permissionRequest.sessionId];
      final session = known == null ? null : _resumeTurnIfAwaited(known);
      final activeTurn = session?.activeTurn;
      // A cancelling turn answers late permission requests `cancelled` like
      // a missing turn (05-Prompt Turn.md#cancellation).
      if (session == null ||
          activeTurn == null ||
          activeTurn.status == PromptTurnStatus.cancelling) {
        _sendCancelledPermissionResponse(request.id);
        _handledPermissionRequests.add(approvalId);
        return;
      }

      final toolCall = _toolCallRecordFromUpdate(
        permissionRequest.toolCall,
        known: activeTurn.toolCalls[permissionRequest.toolCall.toolCallId],
        toolKindUnrecognized: toolKindUnrecognized,
      );
      final approval = ApprovalRequest(
        id: approvalId,
        sessionId: permissionRequest.sessionId,
        turnId: activeTurn.id,
        toolCall: toolCall,
        options: permissionRequest.options,
        riskLevel: toolCall.riskLevel,
        // Ключ `subagent` в запросе — сведения о спрашивающем потомке, не о
        // вызове `agent` (D43 п. 1): в `toolCall.subagentMeta` не попадает.
        subagentRequester: subagentMetaOf(permissionRequest.toolCall.meta),
        critical:
            _isCritical(permissionRequest.meta) ||
            _isCritical(permissionRequest.toolCall.meta),
        requestedAt: DateTime.now(),
      );
      final next = SessionStateMachine.requestApproval(
        session,
        approval,
      ).stateOrThrow;

      _pendingPermissionRequests[approval.id] = _PendingPermissionRequest(
        requestId: request.id,
      );
      _handledPermissionRequests.add(approval.id);
      _storeSession(next);
    } on Object catch (error) {
      _sendCancelledPermissionResponse(request.id);
      _recordDiagnostic(
        message: 'Failed to handle ACP permission request.',
        severity: DiagnosticSeverity.error,
        source: 'application.permission',
        cause: error,
        context: {
          'method': request.method,
          'requestId': request.id.toJsonValue(),
          ..._rawPayloadContext('params', request.params),
        },
      );
    }
  }

  /// Handles an incoming `fs/read_text_file` request — no approval step (see
  /// `openspec/changes/add-acp-fs-client-support/design.md`, Decision 1):
  /// working-directory containment is the only gate.
  Future<void> _handleReadTextFileRequest(JsonRpcRequest request) async {
    final generation = _generation;
    final lossEpoch = _connectionLossEpoch;
    final reader = _textFileReader;
    if (reader == null) {
      await _sendAcpMethodError(
        request.id,
        generation: generation,
        lossEpoch: lossEpoch,
        method: fsReadTextFileMethod,
        error: const AcpProtocolError.internalError(
          'fs/read_text_file is not supported by this client.',
        ),
      );
      return;
    }

    try {
      final readRequest =
          decodeAcpRequestParams(request) as ReadTextFileRequest;
      final session = _sessions[readRequest.sessionId];
      if (session == null) {
        await _sendAcpMethodError(
          request.id,
          generation: generation,
          lossEpoch: lossEpoch,
          method: fsReadTextFileMethod,
          error: AcpProtocolError.invalidAcpParams(
            method: fsReadTextFileMethod,
            message: 'Unknown session "${readRequest.sessionId.value}".',
          ),
        );
        return;
      }

      final resolvedPath = resolveWithinWorkingDirectory(
        path: readRequest.path,
        workingDirectory: session.cwd,
      );
      final content = await reader.readText(
        path: resolvedPath,
        line: readRequest.line,
        limit: readRequest.limit,
      );
      await _sendOperationResponse(
        generation,
        fsReadTextFileMethod,
        encodeAcpResponse(
          id: request.id,
          method: fsReadTextFileMethod,
          result: ReadTextFileResponse(content: content),
        ),
        lossEpoch: lossEpoch,
      );
    } on PathOutsideWorkingDirectoryFailure catch (error) {
      _recordDiagnostic(
        message: 'Rejected fs/read_text_file outside working directory.',
        severity: DiagnosticSeverity.warning,
        source: 'application.fs',
        context: {'requestId': request.id.toJsonValue()},
      );
      await _sendAcpMethodError(
        request.id,
        generation: generation,
        lossEpoch: lossEpoch,
        method: fsReadTextFileMethod,
        error: AcpProtocolError.invalidAcpParams(
          method: fsReadTextFileMethod,
          message: error.toString(),
        ),
      );
    } on FsNotFoundFailure catch (error) {
      await _sendAcpMethodError(
        request.id,
        generation: generation,
        lossEpoch: lossEpoch,
        method: fsReadTextFileMethod,
        error: AcpProtocolError.resourceNotFound('$error'),
      );
    } on FsIoFailure catch (error) {
      await _sendAcpMethodError(
        request.id,
        generation: generation,
        lossEpoch: lossEpoch,
        method: fsReadTextFileMethod,
        error: AcpProtocolError.internalError(error.message),
      );
    } on Object catch (error) {
      _recordDiagnostic(
        message: 'Failed to handle ACP fs/read_text_file request.',
        severity: DiagnosticSeverity.error,
        source: 'application.fs',
        cause: error,
        context: {'requestId': request.id.toJsonValue()},
      );
      await _sendAcpMethodError(
        request.id,
        generation: generation,
        lossEpoch: lossEpoch,
        method: fsReadTextFileMethod,
        error: AcpProtocolError.internalError('Failed to read file: $error'),
      );
    }
  }

  /// Handles an incoming `fs/write_text_file` request — see
  /// [_handleReadTextFileRequest] for why there is no approval step.
  Future<void> _handleWriteTextFileRequest(JsonRpcRequest request) async {
    final generation = _generation;
    final lossEpoch = _connectionLossEpoch;
    final writer = _textFileWriter;
    if (writer == null) {
      await _sendAcpMethodError(
        request.id,
        generation: generation,
        lossEpoch: lossEpoch,
        method: fsWriteTextFileMethod,
        error: const AcpProtocolError.internalError(
          'fs/write_text_file is not supported by this client.',
        ),
      );
      return;
    }

    try {
      final writeRequest =
          decodeAcpRequestParams(request) as WriteTextFileRequest;
      final session = _sessions[writeRequest.sessionId];
      if (session == null) {
        await _sendAcpMethodError(
          request.id,
          generation: generation,
          lossEpoch: lossEpoch,
          method: fsWriteTextFileMethod,
          error: AcpProtocolError.invalidAcpParams(
            method: fsWriteTextFileMethod,
            message: 'Unknown session "${writeRequest.sessionId.value}".',
          ),
        );
        return;
      }

      final resolvedPath = resolveWithinWorkingDirectory(
        path: writeRequest.path,
        workingDirectory: session.cwd,
      );
      await writer.writeText(path: resolvedPath, content: writeRequest.content);
      _recordDiagnostic(
        message: 'Wrote file via fs/write_text_file.',
        severity: DiagnosticSeverity.info,
        source: 'application.fs',
        context: {
          'sessionId': writeRequest.sessionId.value,
          'requestId': request.id.toJsonValue(),
        },
      );
      await _sendOperationResponse(
        generation,
        fsWriteTextFileMethod,
        encodeAcpResponse(
          id: request.id,
          method: fsWriteTextFileMethod,
          result: const WriteTextFileResponse(),
        ),
        lossEpoch: lossEpoch,
      );
    } on PathOutsideWorkingDirectoryFailure catch (error) {
      _recordDiagnostic(
        message: 'Rejected fs/write_text_file outside working directory.',
        severity: DiagnosticSeverity.warning,
        source: 'application.fs',
        context: {'requestId': request.id.toJsonValue()},
      );
      await _sendAcpMethodError(
        request.id,
        generation: generation,
        lossEpoch: lossEpoch,
        method: fsWriteTextFileMethod,
        error: AcpProtocolError.invalidAcpParams(
          method: fsWriteTextFileMethod,
          message: error.toString(),
        ),
      );
    } on FsIoFailure catch (error) {
      await _sendAcpMethodError(
        request.id,
        generation: generation,
        lossEpoch: lossEpoch,
        method: fsWriteTextFileMethod,
        error: AcpProtocolError.internalError(error.message),
      );
    } on Object catch (error) {
      _recordDiagnostic(
        message: 'Failed to handle ACP fs/write_text_file request.',
        severity: DiagnosticSeverity.error,
        source: 'application.fs',
        cause: error,
        context: {'requestId': request.id.toJsonValue()},
      );
      await _sendAcpMethodError(
        request.id,
        generation: generation,
        lossEpoch: lossEpoch,
        method: fsWriteTextFileMethod,
        error: AcpProtocolError.internalError('Failed to write file: $error'),
      );
    }
  }

  /// `true`, если соединение уже потеряно: Failed, либо Disconnected после
  /// хотя бы одной потери ([_connectionLossEpoch] > 0).
  ///
  /// Почему: обрыв без переподключения не меняет поколение, а кадр запроса
  /// `terminal/*` мог дождаться в очереди inbound уже после него; обработчик
  /// взял бы свежую эпоху и ответил в мёртвый транспорт (§9). В этих
  /// состояниях `_killAllTerminalProcesses` уже отработал. Начальное
  /// Disconnected без единой потери (ядро без `connect`, транспорт привязан
  /// напрямую) обрывом не считается: запросы там обрабатываются как раньше.
  bool get _isTerminalConnectionDead =>
      _connectionState is ClientConnectionFailed ||
      (_connectionState is ClientConnectionDisconnected &&
          _connectionLossEpoch > 0);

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
  /// (Failed/Disconnected без смены поколения, [_connectionLossEpoch]),
  /// процесс завершается, в реестр не попадает, ответа нет, а в журнал пишется
  /// `event_ignored` с методом и id запроса (D12, D15, §9).
  Future<void> _handleCreateTerminalRequest(JsonRpcRequest request) async {
    // Поколение запроса: ответ уходит только в его соединение (D15).
    final generation = _generation;
    // Эпоха потери соединения на момент запроса: обрыв без смены поколения
    // за время `runner.start` делает результат устаревшим (см. ниже).
    final lossEpoch = _connectionLossEpoch;
    // Кадр мог дождаться в очереди inbound уже после обрыва: фильтр
    // `_bindTransport` сверяет только поколение, а оно при обрыве не растёт.
    // Запускать процесс для умершего соединения нельзя (он дожил бы до
    // dispose), отвечать некому — отбрасываем так же, как устаревший
    // результат ниже (`event_ignored`, без ответа). Отказ — в Failed и в
    // Disconnected после потери соединения (эпоха > 0), где
    // `_killAllTerminalProcesses` уже отработал. Начальное Disconnected без
    // единой потери (ядро без `connect`, транспорт привязан напрямую) не
    // считается обрывом: в нём запросы обрабатываются как раньше.
    if (_isTerminalConnectionDead) {
      _logStaleEvent(
        'terminal_create_request',
        generation,
        method: terminalCreateMethod,
        requestId: request.id,
        reason: 'connection_lost',
      );
      return;
    }
    final runner = _terminalProcessRunner;
    if (runner == null) {
      await _sendAcpMethodError(
        request.id,
        generation: generation,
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
      final session = _sessions[createRequest.sessionId];
      if (session == null) {
        await _sendAcpMethodError(
          request.id,
          generation: generation,
          method: terminalCreateMethod,
          error: AcpProtocolError.invalidAcpParams(
            method: terminalCreateMethod,
            message: 'Unknown session "${createRequest.sessionId.value}".',
          ),
        );
        return;
      }

      final resolvedCwd = createRequest.cwd == null
          ? session.cwd
          : resolveWithinWorkingDirectory(
              path: createRequest.cwd!,
              workingDirectory: session.cwd,
            );

      // Старт и возможное завершение «опоздавшего» процесса — один `Future`
      // в [_pendingTerminalStarts]: [dispose] ждёт его, иначе процесс,
      // запущенный после очистки реестра, остался бы без владельца (D12).
      final startSettled = Completer<void>();
      _pendingTerminalStarts.add(startSettled.future);
      final TerminalId terminalId;
      _TerminalOutputEntry? streamEntry;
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
        // стартовал: реестр уже очищен (`_killAllTerminalProcesses` убивает
        // лишь зарегистрированное), регистрировать нельзя, ответ некому.
        if (_disposed ||
            generation != _generation ||
            lossEpoch != _connectionLossEpoch) {
          // Сначала запускаем завершение, потом журнал в `try`: сбой
          // логгера не должен оставить процесс без владельца (D15).
          final killing = _killIsolated(handle);
          try {
            _logStaleEvent(
              'terminal_create_result',
              generation,
              method: terminalCreateMethod,
              requestId: request.id,
              reason: !_disposed && generation == _generation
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
        streamEntry = _registerTerminalOutput(
          createRequest.sessionId,
          terminalId,
          handle,
        );
        streamName = _requestedTerminalStream(createRequest.meta);
      } finally {
        startSettled.complete();
        _pendingTerminalStarts.remove(startSettled.future);
      }

      // `args` и `env` в диагностику не пишутся и не маскируются: агент передаёт
      // в `args` оболочки всю команду (`-c 'TOKEN=… ./deploy'`), а запись уходит
      // в поток, буфер и журнал (D10 change `show-embedded-exec-output`).
      _recordDiagnostic(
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

      final responseSent = _sendOperationResponse(
        generation,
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
      if (streamName != null && _terminalEventsNegotiated) {
        _startTerminalStream(
          createRequest.sessionId,
          streamEntry,
          streamName,
          generation,
        );
      }
      await responseSent;
    } on PathOutsideWorkingDirectoryFailure catch (error) {
      _recordDiagnostic(
        message: 'Rejected terminal/create outside working directory.',
        severity: DiagnosticSeverity.warning,
        source: 'application.terminal',
        context: {'requestId': request.id.toJsonValue()},
      );
      await _sendAcpMethodError(
        request.id,
        generation: generation,
        method: terminalCreateMethod,
        error: AcpProtocolError.invalidAcpParams(
          method: terminalCreateMethod,
          message: error.toString(),
        ),
      );
    } on TerminalStartFailure catch (error) {
      await _sendAcpMethodError(
        request.id,
        generation: generation,
        method: terminalCreateMethod,
        error: AcpProtocolError.internalError(error.message),
      );
    } on Object catch (error) {
      _recordDiagnostic(
        message: 'Failed to handle ACP terminal/create request.',
        severity: DiagnosticSeverity.error,
        source: 'application.terminal',
        cause: error,
        context: {'requestId': request.id.toJsonValue()},
      );
      await _sendAcpMethodError(
        request.id,
        generation: generation,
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
  Future<void> _handleTerminalOutputRequest(JsonRpcRequest request) async {
    // Поколение запроса: ответ уходит только в его соединение (D15).
    final generation = _generation;
    if (_terminalProcessRunner == null) {
      await _sendAcpMethodError(
        request.id,
        generation: generation,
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

      await _sendOperationResponse(
        generation,
        terminalOutputMethod,
        encodeAcpResponse(
          id: request.id,
          method: terminalOutputMethod,
          result: TerminalOutputResponse(
            output: handle.output,
            truncated: handle.truncated,
            exitStatus: _terminalExitStatus(handle.state),
          ),
        ),
      );
    } on UnknownTerminalFailure catch (error) {
      await _sendAcpMethodError(
        request.id,
        generation: generation,
        method: terminalOutputMethod,
        error: AcpProtocolError.invalidAcpParams(
          method: terminalOutputMethod,
          message: error.toString(),
        ),
      );
    } on Object catch (error) {
      _recordDiagnostic(
        message: 'Failed to handle ACP terminal/output request.',
        severity: DiagnosticSeverity.error,
        source: 'application.terminal',
        cause: error,
        context: {'requestId': request.id.toJsonValue()},
      );
      await _sendAcpMethodError(
        request.id,
        generation: generation,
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
  Future<void> _handleWaitForTerminalExitRequest(JsonRpcRequest request) async {
    // Поколение запроса: ответ уходит только в его соединение (D15).
    final generation = _generation;
    // Эпоха потери соединения на момент запроса: обрыв без смены поколения
    // за время ожидания процесса делает ответ устаревшим (§9).
    final lossEpoch = _connectionLossEpoch;
    // Кадр дождался в очереди после обрыва: отвечать некому (как у
    // `terminal/create`, см. [_isTerminalConnectionDead]).
    if (_isTerminalConnectionDead) {
      _logStaleEvent(
        'terminal_response',
        generation,
        method: terminalWaitForExitMethod,
        requestId: request.id,
        reason: 'connection_lost',
      );
      return;
    }
    if (_terminalProcessRunner == null) {
      await _sendAcpMethodError(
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
        // A conformant TerminalProcessRunner.waitForExit() never resolves
        // before the process exits — a `running()` result here is an
        // adapter bug, not a normal outcome, so it is reported like any
        // other unexpected failure rather than silently coerced.
        TerminalProcessRunning() => throw const AcpClientApplicationException(
          'terminal process runner resolved waitForExit() while still '
          'running.',
        ),
      };
      await _sendOperationResponse(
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
      await _sendAcpMethodError(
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
      _recordDiagnostic(
        message: 'Failed to handle ACP terminal/wait_for_exit request.',
        severity: DiagnosticSeverity.error,
        source: 'application.terminal',
        cause: error,
        context: {'requestId': request.id.toJsonValue()},
      );
      await _sendAcpMethodError(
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
  Future<void> _handleKillTerminalCommandRequest(JsonRpcRequest request) async {
    // Поколение запроса: ответ уходит только в его соединение (D15).
    final generation = _generation;
    // Эпоха потери соединения на момент запроса: обрыв без смены поколения
    // за время ожидания процесса делает ответ устаревшим (§9).
    final lossEpoch = _connectionLossEpoch;
    // Кадр дождался в очереди после обрыва: отвечать некому (как у
    // `terminal/create`, см. [_isTerminalConnectionDead]).
    if (_isTerminalConnectionDead) {
      _logStaleEvent(
        'terminal_response',
        generation,
        method: terminalKillMethod,
        requestId: request.id,
        reason: 'connection_lost',
      );
      return;
    }
    if (_terminalProcessRunner == null) {
      await _sendAcpMethodError(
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

      await _sendOperationResponse(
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
      await _sendAcpMethodError(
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
      _recordDiagnostic(
        message: 'Failed to handle ACP terminal/kill request.',
        severity: DiagnosticSeverity.error,
        source: 'application.terminal',
        cause: error,
        context: {'requestId': request.id.toJsonValue()},
      );
      await _sendAcpMethodError(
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
  Future<void> _handleReleaseTerminalRequest(JsonRpcRequest request) async {
    // Поколение запроса: ответ уходит только в его соединение (D15).
    final generation = _generation;
    // Эпоха потери соединения на момент запроса: обрыв без смены поколения
    // за время ожидания процесса делает ответ устаревшим (§9).
    final lossEpoch = _connectionLossEpoch;
    // Кадр дождался в очереди после обрыва: отвечать некому (как у
    // `terminal/create`, см. [_isTerminalConnectionDead]).
    if (_isTerminalConnectionDead) {
      _logStaleEvent(
        'terminal_response',
        generation,
        method: terminalReleaseMethod,
        requestId: request.id,
        reason: 'connection_lost',
      );
      return;
    }
    if (_terminalProcessRunner == null) {
      await _sendAcpMethodError(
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
      _markTerminalOutputReleased(
        releaseRequest.sessionId,
        releaseRequest.terminalId,
        handle,
      );

      await _sendOperationResponse(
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
      await _sendAcpMethodError(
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
      _recordDiagnostic(
        message: 'Failed to handle ACP terminal/release request.',
        severity: DiagnosticSeverity.error,
        source: 'application.terminal',
        cause: error,
        context: {'requestId': request.id.toJsonValue()},
      );
      await _sendAcpMethodError(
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

  TerminalExitStatus? _terminalExitStatus(TerminalProcessState state) {
    return switch (state) {
      TerminalProcessRunning() => null,
      TerminalProcessExited(:final exitCode, :final signal) =>
        TerminalExitStatus(exitCode: exitCode, signal: signal),
    };
  }

  /// Derives a [TerminalId] from the agent's own JSON-RPC request id for
  /// this `terminal/create` call — same "derive from the triggering
  /// request" approach as [_approvalRequestId], avoiding a new ID-generation
  /// dependency for what is already a unique-per-request value.
  TerminalId _newTerminalId(JsonRpcId requestId) {
    return TerminalId('term-${requestId.toJsonValue()}');
  }

  /// Завершает terminal-процессы всех сессий, не освобождая их записи в
  /// реестре как `terminal/release`.
  ///
  /// Почему: страховка при разрыве соединения (самопроизвольный обрыв, новый
  /// `connect()`/`reconnect()` поверх прежнего) и при [dispose], а не
  /// корректный `terminal/release` от имени агента (design.md, Decision 6
  /// `add-acp-terminal-client-support`).
  ///
  /// Как работает (D15 change `add-client-process-shutdown-on-exit`): реестр
  /// очищается один раз; сначала запускаются все `kill()`, затем в `try`
  /// пишется событие журнала, затем ожидаются `kill()`. Так сбой логгера не
  /// оставит процессы живыми (реестр уже пуст, повторный вызов их не найдёт)
  /// и не выйдет исключением из [dispose]. Событие `terminal_processes_killed`
  /// содержит только число и причину — без команд, `cwd` и `terminalId` (D6).
  Future<void> _killAllTerminalProcesses(_TerminalKillReason reason) async {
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
          .withCorrelation(connectionGeneration: _generation)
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
  /// fire-and-forget вызов из `_transitionConnection` не должен порождать
  /// необработанную асинхронную ошибку. Первый `kill()` вызывается
  /// синхронно, до первого `await`.
  Future<void> _killIsolated(TerminalProcessHandle handle) async {
    try {
      await handle.kill();
    } on Object catch (error) {
      _recordDiagnostic(
        message: 'Failed to kill a terminal process during teardown.',
        severity: DiagnosticSeverity.warning,
        source: 'application.terminal',
        cause: error,
      );
    }
  }

  /// Отправляет ответ на `fs/*` или `terminal/*`, только если он ещё нужен (D15).
  ///
  /// Почему: обработчики `kill`/`release`/`wait_for_exit` ждут процесс, и за
  /// это время Reconnect может заменить транспорт. Нумерация JSON-RPC id у
  /// нового агента начинается заново, поэтому ответ старого соединения мог бы
  /// подменить результат чужого запроса (`AGENTS.md` §9). После [dispose]
  /// ответ уходит в закрытый транспорт и порождает ложную диагностику.
  ///
  /// Обрыв без смены поколения (Failed/Disconnected на том же транспорте)
  /// поколение не меняет, поэтому обработчик передаёт [lossEpoch] — значение
  /// `_connectionLossEpoch` на момент запроса; если счётчик вырос, ответ
  /// устарел (см. [_isStaleOperationResponse]). `null` — сверяется только
  /// поколение.
  ///
  /// [method] и id ответа попадают в запись `event_ignored` (§16): по ним
  /// видно, какой именно запрос остался без ответа; секретов в них нет.
  Future<void> _sendOperationResponse(
    int generation,
    String method,
    JsonRpcResponse message, {
    int? lossEpoch,
  }) {
    if (_isStaleOperationResponse(
      generation,
      method,
      message.id,
      lossEpoch: lossEpoch,
    )) {
      return Future<void>.value();
    }
    return _sendTracedMessage(message);
  }

  /// `true` и запись `event_ignored`, если ответ принадлежит закрытому ядру,
  /// прежнему соединению ([generation] — поколение запроса) или соединению,
  /// оборванному после получения запроса.
  ///
  /// Почему [lossEpoch], а не состояние соединения: обрыв без переподключения
  /// (Failed/Disconnected на том же транспорте) поколение не меняет, а
  /// обработчики `wait_for_exit`/`kill`/`release` ждут процесс и потом
  /// отвечают в уже мёртвый транспорт (ложная диагностика отправки, §9).
  /// Счётчик [_connectionLossEpoch] растёт при каждой потере соединения (§9, D15) и не путает «обрыв после запроса»
  /// с запросом, принятым уже в новом соединении: тот несёт свежую эпоху.
  /// `null` — вызывающий не ждал и сверяет только поколение.
  bool _isStaleOperationResponse(
    int generation,
    String method,
    JsonRpcId id, {
    int? lossEpoch,
  }) {
    final sameConnection = !_disposed && generation == _generation;
    final connectionLost =
        lossEpoch != null && lossEpoch != _connectionLossEpoch;
    if (sameConnection && !connectionLost) {
      return false;
    }
    _logStaleEvent(
      method == fsReadTextFileMethod || method == fsWriteTextFileMethod
          ? 'fs_response'
          : 'terminal_response',
      generation,
      method: method,
      requestId: id,
      reason: sameConnection ? 'connection_lost' : null,
    );
    return true;
  }

  Future<void> _sendAcpMethodError(
    JsonRpcId id, {
    required String method,
    required AcpProtocolError error,
    int? generation,
    int? lossEpoch,
  }) async {
    // Ошибка локальной операции тоже принадлежит соединению запроса (D15);
    // [generation] и [lossEpoch] передают обработчики `fs/*` и `terminal/*`.
    if (generation != null &&
        _isStaleOperationResponse(
          generation,
          method,
          id,
          lossEpoch: lossEpoch,
        )) {
      return;
    }
    try {
      await _sendTracedMessage(
        JsonRpcMessage.response(id: id, error: error.toJsonRpcError()),
      );
    } on Object catch (sendError) {
      _recordDiagnostic(
        message: 'Failed to send ACP error response for $method.',
        severity: DiagnosticSeverity.error,
        source: 'application.protocol',
        cause: sendError,
        context: {'method': method, 'requestId': id.toJsonValue()},
      );
    }
  }

  void _handleSessionUpdate(JsonRpcNotification notification) {
    final unsupportedKind = unsupportedSessionUpdateKind(notification.params);
    if (unsupportedKind != null) {
      _skipUnsupportedSessionUpdate(notification, unsupportedKind);
      return;
    }

    try {
      final sessionNotification =
          decodeAcpNotificationParams(notification) as SessionNotification;
      final update = sessionNotification.update;
      // Признак считается один раз по сырым params и едет рядом с
      // обновлением через буферы реплея и раннего применения (D4, D9). Запись
      // журнала пишется при приёме, до буферов: реплей тоже фиксируется.
      var toolKindUnrecognized = false;
      final toolCallId = switch (update) {
        ToolCallSessionUpdate(:final toolCall) => toolCall.toolCallId,
        ToolCallUpdateSessionUpdate(:final toolCallUpdate) =>
          toolCallUpdate.toolCallId,
        _ => null,
      };
      if (toolCallId != null) {
        final recognizedAsUnknown = _logUnrecognizedToolKind(
          rawToolCall: _rawField(notification.params, 'update'),
          method: notification.method,
          sessionId: sessionNotification.sessionId.value,
          toolCallId: toolCallId.value,
          sessionUpdate: update is ToolCallSessionUpdate
              ? 'tool_call'
              : 'tool_call_update',
        );
        // `tool_call` признак не получает: его вид — `other` без записи, на
        // которую можно опереться (D9).
        toolKindUnrecognized =
            recognizedAsUnknown && update is ToolCallUpdateSessionUpdate;
      }
      final buffered = (
        update: update,
        toolKindUnrecognized: toolKindUnrecognized,
      );

      final replay = _sessionReplays[sessionNotification.sessionId];
      // Реплей загружаемой сессии идёт в буфер, даже если сессия с тем же id
      // уже есть: история заменит прежнее состояние после ответа.
      if (replay != null) {
        replay.add(buffered);
        return;
      }

      final known = _sessions[sessionNotification.sessionId];
      if (known == null) {
        if (_sessionsBeingCreated > 0) {
          (_earlyUpdates[sessionNotification.sessionId] ??= []).add(buffered);
        }
        return;
      }

      final turnEnded = resumeAfterReload ? _turnEndedOf(update) : null;
      // Признак хода — обновление уровня хода или итог `turnEnded`
      // (design D2 change `add-resumed-turn-after-reload`).
      final session = turnEnded != null || !_isSessionScoped(update)
          ? _resumeTurnIfAwaited(known)
          : known;
      var next = SessionStateMachine.applyUpdate(
        session,
        update,
        toolKindUnrecognized: toolKindUnrecognized,
      ).stateOrThrow;
      // Только живой кадр привязывает снимок к вызову (D4): реплей ушёл в
      // буфер выше.
      _bindTerminalOutputs(
        sessionNotification.sessionId,
        update,
        next.activeTurn?.id,
      );
      if (turnEnded != null) next = _settleResumedTurn(next, turnEnded);
      _storeSession(next);
    } on Object catch (error) {
      _recordDiagnostic(
        message: 'Failed to handle ACP session update.',
        severity: DiagnosticSeverity.error,
        source: 'application.protocol',
        cause: error,
        context: {
          'method': notification.method,
          ..._rawPayloadContext('params', notification.params),
        },
      );
    }
  }

  /// Поле сырого объекта `params` (`update` / `toolCall`) или `null`.
  ///
  /// Почему сырой payload: после мягкого разбора (D1) незнакомый вид в DTO
  /// неотличим от явного `other`, поэтому признак «вид незнаком» считается по
  /// исходным данным (D4).
  Object? _rawField(Object? params, String name) =>
      params is Map ? params[name] : null;

  /// Пишет одну запись WARN, если сырой `kind` вызова незнаком клиенту, и
  /// возвращает, был ли он незнаком.
  ///
  /// Почему журнал, а не [_recordDiagnostic]: деградация (вид сведён к
  /// `other`, D1) не мешает работе, а диагностика сессий добавляла бы запись
  /// каждой сессии и публиковала состояние на каждое такое сообщение — по той
  /// же причине, что и у [_skipUnsupportedSessionUpdate]. Уровень WARN, а не
  /// DEBUG: клиент не пропускает данные, а меняет их смысл, и это должно быть
  /// видно в release-журнале без трассировки (D4; `observability.md` §8).
  ///
  /// Без payload (`observability.md` §11): только корреляция и усечённое
  /// до 64 символов значение вида, пропущенное через [SecretRedactor].
  /// Полный кадр остаётся в developer-only protocol-трассировке.
  ///
  /// Как использовать: вызывать сразу после успешного разбора, до ветвления
  /// на буферы и проверку активного хода; [sessionUpdate] — только для
  /// `session/update`.
  bool _logUnrecognizedToolKind({
    required Object? rawToolCall,
    required String method,
    required String sessionId,
    required String toolCallId,
    String? sessionUpdate,
  }) {
    final rawKind = unrecognizedToolKind(rawToolCall);
    if (rawKind == null) {
      return false;
    }
    // Сначала маскирование по полной строке, затем усечение (D4): обратный
    // порядок разрезал бы секрет (PEM-блок) до того, как шаблон его узнает, и
    // фрагмент ушёл бы в журнал без маскирования.
    final redacted = _redactor.redactText(rawKind);
    final truncated = redacted.length > 64
        ? redacted.substring(0, 64)
        : redacted;
    _logger
        .bind({logComponentKey: protocolComponent})
        .withCorrelation(
          connectionGeneration: _generation,
          sessionId: sessionId,
          toolCallId: toolCallId,
        )
        .warning(
          'Unknown ACP tool kind treated as other.',
          context: {
            'source': 'application.protocol',
            'method': method,
            'sessionUpdate': ?sessionUpdate,
            'toolKind': truncated,
          },
        );
    return true;
  }

  /// Обновление уровня сессии (команды, опции, режим, метаданные) — не
  /// признак хода: агент вправе прислать его в любой момент сессии
  /// (`SessionStateMachine.applyUpdate`).
  static bool _isSessionScoped(SessionUpdate update) => switch (update) {
    AvailableCommandsUpdate() ||
    ConfigOptionUpdate() ||
    CurrentModeUpdate() ||
    SessionInfoUpdate() => true,
    _ => false,
  };

  /// Возобновляет прерванный ход [session], если сессия ждёт его
  /// продолжения и активного хода нет; иначе возвращает [session] как есть.
  ///
  /// Почему: после `session/load` ходы реплея закрыты, а агент CodeLab
  /// продолжает прерванный ход (§13.5, шаг 3b). Показывать ход выполняющимся
  /// можно только по признаку от агента (`session-lifecycle.md` §51; design
  /// D1, D2 change `add-resumed-turn-after-reload`).
  ///
  /// Как использовать: вызывать с признаком хода — обновлением уровня хода,
  /// `session/request_permission` или `turnEnded` — до применения самого
  /// признака к результату.
  AcpSession _resumeTurnIfAwaited(AcpSession session) {
    if (session.activeTurn != null || !_resumableSessions.remove(session.id)) {
      return session;
    }
    final resumed = SessionStateMachine.resumeTurn(
      session,
      nextTurnId: () => PromptTurnId('turn-${_nextTurnId++}'),
    ).stateOrThrow;
    _resumedTurns.add(session.id);
    _logger
        .bind({logComponentKey: clientComponent})
        .withCorrelation(
          connectionGeneration: _generation,
          sessionId: session.id.value,
        )
        .info(
          'turn_resumed',
          context: {'turn_id': resumed.activeTurn!.id.value},
        );
    return resumed;
  }

  /// Итог хода из `session_info_update` с `_meta.codelab.turnEnded`; `null`
  /// — расширения нет.
  ///
  /// Почему: ответ на исходный `session/prompt` переподключённого хода агенту
  /// отправить некуда, итог приходит этим расширением
  /// (`agent-core/13-acp-adapter.md` §13.5, шаг 9; §13.12). Расширение
  /// разбирается здесь, на границе ACP → application (`acp-boundary.md`):
  /// домен получает типизированный итог (design D3).
  static _TurnEnded? _turnEndedOf(SessionUpdate update) {
    if (update case SessionInfoUpdate(
      meta: {'codelab': {'turnEnded': final Object? ended}},
    )) {
      return switch (ended) {
        {'stopReason': final String wire} => _parseStopReason(wire, ended),
        {'error': {'message': final String message}} => _TurnEndedError(
          message,
        ),
        _ => _TurnEndedUnrecognized(ended),
      };
    }
    return null;
  }

  static _TurnEnded _parseStopReason(String wire, Object? raw) {
    for (final reason in StopReason.values) {
      if (reason.wireName == wire) {
        return _TurnEndedStop(reason);
      }
    }
    return _TurnEndedUnrecognized(raw);
  }

  /// Закрывает возобновлённый ход [session] итогом [ended].
  ///
  /// `turnEnded` для живого хода этого соединения или для сессии без
  /// активного хода не меняет ходы: итог живого хода — ответ на
  /// `session/prompt` (design D3). Неизвестная форма закрывает ход с ошибкой
  /// и диагностикой: вечный активный ход хуже (`session-lifecycle.md` §31).
  AcpSession _settleResumedTurn(AcpSession session, _TurnEnded ended) {
    final log = _logger
        .bind({logComponentKey: clientComponent})
        .withCorrelation(
          connectionGeneration: _generation,
          sessionId: session.id.value,
        );
    if (session.activeTurn == null || !_resumedTurns.remove(session.id)) {
      log.debug(
        'event_ignored',
        context: {'reason': 'turn_not_resumed', 'kind': 'turn_ended'},
      );
      return session;
    }

    final completedAt = DateTime.now();
    final result = switch (ended) {
      _TurnEndedStop(:final stopReason) => SessionStateMachine.completeTurn(
        session,
        stopReason: stopReason,
        completedAt: completedAt,
      ),
      _TurnEndedError(:final message) => SessionStateMachine.failTurn(
        session,
        message: message,
        completedAt: completedAt,
      ),
      _TurnEndedUnrecognized() => SessionStateMachine.failTurn(
        session,
        message: 'Unrecognized turnEnded from the ACP agent.',
        completedAt: completedAt,
      ),
    };
    if (ended is _TurnEndedUnrecognized) {
      _recordDiagnostic(
        message: 'Unrecognized _meta.codelab.turnEnded in session/update.',
        severity: DiagnosticSeverity.warning,
        source: 'application.protocol',
        sessionId: session.id.value,
        context: {'reason': 'invalid_turn_ended'},
      );
    }
    log.info(
      'turn_ended_extension',
      context: {
        'outcome': switch (ended) {
          _TurnEndedStop(:final stopReason) => stopReason.wireName,
          _TurnEndedError() => 'error',
          _TurnEndedUnrecognized() => 'unrecognized',
        },
      },
    );
    return result.stateOrThrow;
  }

  /// A `session/update` of a kind this client does not model (e.g.
  /// `usage_update`) has nothing to apply, so it is dropped, not reported as an
  /// error. It goes to the structured log only: [_recordDiagnostic] would add
  /// an entry to every session and to the Debug log panel on each such update,
  /// and some agents send them several times per turn.
  ///
  /// Two records with the same text: the application one (console,
  /// `application.log`, remote log server) carries only the kind and the
  /// session id, because the payload may contain user text and raw protocol
  /// dumps must not reach release logs by default
  /// (`observability.md` §11). The payload goes to the developer-only
  /// protocol-trace channel, secrets masked by the shared redaction processor.
  void _skipUnsupportedSessionUpdate(
    JsonRpcNotification notification,
    String kind,
  ) {
    const message = 'Skipped unsupported ACP session update.';
    final params = notification.params;
    final sessionId = params is Map<String, dynamic>
        ? params['sessionId']
        : null;
    final sessionIdValue = sessionId is String ? sessionId : null;

    _logger
        .bind({logComponentKey: protocolComponent})
        .withCorrelation(
          connectionGeneration: _generation,
          sessionId: sessionIdValue,
        )
        .debug(
          message,
          context: {'source': 'application.protocol', 'sessionUpdate': kind},
        );
    _protocolTraceLogger
        .bind({logComponentKey: protocolComponent})
        .withCorrelation(
          connectionGeneration: _generation,
          sessionId: sessionIdValue,
        )
        .debug(
          message,
          context: {
            'source': 'application.protocol',
            'sessionUpdate': kind,
            ..._rawPayloadContext('payload', params),
          },
        );
  }

  void _handleTransportEvent(AcpTransportEvent event) {
    switch (event) {
      case AcpTransportDiagnostic(
        :final message,
        :final severity,
        :final source,
      ):
        _recordDiagnostic(
          message: message,
          severity: _mapDiagnosticSeverity(severity),
          source: source,
          component: transportComponent,
        );
      case AcpTransportFailure(:final error):
        _recordDiagnostic(
          message: error.message,
          severity: DiagnosticSeverity.error,
          source: 'transport',
          component: transportComponent,
          cause: error,
          // Внутренняя причина (`SocketException`, исключение разбора с
          // фрагментом кадра) проходит ту же политику, что и `cause` записи:
          // при `metadataOnly` — только класс (observability.md §48а). Ключ
          // `inner_cause`, а не `cause`: ключ `cause` записи журнала занят
          // причиной самой диагностики и перекрывал бы вложенную (D3).
          context: {
            'code': error.code.name,
            'inner_cause': _causeDetail(error.cause),
          },
        );
        // Неожиданная потеря транспорта (например, смерть дочернего процесса
        // stdio) должна дойти до `connectionStateChanges`, а не только до
        // диагностики: иначе UI её не увидит и продолжит показывать
        // соединение и ход, которых уже нет. `ConnectionStateMachine._fail`
        // отвергает только состояние `disconnected`, поэтому оно
        // исключается так же, как `_establishConnection` делает перед
        // намеренным отключением.
        final wasReady = _connectionState is ClientConnectionReady;
        // Агент может завершиться и во время `initialize` (неверные
        // аргументы, сбой старта): ответа на него тоже не будет, и `connect`
        // не должен ждать таймаута запроса (tasks 3.6 change
        // `add-codelab-cli`).
        final wasInitializing =
            _connectionState is ClientConnectionInitializing;
        if (wasReady) {
          // Агент отменяет ход вместе с соединением, как и при замене
          // транспорта: после `session/load` последний ход реплея будет
          // показан отменённым (D2 change `cancel-turn-on-ws-disconnect`).
          for (final session in _sessions.values) {
            if (session.activeTurn != null) {
              _interruptedTurns.add(session.id);
            }
          }
        }
        if (_connectionState is! ClientConnectionDisconnected) {
          _transitionConnection(
            ConnectionStateEvent.fail(
              reason: _connectionFailureReasonFor(error.code),
              message: error.message,
              cause: error.cause,
            ),
          );
        }
        if (wasReady || wasInitializing) {
          // Ответов на запросы оборванного соединения не будет: без этого
          // `sendPrompt` ждал бы вечно, а ход оставался `running` (design D2
          // change `add-connection-and-error-states`).
          _failPendingRequests(AcpConnectionLostException(error.message));
          _dropPendingApprovals('ACP connection was lost.');
        }
      case AcpTransportStateChanged():
        break;
    }
  }

  Future<void> _sendPermissionResponse(
    ApprovalRequestId approvalId,
    RequestPermissionResponse response,
  ) async {
    final pending = _pendingPermissionRequests[approvalId];
    if (pending == null) {
      throw const StateTransitionException('permission request is not pending');
    }
    final generation = _generation;

    try {
      await _sendTracedMessage(
        encodeAcpResponse(
          id: pending.requestId,
          method: sessionRequestPermissionMethod,
          result: response,
        ),
      );
    } on Object catch (error) {
      _recordDiagnostic(
        message: 'Failed to send ACP response $sessionRequestPermissionMethod.',
        severity: DiagnosticSeverity.error,
        source: 'application.permission',
        cause: error,
        requestId: pending.requestId.toJsonValue().toString(),
        context: {
          'method': sessionRequestPermissionMethod,
          'requestId': pending.requestId.toJsonValue(),
          'approvalId': approvalId.value,
        },
      );
      throw AcpClientApplicationException(
        'Failed to send ACP response $sessionRequestPermissionMethod.',
        cause: error,
      );
    }

    // Соединение могло смениться, пока уходил ответ: карты уже очищены для
    // нового соединения, и устаревший id в них не возвращается.
    if (generation == _generation) {
      _pendingPermissionRequests.remove(approvalId);
      _handledPermissionRequests.add(approvalId);
    }
  }

  void _sendCancelledPermissionResponse(JsonRpcId requestId) {
    final response =
        _sendTracedMessage(
          encodeAcpResponse(
            id: requestId,
            method: sessionRequestPermissionMethod,
            result: const RequestPermissionResponse(
              outcome: RequestPermissionOutcome.cancelled(),
            ),
          ),
        ).catchError((Object error) {
          _recordDiagnostic(
            message:
                'Failed to send cancelled ACP response $sessionRequestPermissionMethod.',
            severity: DiagnosticSeverity.error,
            source: 'application.permission',
            cause: error,
            requestId: requestId.toJsonValue().toString(),
            context: {
              'method': sessionRequestPermissionMethod,
              'requestId': requestId.toJsonValue(),
            },
          );
        });
    unawaited(response);
  }

  /// Сырые данные сообщения для диагностики и журнала по базовой политике.
  ///
  /// Почему: диагностика уходит в поток `diagnostics`, в буфер клиента и во
  /// встроенный журнал, где в release не должно быть ни промптов, ни
  /// содержимого файлов (решение пользователя к ревью change
  /// `redesign-protocol-pane`; D3). Trace эти данные не раскрывает — как и
  /// запись `protocol_message`, решает только базовая политика.
  ///
  /// При `full` — `{[key]: raw}` (дальше маскирует `SecretRedactor`), иначе —
  /// только `size` в байтах UTF-8; если размер посчитать нельзя — пусто.
  Map<String, Object?> _rawPayloadContext(String key, Object? raw) {
    if (_basePayloadPolicy == ProtocolPayloadPolicy.full) {
      return {key: raw};
    }
    try {
      return {'size': utf8.encode(jsonEncode(raw)).length};
    } on Object {
      return const {};
    }
  }

  /// Описание причины сбоя для диагностики и журнала по базовой политике.
  ///
  /// Почему: текст исключения может нести данные агента и окружения — путь,
  /// текст `SocketException`, фрагмент кадра в исключении разбора, — а в
  /// release журнал и диагностика не должны их содержать (D3 change
  /// `redesign-protocol-pane`, `observability.md` §48а).
  ///
  /// Для чего: единственное место, где решается, попадёт ли текст причины
  /// наружу: поле [DiagnosticEntry.cause] и вложенные причины в `context`.
  ///
  /// Как использовать: при `full` — замаскированный `toString()`, иначе —
  /// только класс ошибки; без причины — `null`. Trace на результат не
  /// влияет, как и у [_rawPayloadContext].
  String? _causeDetail(Object? cause) => switch (cause) {
    null => null,
    _ when _basePayloadPolicy == ProtocolPayloadPolicy.full =>
      _redactor.redactText(cause.toString()),
    _ => cause.runtimeType.toString(),
  };

  /// Записывает диагностическое событие в единственный буфер клиента.
  ///
  /// Почему: копия записи в каждой сессии росла без предела и публиковала
  /// `sessionChanges` на каждое событие транспорта (OBS-004, D3 change
  /// `align-cross-cutting-specs`).
  ///
  /// Для чего: запись попадает только в ограниченный буфер
  /// [AcpClientApplication.diagnostics] (последние 500), поток
  /// `diagnosticChanges` и журнал; снимки сессий не меняются. До потребителей
  /// app и CLI запись доходит через журнал (`_logDiagnosticEntry` →
  /// `Logger`); у `diagnosticChanges` в продукте подписчиков нет — это API
  /// для хостов.
  ///
  /// Как использовать: вызывают обработчики ошибок транспорта и протокола
  /// внутри [AcpClientApplication] (разбор ответа, входящие запросы, сбой
  /// отправки, диагностика транспорта). `message`, `context` и причина
  /// маскируются здесь же; `component`/`sessionId`/`requestId`/`toolCallId`
  /// нужны для корреляции записи журнала. Хосты читают `diagnostics` или
  /// подписываются на `diagnosticChanges`, а не берут данные из сессии.
  void _recordDiagnostic({
    required String message,
    required DiagnosticSeverity severity,
    String? source,
    Object? cause,
    Map<String, Object?> context = const {},
    String? component,
    String? sessionId,
    String? requestId,
    String? toolCallId,
  }) {
    final entry = DiagnosticEntry(
      id: DiagnosticEntryId('diagnostic-${_nextDiagnosticId++}'),
      message: _redactor.redactText(message),
      severity: severity,
      source: source,
      context: _redactor.redactMap(context),
      cause: _causeDetail(cause),
      createdAt: DateTime.now(),
    );

    _diagnostics.add(entry);
    while (_diagnostics.length > _maxDiagnostics) {
      _diagnostics.removeAt(0);
    }
    if (!_diagnosticController.isClosed) {
      _diagnosticController.add(entry);
    }

    _logDiagnosticEntry(
      entry,
      component: component ?? _componentForSource(source),
      sessionId: sessionId,
      requestId: requestId,
      toolCallId: toolCallId,
    );
  }

  /// Пишет [entry] в структурированный логгер с владельцем слоя и
  /// корреляцией.
  ///
  /// Почему запись берётся как есть: [_recordDiagnostic] уже замаскировала
  /// секреты, и `DiagnosticEntry` с этим событием получаются за один проход
  /// редакции (design.md Decision 3 change `structured-logging`). Ключ
  /// `cause` записи — причина самой диагностики; одноимённый ключ контекста
  /// уходит в `inner_cause` и не затирает уже стоящий (D3).
  void _logDiagnosticEntry(
    DiagnosticEntry entry, {
    required String component,
    String? sessionId,
    String? requestId,
    String? toolCallId,
  }) {
    final logger = _logger
        .bind({logComponentKey: component})
        .withCorrelation(
          connectionGeneration: _generation,
          sessionId: sessionId,
          requestId: requestId,
          toolCallId: toolCallId,
        );
    final logContext = <String, Object?>{
      if (entry.source != null) 'source': entry.source,
      for (final MapEntry(:key, :value) in entry.context.entries)
        if (key != 'cause') key: value,
    };
    // Одноимённый ключ контекста — вложенная причина: в `inner_cause`, но не
    // поверх уже стоящего значения.
    if (entry.context.containsKey('cause')) {
      logContext.putIfAbsent('inner_cause', () => entry.context['cause']);
    }
    if (entry.cause != null) {
      logContext['cause'] = entry.cause;
    }

    switch (entry.severity) {
      case DiagnosticSeverity.debug:
        logger.debug(entry.message, context: logContext);
      case DiagnosticSeverity.info:
        logger.info(entry.message, context: logContext);
      case DiagnosticSeverity.warning:
        logger.warning(entry.message, context: logContext);
      case DiagnosticSeverity.error:
        logger.error(entry.message, context: logContext);
    }
  }

  /// Derives layer ownership from the existing `source` naming convention
  /// (`application.protocol` → protocol decode/encode failures) when the
  /// call site did not pass an explicit `component` — see `design.md`
  /// Decision "Логирование по слоям согласно ownership".
  String _componentForSource(String? source) {
    if (source == 'application.protocol') {
      return protocolComponent;
    }
    return clientComponent;
  }

  ApprovalRequestId _approvalRequestId(JsonRpcId requestId) {
    // После reconnect нумерация запросов агента начинается заново.
    // Старый ответ из UI не должен разрешить новый запрос с тем же RPC id.
    if (resumeAfterReload) {
      final value = requestId.toJsonValue();
      final type = value is String ? 's' : 'n';
      return ApprovalRequestId('permission-$_generation-$type-$value');
    }
    return ApprovalRequestId('permission-${requestId.toJsonValue()}');
  }

  /// Запись вызова для запроса одобрения; [known] — запись хода с тем же
  /// `toolCallId`. Риск считает общее правило `ApprovalPolicy` (review 6b,
  /// L-1): запрос без `kind` берёт вид известного вызова, а риск не ниже
  /// уже известного.
  ///
  /// [toolKindUnrecognized] (D9 change `tolerate-unknown-tool-kind`): вид в
  /// запросе был незнаком кодеку и сведён к `other`; метка берётся из [known]
  /// (без записи — `other`), а риск по-прежнему `max(риск записи, unknown)`
  /// из `kind: other` в DTO. Явный `other` агента признака не получает и
  /// перезаписывает вид.
  ToolCallRecord _toolCallRecordFromUpdate(
    ToolCallUpdate update, {
    ToolCallRecord? known,
    bool toolKindUnrecognized = false,
  }) {
    final riskLevel = ApprovalPolicy.classifyToolCallUpdateWithin(
      known,
      update,
    );
    return ToolCallRecord(
      id: update.toolCallId,
      title: update.title ?? update.toolCallId.value,
      kind: toolKindUnrecognized && known != null
          ? known.kind
          : update.kind ?? known?.kind ?? ToolKind.other,
      status: update.status ?? ToolCallStatus.pending,
      riskLevel: riskLevel,
      content: update.content ?? const [],
      locations: update.locations ?? const [],
      rawInput: update.rawInput,
      rawOutput: update.rawOutput,
      // Итог вызова `agent` переносится из известной записи, а ключ запроса —
      // нет: он описывает спрашивающего потомка (D43 п. 1).
      subagentMeta: known?.subagentMeta,
      parentToolCallId: known?.parentToolCallId,
    );
  }

  void _requirePermissionOption(
    ApprovalRequest approval,
    PermissionOptionId optionId,
  ) {
    final hasOption = approval.options.any((option) {
      return option.optionId == optionId;
    });
    if (!hasOption) {
      throw const StateTransitionException(
        'permission option is not available for this request',
      );
    }
  }

  void _requireCurrentGeneration(int expectedGeneration) {
    if (expectedGeneration != _generation) {
      _logStaleEvent('operation_result', expectedGeneration);
      throw const StateTransitionException(
        'operation is stale: ACP transport was reconnected while this '
        'operation was in flight',
      );
    }
  }

  AcpSession _requireSession(SessionId sessionId) {
    final session = _sessions[sessionId];
    if (session == null) {
      throw MissingAcpSessionException(
        sessionId: sessionId,
        message: 'Session ${sessionId.value} is not active.',
      );
    }

    return session;
  }

  /// Причина остановки по бюджету из `_meta.codelab.budgetExceeded` ответа
  /// (D10, D21 Т3); не строка или чужая форма — `null`, без ошибки: сторонний
  /// агент вправе не слать расширение. Значение — открытое множество, поэтому
  /// не сверяется со списком известных лимитов; осмысленна лишь при
  /// `max_turn_requests`, что проверяет автомат хода.
  String? _budgetExceededOf(PromptResponse response) {
    final codelab = response.meta?['codelab'];
    if (codelab is! Map) {
      return null;
    }
    final value = codelab['budgetExceeded'];
    return value is String ? value : null;
  }

  /// Маршрут `_codelab/session/usage` (D8, D14, D21 Т2, Т5): передаёт
  /// `sessionId` и сырые `params` подписчику, ничего не разбирая и не
  /// отвечая (у уведомления нет id).
  ///
  /// Без строкового `params.sessionId` кадр отбрасывается DEBUG-записью без
  /// payload: полный текст — только в трассировке протокола, которая уже
  /// пишет каждое входящее сообщение (`observability.md`).
  void _handleUsageNotification(JsonRpcNotification notification) {
    final params = notification.params;
    final sessionId = params is Map ? params['sessionId'] : null;
    if (params is! Map || sessionId is! String) {
      _logger
          .bind({logComponentKey: protocolComponent})
          .withCorrelation(connectionGeneration: _generation)
          .debug('usage.dropped', context: {'reason': 'missing_session_id'});
      return;
    }
    final seq = params['seq'];
    final trigger = params['trigger'];
    // В журнал — только элемент закрытого множества: строка с провода может
    // быть сколь угодно длинной или содержать лишнее (D14, §16).
    final loggedTrigger = trigger is! String
        ? null
        : const {'step', 'turn', 'compaction'}.contains(trigger)
        ? trigger
        : 'other';
    _logger
        .bind({logComponentKey: protocolComponent})
        .withCorrelation(
          connectionGeneration: _generation,
          sessionId: sessionId,
        )
        .debug(
          'usage.received',
          context: {
            // Размер записи ограничен: `seq` — целое, `trigger` — элемент
            // закрытого множества (`step`/`turn`/`compaction`/`other`); суммы,
            // цены и произвольные строки провода в журнал не попадают.
            if (seq is int) 'seq': seq,
            'trigger': ?loggedTrigger,
          },
        );
    if (!_usageController.isClosed) {
      _usageController.add(
        UsageNotification(
          sessionId: SessionId(sessionId),
          params: Map<String, Object?>.from(params),
          generation: _generation,
        ),
      );
    }
  }

  /// Маршрут `_codelab/background/output|exit` (D14, D17): после
  /// согласования отдаёт подписчику сырые `params` с поколением, ничего не
  /// разбирая и не отвечая (у уведомления нет id).
  ///
  /// Без согласования или без объекта `params` кадр отбрасывается DEBUG-записью
  /// `background.dropped` с причиной, но без текста вывода (`AGENTS.md` §16,
  /// D18); полный payload — только в трассировке протокола.
  void _handleBackgroundNotification(JsonRpcNotification notification) {
    final params = notification.params;
    final reason = !_backgroundNegotiated
        ? 'not_negotiated'
        : params is! Map
        ? 'malformed'
        : null;
    final log = _logger
        .bind({logComponentKey: protocolComponent})
        .withCorrelation(connectionGeneration: _generation);
    if (reason != null || params is! Map) {
      log.debug(
        'background.dropped',
        context: {'method': notification.method, 'reason': reason},
      );
      return;
    }
    if (!_backgroundController.isClosed) {
      _backgroundController.add(
        BackgroundNotification(
          method: notification.method,
          params: Map<String, Object?>.from(params),
          generation: _generation,
        ),
      );
    }
  }

  void _storeSession(AcpSession session) {
    // Снимки терминалов подставляются здесь, а не копируются вызывающими:
    // сессия, прочитанная до `await`, не должна затереть свежие снимки (D1).
    final entries = _terminalOutputs[session.id];
    if (entries != null && entries.isNotEmpty || session.terminals.isNotEmpty) {
      session = session.copyWith(
        terminals: {
          if (entries != null)
            for (final entry in entries.entries)
              entry.key: entry.value.snapshot,
        },
      );
    }
    _sessions[session.id] = session;
    if (!_sessionController.isClosed) {
      _sessionController.add(session);
    }
  }

  // --- Снимки вывода терминалов (change `show-terminal-output-in-tool-call`)

  /// Создаёт снимок при регистрации процесса и подписывается на его
  /// [TerminalProcessHandle.changes] (D1, D5). Владелец подписки — это
  /// приложение: она живёт до закрытия потока, удаления снимка или `dispose`
  /// (`AGENTS.md` §9). Создание публикуется сразу и окно склейки не открывает.
  _TerminalOutputEntry _registerTerminalOutput(
    SessionId sessionId,
    TerminalId terminalId,
    TerminalProcessHandle handle,
  ) {
    final entry = _TerminalOutputEntry(
      handle,
      TerminalOutput(terminalId: terminalId),
    );
    _refreshTerminalOutput(entry);
    final entries = _terminalOutputs[sessionId] ??= {};
    unawaited(entries[terminalId]?.subscription?.cancel());
    entries[terminalId] = entry;
    void onSignal([Object? _]) => _onTerminalSignal(sessionId, entry);
    entry.subscription = handle.changes.listen(onSignal, onDone: onSignal);
    _publishSessionTerminals(sessionId);
    return entry;
  }

  /// Владелец снимка (D5): запись в реестре сессии — именно этот объект.
  /// Событие процесса прежнего соединения или удалённого снимка не проходит:
  /// после нового `connect` реестр очищен, а снимок с тем же `terminalId`
  /// принадлежит другому процессу (`AGENTS.md` §9).
  bool _ownsTerminalOutput(SessionId sessionId, _TerminalOutputEntry entry) =>
      !_disposed &&
      identical(_terminalOutputs[sessionId]?[entry.snapshot.terminalId], entry);

  void _onTerminalSignal(SessionId sessionId, _TerminalOutputEntry entry) {
    if (!_ownsTerminalOutput(sessionId, entry)) {
      return;
    }
    // Поток терминала (D4) живёт на том же сигнале и владельце, что и снимок:
    // отдельной подписки на `changes` нет, поэтому reconnect и `dispose`
    // отменяют обе вместе (`AGENTS.md` §9).
    _onTerminalStreamSignal(sessionId, entry);
    entry.dirty = true;
    final exited =
        entry.handle.state is TerminalProcessExited &&
        entry.snapshot.state is! TerminalProcessExited;
    if (exited) {
      // Выход — редкое событие, статус важен: без ожидания окна (D5).
      _flushTerminalOutputs(sessionId);
      return;
    }
    if (_terminalWindows.containsKey(sessionId)) {
      return; // внутри окна: опубликует таймер в конце окна
    }
    _flushTerminalOutputs(sessionId);
    _openTerminalWindow(sessionId);
  }

  void _openTerminalWindow(SessionId sessionId) {
    _terminalWindows[sessionId] = Timer(_terminalOutputInterval, () {
      _terminalWindows.remove(sessionId);
      if (_disposed) {
        return;
      }
      final dirty =
          _terminalOutputs[sessionId]?.values.any((e) => e.dirty) ?? false;
      if (dirty) {
        _flushTerminalOutputs(sessionId);
        // Публикация сама открывает следующее окно: не чаще раза за окно.
        _openTerminalWindow(sessionId);
      }
    });
  }

  /// Обновляет снимки всех «грязных» терминалов сессии из их процессов и
  /// публикует сессию одним разом; в публикацию попадает последнее состояние.
  void _flushTerminalOutputs(SessionId sessionId) {
    var changed = false;
    final entries = _terminalOutputs[sessionId]?.values;
    for (final entry in entries ?? const <_TerminalOutputEntry>[]) {
      if (entry.dirty) {
        changed = _refreshTerminalOutput(entry) || changed;
      }
    }
    if (changed) {
      _publishSessionTerminals(sessionId);
    }
  }

  /// Перечитывает снимок из процесса; объект заменяется, только если что-то
  /// изменилось (идентичность — признак для инкрементальной проекции, D2).
  bool _refreshTerminalOutput(_TerminalOutputEntry entry) {
    entry.dirty = false;
    // Снимок строится из ограниченного хвоста, а не из полного `output`: при
    // агенте без `outputByteLimit` чтение всего буфера на каждое окно — O(N)
    // (design.md D5, D6, раздел 9). `cut` порта и `cut` выравнивания по строке
    // оба означают «начало вывода не показано».
    final read = entry.handle.outputTail(terminalOutputReadLimit);
    final tail = terminalOutputTail(read.text);
    final next = entry.snapshot.copyWith(
      text: tail.text,
      truncated: entry.handle.truncated || read.cut || tail.cut,
      state: entry.handle.state,
    );
    if (next == entry.snapshot) {
      return false;
    }
    entry.snapshot = next;
    return true;
  }

  void _publishSessionTerminals(SessionId sessionId) {
    final session = _sessions[sessionId];
    if (session != null) {
      _storeSession(session);
    }
  }

  /// D4: блок `terminal` живого кадра привязывает снимок к вызову; блок с
  /// неизвестным `terminalId` снимка не создаёт и пишется как
  /// `terminal.output.unbound` без `terminalId` (D12).
  ///
  /// [turnId] — ход живого кадра: привязка хранит пару (вызов, ход), чтобы
  /// повтор `toolCallId` и `terminalId` после reconnect и реплея не показал
  /// вывод нового процесса в строке реплея. Без активного хода кадр
  /// состояние не меняет, и привязывать нечего.
  void _bindTerminalOutputs(
    SessionId sessionId,
    SessionUpdate update,
    PromptTurnId? turnId,
  ) {
    if (turnId == null) {
      return;
    }
    final (
      ToolCallId toolCallId,
      List<ToolCallContent>? content,
    ) = switch (update) {
      ToolCallSessionUpdate(:final toolCall) => (
        toolCall.toolCallId,
        toolCall.content,
      ),
      ToolCallUpdateSessionUpdate(:final toolCallUpdate) => (
        toolCallUpdate.toolCallId,
        toolCallUpdate.content,
      ),
      _ => (const ToolCallId(''), null),
    };
    if (content == null) {
      return;
    }
    for (final block in content.whereType<ToolCallTerminal>()) {
      final entry = _terminalOutputs[sessionId]?[TerminalId(block.terminalId)];
      if (entry == null) {
        _logger
            .bind({logComponentKey: clientComponent})
            .withCorrelation(
              connectionGeneration: _generation,
              sessionId: sessionId.value,
              toolCallId: toolCallId.value,
            )
            .debug('terminal.output.unbound');
        continue;
      }
      if (entry.snapshot.shownIn[toolCallId] != turnId) {
        entry.snapshot = entry.snapshot.copyWith(
          shownIn: {...entry.snapshot.shownIn, toolCallId: turnId},
        );
      }
    }
  }

  /// `terminal/release`: снимок остаётся с последним выводом и `released`;
  /// сверх 32 освобождённых удаляется самый ранний (D6). Если процесс ещё не
  /// вышел, подписка живёт дальше и статус выхода придёт следующей публикацией
  /// (D5: снимок не застревает в `running`).
  void _markTerminalOutputReleased(
    SessionId sessionId,
    TerminalId terminalId,
    TerminalProcessHandle handle,
  ) {
    final entries = _terminalOutputs[sessionId];
    final entry = entries?[terminalId];
    if (entries == null || entry == null || !identical(entry.handle, handle)) {
      return; // снимок уже удалён или принадлежит другому процессу
    }
    if (_disposed) {
      return;
    }
    // После release уведомлений нет (D4): поток закрывается до ответа.
    _stopTerminalStream(entry);
    _refreshTerminalOutput(entry);
    entry.snapshot = entry.snapshot.copyWith(released: true);
    entry.releaseSeq = _terminalReleaseSeq++;

    final released =
        entries.entries.where((e) => e.value.releaseSeq != null).toList()
          ..sort((a, b) => a.value.releaseSeq!.compareTo(b.value.releaseSeq!));
    final overflow = released.length - maxReleasedTerminalOutputs;
    if (overflow > 0) {
      for (final victim in released.take(overflow)) {
        _stopTerminalStream(victim.value);
        unawaited(victim.value.subscription?.cancel());
        entries.remove(victim.key);
      }
      _logTerminalOutputsDropped(
        count: overflow,
        reason: 'limit',
        sessionId: sessionId,
      );
    }
    _publishSessionTerminals(sessionId);
  }

  /// `session/load` (D6): транскрипт заменён реплеем, а реплей не привязывает
  /// снимки, поэтому освобождённые удаляются, у живых снимается привязка.
  void _applySessionLoadToTerminalOutputs(SessionId sessionId) {
    final entries = _terminalOutputs[sessionId];
    if (entries == null) {
      return;
    }
    var dropped = 0;
    for (final key in entries.keys.toList()) {
      final entry = entries[key]!;
      if (entry.releaseSeq != null) {
        _stopTerminalStream(entry);
        unawaited(entry.subscription?.cancel());
        entries.remove(key);
        dropped++;
      } else if (entry.snapshot.shownIn.isNotEmpty) {
        entry.snapshot = entry.snapshot.copyWith(shownIn: const {});
      }
    }
    if (dropped > 0) {
      _logTerminalOutputsDropped(
        count: dropped,
        reason: 'session_load',
        sessionId: sessionId,
      );
    }
  }

  /// Удаление сессии (D6): снимки сессии, их подписки и таймер окна
  /// удаляются, запись `_sessions` обновляется без снимков, но НЕ публикуется
  /// в `sessionChanges`: подписчик не должен получить кадр уже удалённой
  /// сессии (замечание ревью). Запись журнала не пишется: D12 причины для
  /// удаления не задаёт.
  void _dropSessionTerminalOutputs(SessionId sessionId) {
    _terminalWindows.remove(sessionId)?.cancel();
    final entries = _terminalOutputs.remove(sessionId);
    if (entries == null || entries.isEmpty) {
      return;
    }
    for (final entry in entries.values) {
      _stopTerminalStream(entry);
      unawaited(entry.subscription?.cancel());
    }
    final session = _sessions[sessionId];
    if (session != null && session.terminals.isNotEmpty) {
      _sessions[sessionId] = session.copyWith(terminals: const {});
    }
  }

  /// Удаляет все снимки, подписки и таймеры окон: новое соединение (D6) и
  /// `dispose`. Публикует затронутые сессии, если не `dispose`.
  void _resetTerminalOutputs({
    required String reason,
    bool publish = true,
    bool log = true,
  }) {
    for (final timer in _terminalWindows.values) {
      timer.cancel();
    }
    _terminalWindows.clear();
    var count = 0;
    final affected = <SessionId>[];
    for (final MapEntry(key: sessionId, value: entries)
        in _terminalOutputs.entries) {
      if (entries.isEmpty) {
        continue;
      }
      affected.add(sessionId);
      for (final entry in entries.values) {
        _stopTerminalStream(entry);
        unawaited(entry.subscription?.cancel());
        count++;
      }
    }
    _terminalOutputs.clear();
    if (count == 0) {
      return;
    }
    if (log) {
      _logTerminalOutputsDropped(count: count, reason: reason);
    }
    if (publish) {
      affected.forEach(_publishSessionTerminals);
    }
  }

  // --- Поток `_codelab/terminal/output|exit` (change
  // `stream-background-job-output`, D4, spec acp-terminal-client «Поток вывода
  // и выхода терминала по запросу агента»)

  /// Расширение `terminalEvents` согласовано: клиент его объявил (есть раннер
  /// терминалов) и агент ответил ключом с версией 1.
  bool get _terminalEventsNegotiated {
    final state = _connectionState;
    return _terminalProcessRunner != null &&
        state is ClientConnectionReady &&
        state.codelabExtensions.terminalEvents;
  }

  /// `_meta.codelab.terminalEvents.stream` запроса `terminal/create`: строка —
  /// просьба агента о потоке; любая другая форма — «потока не просят»
  /// (forward compatibility `_meta`).
  String? _requestedTerminalStream(Map<String, Object?>? meta) {
    final codelab = meta?['codelab'];
    final events = codelab is Map ? codelab['terminalEvents'] : null;
    final stream = events is Map ? events['stream'] : null;
    // Длина ограничена: имя потока уходит обратно агенту в каждом
    // уведомлении, а агент принимает `stream` не длиннее
    // [_terminalStreamNameMaxLength] (design.md D4 «Форма и размер»); более
    // длинное имя — «потока не просят».
    return stream is String &&
            stream.isNotEmpty &&
            stream.length <= _terminalStreamNameMaxLength
        ? stream
        : null;
  }

  /// Включает поток для терминала [entry] и сразу дочитывает вывод, который
  /// процесс успел записать до ответа на `terminal/create`.
  void _startTerminalStream(
    SessionId sessionId,
    _TerminalOutputEntry entry,
    String stream,
    int generation,
  ) {
    entry
      ..stream = stream
      ..streamGeneration = generation
      ..streamSessionId = sessionId;
    _logTerminalStream('terminal.stream.started', sessionId, entry);
    _onTerminalStreamSignal(sessionId, entry);
  }

  /// Поток активен: не закрыт (exit, release, сессия удалена), ядро живо и
  /// поколение соединения то же, что при создании терминала. Поздний сигнал
  /// прежнего поколения или закрытого ядра отбрасывается (`AGENTS.md` §9).
  bool _terminalStreamActive(_TerminalOutputEntry entry) =>
      entry.stream != null &&
      !entry.streamClosed &&
      !_disposed &&
      entry.streamGeneration == _generation;

  /// Реакция потока на сигнал `changes` процесса. Внутри окна объединения
  /// ничего не отправляет: таймер конца окна перечитает вывод сам, так что
  /// уведомлений не больше одного за [defaultTerminalStreamInterval].
  void _onTerminalStreamSignal(
    SessionId sessionId,
    _TerminalOutputEntry entry,
  ) {
    if (!_terminalStreamActive(entry) || entry.streamTimer != null) {
      return;
    }
    _terminalStreamStep(sessionId, entry);
  }

  /// Один шаг потока: читает не больше [terminalStreamMaxBytes] с курсора и
  /// отправляет один `output`; после выхода процесса и дочитывания вывода
  /// отправляет `exit` и закрывает поток.
  ///
  /// Если отправлен кусок, а вывод ещё не дочитан или процесс работает,
  /// открывает окно: следующий шаг — по таймеру. Курсор `sent` — единственное
  /// состояние отправителя, копии вывода он не держит (D4). Пропуск `offset`
  /// возникает только когда буфер `outputByteLimit` вытеснил неотправленное
  /// (`outputSince` выравнивает `from` вперёд).
  void _terminalStreamStep(SessionId sessionId, _TerminalOutputEntry entry) {
    entry.streamTimer = null;
    if (!_terminalStreamActive(entry) ||
        !_ownsTerminalOutput(sessionId, entry)) {
      return;
    }
    final read = entry.handle.outputSince(entry.sent, terminalStreamMaxBytes);
    final exited = entry.handle.state is TerminalProcessExited;
    var sentChunk = false;
    if (read.text.isNotEmpty) {
      _sendTerminalStreamNotification(entry, _terminalOutputStreamMethod, {
        'sessionId': sessionId.value,
        'terminalId': entry.snapshot.terminalId.value,
        'stream': entry.stream,
        'offset': read.from,
        'text': read.text,
      });
      // Курсор — `to` порта: позиции в байтах нормализованного вывода (D4).
      entry.sent = read.to;
      sentChunk = true;
    }
    // Дочитано до конца: либо курсор достиг полного объёма, либо читать
    // нечего (курсор уже на total).
    final drained = !sentChunk || entry.sent >= read.total;
    if (exited && drained) {
      entry.streamClosed = true;
      _logTerminalStream('terminal.stream.closed', sessionId, entry, 'exit');
      _sendTerminalStreamNotification(entry, _terminalExitStreamMethod, {
        'sessionId': sessionId.value,
        'terminalId': entry.snapshot.terminalId.value,
        'stream': entry.stream,
        'outputBytes': read.total,
        'exitStatus': _terminalExitStatus(entry.handle.state)?.toJson(),
      });
      return;
    }
    if (sentChunk) {
      entry.streamTimer = _terminalStreamTimer(
        defaultTerminalStreamInterval,
        () => _terminalStreamStep(sessionId, entry),
      );
    }
  }

  /// Отправляет уведомление потока; сбой отправки не должен ронять обработку
  /// сигнала процесса, но не теряется: пишется в журнал без текста вывода
  /// (§12, §16).
  void _sendTerminalStreamNotification(
    _TerminalOutputEntry entry,
    String method,
    Map<String, Object?> params,
  ) {
    unawaited(
      _sendTracedMessage(
        JsonRpcMessage.notification(method: method, params: params),
      ).catchError((Object error) {
        _recordDiagnostic(
          message: 'Failed to send $method.',
          severity: DiagnosticSeverity.error,
          source: 'application.terminal',
          cause: error,
          context: {'method': method},
        );
      }),
    );
  }

  /// Закрывает поток терминала и снимает таймер окна: release, удаление
  /// снимка, обрыв соединения (Disconnected/Failed), смена соединения и
  /// `dispose`. Повторный вызов безопасен.
  void _stopTerminalStream(_TerminalOutputEntry entry) {
    final sessionId = entry.streamSessionId;
    if (entry.stream != null && !entry.streamClosed && sessionId != null) {
      _logTerminalStream('terminal.stream.closed', sessionId, entry, 'stopped');
    }
    entry.streamClosed = true;
    entry.streamTimer?.cancel();
    entry.streamTimer = null;
  }

  /// События жизни потока терминала (debug): запуск и закрытие. Поля —
  /// `session_id` (корреляция), `terminal_id`, у закрытия ещё `reason`
  /// (`exit` — дочитан и отправлен `exit`; `stopped` — release, удаление,
  /// обрыв соединения (Disconnected/Failed), смена соединения, `dispose`).
  /// Текст вывода и имя `stream` не пишутся
  /// (§16: диагностика потока без данных; design.md «Журнал»).
  void _logTerminalStream(
    String event,
    SessionId sessionId,
    _TerminalOutputEntry entry, [
    String? reason,
  ]) {
    _logger
        .bind({logComponentKey: clientComponent})
        .withCorrelation(
          connectionGeneration: _generation,
          sessionId: sessionId.value,
        )
        .debug(
          event,
          context: {
            'terminal_id': entry.snapshot.terminalId.value,
            'reason': ?reason,
          },
        );
  }

  /// `terminal.output.dropped` (debug, D12): число снимков и причина, без
  /// `terminalId` и текста; `session_id` — кроме смены соединения.
  void _logTerminalOutputsDropped({
    required int count,
    required String reason,
    SessionId? sessionId,
  }) {
    _logger
        .bind({logComponentKey: clientComponent})
        .withCorrelation(
          connectionGeneration: _generation,
          sessionId: sessionId?.value,
        )
        .debug(
          'terminal.output.dropped',
          context: {'count': count, 'reason': reason},
        );
  }
}

/// Наибольшая длина имени `stream` из `_meta.codelab.terminalEvents`, которое
/// клиент принимает; та же граница у агента (D4 «Форма и размер»).
const _terminalStreamNameMaxLength = 64;

/// Методы потока терминала (расширение `terminalEvents`, D4).
const _terminalOutputStreamMethod = '_codelab/terminal/output';
const _terminalExitStreamMethod = '_codelab/terminal/exit';

/// Запись реестра снимков: процесс-владелец, текущий снимок и подписка.
///
/// [releaseSeq] — порядок освобождения (вытеснение самого раннего, D6);
/// `null` у неосвобождённых. [dirty] — вывод изменился после последней
/// публикации (склейка, D5).
final class _TerminalOutputEntry {
  _TerminalOutputEntry(this.handle, this.snapshot);

  final TerminalProcessHandle handle;
  TerminalOutput snapshot;
  StreamSubscription<void>? subscription;
  int? releaseSeq;
  var dirty = false;

  /// Сессия потока: нужна журналу закрытия из [_stopTerminalStream].
  SessionId? streamSessionId;

  /// Поток `_codelab/terminal/*` (D4): имя `stream` от агента; `null` —
  /// потока нет. Остальные поля осмысленны только при `stream != null`.
  String? stream;

  /// Поколение соединения, в котором создан терминал: поток прежнего
  /// поколения молчит.
  int streamGeneration = 0;

  /// Курсор: абсолютная позиция первого ещё не отправленного байта.
  int sent = 0;

  /// Таймер окна объединения; `null` — окно не открыто.
  Timer? streamTimer;

  /// Поток закрыт (exit отправлен, release, удаление): уведомлений больше нет.
  bool streamClosed = false;
}

final class _PendingAcpRequest {
  _PendingAcpRequest(this.method, {this.raw = false}) {
    // Ответ может прийти, пока кадр запроса ещё отправляется: синхронный
    // транспорт доставляет его до того, как `_sendRequest` начнёт ждать
    // [future]. Без слушателя ошибка ответа стала бы необработанной; `ignore`
    // только снимает это, а ожидающий позже всё равно получает ошибку.
    _completer.future.ignore();
  }

  final String method;

  /// Расширение вне реестра ACP: результат не декодируется кодеком.
  final bool raw;
  final _completer = Completer<Object>();

  Future<Object> get future => _completer.future;

  void complete(Object value) => _completer.complete(value);

  void completeError(Object error) => _completer.completeError(error);
}

final class _PendingPermissionRequest {
  const _PendingPermissionRequest({required this.requestId});

  final JsonRpcId requestId;
}

DiagnosticSeverity _mapDiagnosticSeverity(
  AcpTransportDiagnosticSeverity severity,
) {
  return switch (severity) {
    AcpTransportDiagnosticSeverity.debug => DiagnosticSeverity.debug,
    AcpTransportDiagnosticSeverity.info => DiagnosticSeverity.info,
    AcpTransportDiagnosticSeverity.warning => DiagnosticSeverity.warning,
    AcpTransportDiagnosticSeverity.error => DiagnosticSeverity.error,
  };
}

ConnectionFailureReason _connectionFailureReasonFor(
  AcpTransportErrorCode code,
) {
  return switch (code) {
    AcpTransportErrorCode.startFailed => ConnectionFailureReason.startFailed,
    AcpTransportErrorCode.sendFailed => ConnectionFailureReason.sendFailed,
    AcpTransportErrorCode.receiveFailed =>
      ConnectionFailureReason.receiveFailed,
    AcpTransportErrorCode.protocolViolation =>
      ConnectionFailureReason.protocolViolation,
    AcpTransportErrorCode.closed => ConnectionFailureReason.closed,
    AcpTransportErrorCode.timeout => ConnectionFailureReason.timeout,
    AcpTransportErrorCode.disconnected => ConnectionFailureReason.disconnected,
    AcpTransportErrorCode.unknown => ConnectionFailureReason.unknown,
  };
}

/// `_meta.codelab.critical: true` запроса одобрения: так Dart-агент помечает
/// опасные команды (`AcpPermissionGate`). Только булево `true` — признак;
/// чужие значения игнорируются (forward compatibility `_meta`).
bool _isCritical(Map<String, Object?>? meta) {
  final codelab = meta?['codelab'];
  return codelab is Map && codelab['critical'] == true;
}

/// Классифицирует ошибку `session/prompt` для `PromptTurn.failure`
/// (spec `acp-protocol-client` «Типизированный сбой prompt turn»).
PromptFailure _promptFailureOf(Object error) => switch (error) {
  AcpConnectionLostException() => const PromptFailure.connectionLost(),
  AcpClientApplicationException(cause: final JsonRpcError cause) =>
    PromptFailure.fromJsonRpcError(cause),
  AcpClientApplicationException(:final message) => PromptFailure.unknown(
    message: message,
  ),
  _ => PromptFailure.unknown(message: '$error'),
};

/// Обновление сессии в буфере (реплей `session/load`, ранние обновления) вместе
/// с признаком «вид вызова был незнаком кодеку» (D9 change
/// `tolerate-unknown-tool-kind`): признак считается один раз по сырым params
/// при приёме и не теряется, пока обновление ждёт применения.
typedef _BufferedUpdate = ({SessionUpdate update, bool toolKindUnrecognized});

/// Причина массового завершения terminal-процессов (D15).
///
/// Почему enum, а не строка: закрытый набор значений, который попадает в
/// журнал как поле `reason` события `terminal_processes_killed`.
enum _TerminalKillReason {
  /// Разрыв или замена соединения.
  connectionClosed('connection_closed'),

  /// Закрытие ядра клиента ([AcpClientApplication.dispose]).
  dispose('dispose');

  const _TerminalKillReason(this.logName);

  /// Значение поля `reason` в журнале.
  final String logName;
}

/// Итог возобновлённого хода из `_meta.codelab.turnEnded`
/// (`agent-core/13-acp-adapter.md` §13.5, шаг 9; design D3 change
/// `add-resumed-turn-after-reload`).
sealed class _TurnEnded {
  const _TurnEnded();
}

/// `{"stopReason": "<wire>"}` — как ответ на `session/prompt`.
final class _TurnEndedStop extends _TurnEnded {
  const _TurnEndedStop(this.stopReason);

  final StopReason stopReason;
}

/// `{"error": {"errorClass", "message", "retryable"}}` — ход завершился сбоем.
final class _TurnEndedError extends _TurnEnded {
  const _TurnEndedError(this.message);

  final String message;
}

/// Форма, которой нет в §13.5: ход закрывается с ошибкой и диагностикой.
final class _TurnEndedUnrecognized extends _TurnEnded {
  const _TurnEndedUnrecognized(this.raw);

  final Object? raw;
}
