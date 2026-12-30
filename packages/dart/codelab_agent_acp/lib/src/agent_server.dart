import 'dart:async';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart' as acp;
import 'package:codelab_acp_transports/codelab_acp_transports.dart';
import 'package:codelab_agent_core/codelab_agent_core.dart';

import 'acp_client_env.dart';
import 'acp_permission_gate.dart';
import 'acp_timeouts.dart';
import 'background_extension.dart';
import 'client_shell_overlay_env.dart';
import 'config_options.dart';
import 'connection/acp_error.dart';
import 'connection/client_requests.dart';
import 'connection/inbound_router.dart';
import 'connection/outbound_queue.dart';
import 'connection/pending_requests.dart';
import 'prompt_content.dart';
import 'session_bridge.dart';
import 'session_actions.dart';
import 'session_paths.dart';
import 'terminal_events.dart';
import 'usage_accounting.dart';

/// Наблюдаемая сторона команд и листинга для нового моста (D10).
typedef _Execution = ({String exec, String listing, String? reason});

/// Разрешённая папка на машине агента (add-agent-remote-exec, D2).
///
/// Хост передаёт абсолютные нормализованные пути ядра. До обращения к ФС
/// сервер принимает обе формы, после раскрытия ссылок — только [resolved].
final class WorkspaceRoot {
  const WorkspaceRoot({required this.path, required this.resolved});

  /// Путь, заданный оператором, например `/tmp/w`.
  final String path;

  /// Путь после раскрытия ссылок, например `/private/tmp/w`.
  final String resolved;
}

/// Настройки ACP-сервера, которые задаёт хост (§13.1).
///
/// Как использовать: бинарь по stdio передаёт [localListing] — клиент и
/// агент на одной машине, `ls` и `search` идут по локальной ФС; по
/// WebSocket его нет, и хост выключает `fileListing` при сборке ядра
/// (design.md change `add-dart-agent-acp-server`, D5).
///
/// Встроенный агент (профили `embedded-*`) передаёт [localEnv]: файлы,
/// команды и листинг исполняет сам хост (design.md change
/// `add-embedded-agent-mode`, D4; `agent-core-architecture` §13.1).
final class AcpServerConfig {
  const AcpServerConfig({
    required this.agentInfo,
    this.detachGrace = const Duration(seconds: 30),
    this.timeouts = const AcpTimeouts(),
    this.localListing,
    this.localEnv,
    this.workspaceRoots,
    this.shellThroughClient = false,
    this.requireLocalShell,
    this.hostPaths = HostPaths.posix,
  });

  /// `agentInfo` ответа `initialize`.
  final acp.Implementation agentInfo;

  /// Сколько отсоединённая сессия ждёт переподключения (§13.10).
  final Duration detachGrace;
  final AcpTimeouts timeouts;

  /// Локальный env для `listDir` сессии с рабочей папкой `cwd`.
  final ExecutionEnv Function(String cwd)? localListing;

  /// Фабрика env сессии по её `cwd`, которую задаёт хост встроенного агента.
  ///
  /// Почему: клиент и агент в одном процессе, и гонять файлы и команды через
  /// `fs/*` и `terminal/*` того же процесса незачем (§10.4 `shellExec:
  /// transport local`). Объявленные клиентом `fs` и `terminal` разрешают
  /// агенту вызывать эти методы, но не обязывают (`09-File System.md`,
  /// `10-Terminal.md`), поэтому `initialize` не меняется (D4).
  ///
  /// Для чего: если задана, `session/new` и `session/load` ставят сессии env
  /// `localEnv(cwd)` вместо `AcpClientExecutionEnv` и [localListing]; запросы
  /// `fs/*` и `terminal/*` клиенту не уходят. Gate остаётся
  /// `AcpPermissionGate` (вопрос идёт `session/request_permission`),
  /// containment по `cwd` даёт `BoundedEnv` ядра (ENV-2).
  ///
  /// Как использовать: фабрика обязана быть без побочных эффектов (без
  /// обращения к ФС, без валидации cwd): сервер один раз вызывает её с cwd
  /// `/` при создании (если в профиле `fileListing`), чтобы проверить
  /// `env is DirectoryListing`, затем на каждый `session/new` и
  /// `session/load` — для проверки существования каталога и env сессии.
  /// Такой env заменяет [localListing]: листинг обязан дать сам `localEnv`,
  /// иначе `HostWiringException`. Без поля поведение прежнее (§13.9).
  final ExecutionEnv Function(String cwd)? localEnv;

  /// Непустой список допустимых корней сессий (add-agent-remote-exec, D2).
  ///
  /// Хост задаёт его вместе с [localEnv], реализующим [PathResolver].
  /// При `null` проверка корней отключена. Сервер фиксирует список при сборке.
  final List<WorkspaceRoot>? workspaceRoots;

  /// Исполнять `exec` и фоновые команды через `terminal/*` клиента при
  /// локальных файлах (design.md change `show-embedded-exec-output`, D2).
  ///
  /// Почему: при [localEnv] весь env локальный, и клиент не видит терминала
  /// команды. Вывод встроенного агента должен показываться встроенным
  /// терминалом ACP, поэтому команды идут клиенту, а файлы остаются у хоста.
  ///
  /// Для чего: при `true` и клиенте с `terminal` env сессии — составной
  /// (`ClientShellOverlayEnv`): `exec` и `spawn` через клиента, остальное
  /// локально. Правила выбора при открытии сессии, первое сработавшее решает
  /// (D2, D13): (1) [requireLocalShell] вернула `true` — локально,
  /// `sandbox_required`; (2) хост Windows (`hostPaths.isWindows`) — локально,
  /// `host_shell_unsupported`; (3) клиент не объявил `terminal` — локально,
  /// `client_no_terminal`; (4) иначе через клиента. Локальный путь — прежний
  /// env `localEnv`.
  ///
  /// Как использовать: только вместе с [localEnv]; без него конструктор
  /// [AcpAgentServer] бросает `HostWiringException` (поле бессмысленно, а
  /// молчаливое игнорирование скрыло бы ошибку проводки).
  final bool shellThroughClient;

  /// Нужно ли исполнять команды сессии с рабочей папкой `cwd` локально (D12).
  ///
  /// Почему: песочницу записи ОС и снятие защиты по одобренному вызову
  /// (PERM-4, PERM-11) не передать через `terminal/create`; пользователь,
  /// потребовавший песочницу, получает её полностью.
  ///
  /// Для чего: сервер не разбирает конфигурацию, решение даёт хост. Функцию
  /// сервер вызывает один раз при открытии сессии, с путём ядра `cwd`, до
  /// проверки `terminal`; `true` — локальный env и `reason: sandbox_required`.
  /// Открытую сессию перезагрузка конфигурации не переключает.
  ///
  /// Как использовать: хост задаёт функцию по действующему значению ключа
  /// песочницы; `null` — правило не действует. Имеет смысл только вместе с
  /// [shellThroughClient].
  final bool Function(String cwd)? requireLocalShell;

  /// Стиль путей хоста агента: правило перевода `cwd` запросов и исходящих
  /// путей (design.md change `unify-host-paths`, D6, D7).
  ///
  /// Почему: ядро работает с путями вида `/c/proj`, а клиент присылает `cwd` и
  /// ждёт пути в форме ОС агента (`C:\proj`). Сервер не угадывает стиль по виду
  /// строки: на POSIX-агенте `C:\proj` превратился бы в чужой каталог `/c/proj`
  /// (D7).
  ///
  /// Для чего: входящий `cwd` `session/new`, `session/load`, `session/list`
  /// переводится в путь ядра до любого IO, а пути для клиента (`locations`,
  /// `diff`, `fs/*`, `terminal/create`, `SessionInfo.cwd`) — обратно.
  ///
  /// Как использовать: хост задаёт один и тот же экземпляр, что и окружению
  /// сессии (`localHostPaths` в `codelab_agent_io`, D7). По умолчанию
  /// [HostPaths.posix]: хост, забывший стиль на Windows, получает `-32602` на
  /// `C:\…` (fail-closed), а не молчаливую порчу путей.
  final HostPaths hostPaths;
}

/// ACP-сервер Dart-агента: проекция `AgentRuntime` в ACP
/// (`agent-core-architecture` §13).
///
/// Почему отдельный пакет над ядром: ядро не знает протокола (LOOP-6), а
/// клиенты говорят только по ACP (`AGENTS.md` §5). Сервер переводит кадры
/// в вызовы `AgentRuntime` / `AgentSession`, а события ядра — в
/// `session/update`.
///
/// Как использовать: хост собирает ядро `buildAgentCore`, создаёт сервер и
/// вызывает [serve] для каждого транспорта; [serve] завершается, когда
/// соединение закрыто. [shutdown] — при выходе хоста.
final class AcpAgentServer {
  AcpAgentServer({
    required BuiltAgentCore core,
    required this.config,
    required Logger logger,
    required this.clock,
  }) : _core = core,
       _roots = config.workspaceRoots == null
           ? null
           : List<WorkspaceRoot>.unmodifiable(config.workspaceRoots!),
       _logger = logger {
    if (_roots case final roots?) {
      if (roots.isEmpty || config.localEnv?.call('/') is! PathResolver) {
        throw const HostWiringException(
          'workspaceRoots requires a non-empty list and a localEnv '
          'implementing PathResolver',
        );
      }
    }
    if (config.shellThroughClient && config.localEnv == null) {
      throw const HostWiringException(
        'AcpServerConfig.shellThroughClient requires AcpServerConfig.localEnv: '
        'there are no local files for the shell-through-client mode to keep',
      );
    }
    // Реестр инструментов общий на ядро, а локальный листинг — свойство
    // хоста: они должны совпадать (design.md, D5). Env от хоста (`localEnv`)
    // листинг не получает из оверлея, поэтому реализовать его обязан сам
    // (change `add-embedded-agent-mode`, D4).
    if (core.plan.profile.isOn(HostCapability.fileListing)) {
      final localEnv = config.localEnv;
      if (localEnv != null) {
        if (localEnv('/') is! DirectoryListing) {
          throw const HostWiringException(
            'capability fileListing requires the env from '
            'AcpServerConfig.localEnv to implement DirectoryListing: '
            'ls and search have nowhere to go without it',
          );
        }
      } else if (config.localListing == null) {
        throw const HostWiringException(
          'capability fileListing requires AcpServerConfig.localListing: '
          'ls and search have nowhere to go without it',
        );
      }
    }
  }

  final BuiltAgentCore _core;
  final List<WorkspaceRoot>? _roots;
  final AcpServerConfig config;
  final Logger _logger;

  /// Часы хоста: таймауты запросов и окно переподключения (§13.10).
  final Clock clock;
  final _connections = <_Connection>{};

  /// Сессии всех соединений по `sessionId`.
  final _sessions = <String, SessionBridge>{};
  var _shuttingDown = false;

  AgentRuntime get _runtime => _core.runtime;

  /// Принимает ли план ядра HTTP-серверы MCP (`mcpCapabilities.http`).
  bool get _mcpHttp => switch (_core.plan.profile.states[HostCapability.mcp]) {
    CapabilityTransport(:final transports) => transports.contains('http'),
    _ => false,
  };

  bool get _persistent =>
      _core.plan.profile.isOn(HostCapability.sessionPersistence);

  /// Обслуживает одно соединение до его закрытия.
  ///
  /// Вход закрыт (EOF stdin, закрытый сокет) — соединение отвечает на уже
  /// прочитанные запросы, отправляет очередь и закрывает транспорт; только
  /// после этого [serve] завершается (§13.10). У stdio выход живёт дольше
  /// входа: `echo '{…}' | codelab-agent serve --stdio` ждёт ответа после EOF.
  Future<void> serve(AcpTransport transport) async {
    final connection = _Connection(this, transport);
    _connections.add(connection);
    try {
      await connection.run();
      await connection.close();
    } finally {
      _connections.remove(connection);
    }
  }

  /// Безопасное завершение (§13.10): новые запросы получают `-32603`,
  /// ходы отменяются и дожидаются `TurnEnded` не дольше [grace], сессии
  /// закрываются (журналы дописаны), затем закрываются транспорты.
  ///
  /// Сбой закрытия одной сессии или одного соединения не оставляет открытыми
  /// остальные: первую ошибку [shutdown] бросает в конце. Поэтому хост обязан
  /// вызвать `runtime.dispose()` и после ошибки: сбой каждой сессии пишет в
  /// лог именно `dispose()` (`session.close.failed`).
  Future<void> shutdown({Duration grace = const Duration(seconds: 5)}) async {
    _shuttingDown = true;
    final bridges = [..._sessions.values];
    final turns = [
      for (final bridge in bridges)
        if (bridge.cancel()) bridge.idle,
    ];
    if (turns.isNotEmpty && grace > Duration.zero) {
      await Future.any([Future.wait(turns), clock.delay(grace)]);
    }
    (Object, StackTrace)? failure;
    for (final bridge in bridges) {
      try {
        await bridge.close();
      } on Object catch (error, stack) {
        failure ??= (error, stack);
      }
    }
    _sessions.clear();
    for (final connection in [..._connections]) {
      try {
        await connection.close();
      } on Object catch (error, stack) {
        // Только класс: текст ошибки транспорта может нести адрес или путь.
        // Саму ошибку получает хост и решает, что о ней писать.
        _logger.log(
          LogLevel.warning,
          'acp.connection.close_failed',
          fields: {'error_class': error.runtimeType.toString()},
        );
        failure ??= (error, stack);
      }
    }
    if (failure case (final error, final stack)) {
      Error.throwWithStackTrace(error, stack);
    }
  }

  /// Соединение закрыто: его сессии ждут переподключения (D7).
  void _detach(_Connection connection) {
    for (final bridge in _sessions.values) {
      if (identical(bridge.owner, connection)) {
        bridge.detach(config.detachGrace);
      }
    }
  }
}

/// Одно соединение: маршрутизатор, очередь, запросы агента и состояние
/// `initialize` (§13.1, §13.2).
final class _Connection {
  _Connection(this._server, this._transport) : _pending = PendingRequests() {
    _outbound = OutboundQueue(_transport, logger: _server._logger);
    _requests = ClientRequests(
      outbound: _outbound,
      pending: _pending,
      clock: _server.clock,
      logger: _server._logger,
    );
    _router = InboundRouter(
      transport: _transport,
      outbound: _outbound,
      pending: _pending,
      logger: _server._logger,
      onRequest: _onRequest,
      onNotification: _onNotification,
    );
  }

  final AcpAgentServer _server;
  final AcpTransport _transport;
  final PendingRequests _pending;
  late final OutboundQueue _outbound;
  late final ClientRequests _requests;
  late final InboundRouter _router;

  /// Возможности клиента из `initialize`; `null` — `initialize` не было.
  acp.ClientCapabilities? _client;

  Logger get _logger => _server._logger;

  Future<void> run() async {
    await _transport.start();
    await _router.run();
    _pending.failAll(const ClientDisconnected());
    _server._detach(this);
  }

  Future<void>? _closing;

  /// Ответы на начатые запросы, затем отправка очереди и закрытие
  /// транспорта. Повторный вызов — та же операция: закрывают и `serve`
  /// после конца входа, и `shutdown`.
  Future<void> close() => _closing ??= () async {
    await _router.drained;
    await _outbound.idle;
    await _transport.close();
  }();

  Future<Reply> _onRequest(acp.JsonRpcRequest request) async {
    if (_server._shuttingDown) {
      throw const AcpRequestError(
        acp.jsonRpcInternalErrorCode,
        'shutting down',
      );
    }
    final method = request.method;
    if (method == acp.initializeMethod) {
      return _initialize(request.params);
    }
    if (_client == null && method.startsWith('session/')) {
      throw const AcpRequestError.invalidRequest('initialize required');
    }
    return switch (method) {
      acp.sessionNewMethod => _sessionNew(request.params, request.id),
      acp.sessionListMethod => _sessionList(request.params, request.id),
      acp.sessionLoadMethod => _sessionLoad(request.params, request.id),
      acp.sessionPromptMethod => _sessionPrompt(request.params),
      acp.sessionSetConfigOptionMethod => _setConfigOption(request.params),
      acp.sessionSetModeMethod => _setMode(request.params),
      // Терпимость: уведомление, присланное запросом, получает ещё и ответ
      // null (§13.7, шаг 6).
      acp.sessionCancelMethod => _cancelRequest(request.params),
      usageLedgerMethod => _usageLedger(request.params),
      backgroundKillMethod => _backgroundKill(request.params),
      sessionRenameMethod ||
      sessionArchiveMethod ||
      sessionDeleteMethod => _sessionAction(request),
      _ => throw AcpRequestError.methodNotFound('Method not found: $method'),
    };
  }

  Future<void> _onNotification(acp.JsonRpcNotification notification) async {
    switch (notification.method) {
      case acp.sessionCancelMethod:
        _cancel(notification.params);
      // Расширение `terminalEvents` (D4): поток вывода терминала клиента.
      // Данные клиента — недоверенный ввод, разбирает реестр потоков.
      case terminalOutputMethod:
        _requests.streams.deliver(notification.params, isExit: false);
      case terminalExitMethod:
        _requests.streams.deliver(notification.params, isExit: true);
      default:
        _logger.log(
          LogLevel.info,
          'acp.notification.unknown',
          fields: {'method': notification.method},
        );
    }
  }

  /// `initialize` (§13.2): версия всегда 1, возможности — по профилю.
  Future<Reply> _initialize(Object? params) async {
    if (_client != null) {
      throw const AcpRequestError.invalidRequest('already initialized');
    }
    final request = acp.acpInitialize.decodeParams(params);
    final raw = params is Map ? params : const <String, Object?>{};
    if (!raw.containsKey('clientCapabilities')) {
      // Иначе пропажа инструментов выглядит как поведение модели.
      _logger.log(LogLevel.warning, 'acp.client_capabilities.absent');
    }
    _client = request.clientCapabilities;
    // D14, D18 Т9, D19 п. 7: что клиент согласовал, видно в журнале (иначе
    // «нет уведомлений usage» не отличить от ошибки согласования).
    _logger.log(
      LogLevel.debug,
      'acp.extensions.negotiated',
      fields: {'keys': _negotiatedKeys(request.clientCapabilities.meta)},
    );
    final persistent = _server._persistent;
    final response = acp.InitializeResponse(
      protocolVersion: const acp.ProtocolVersion(1),
      agentCapabilities: acp.AgentCapabilities(
        loadSession: persistent,
        promptCapabilities: const acp.PromptCapabilities(
          image: true,
          embeddedContext: true,
        ),
        // `http` — по плану ядра: capability `mcp` с транспортом `http`;
        // `sse` всегда `false` (MCP объявил его устаревшим). Флага stdio в
        // ACP нет: он обязателен (`02-Initialization.md#mcp-capabilities`;
        // design.md change `add-agent-mcp-client`, D11).
        mcpCapabilities: acp.McpCapabilities(http: _server._mcpHttp),
        sessionCapabilities: acp.SessionCapabilities(
          list: persistent ? const acp.SessionListCapabilities() : null,
        ),
        meta: _codelabExtensions(
          request.clientCapabilities.meta,
          _server._runtime.subagents,
          sessionActions:
              persistent && sessionActionsConsent(request.clientCapabilities),
          background: backgroundConsent(request.clientCapabilities),
          terminalEvents: terminalEventsConsent(request.clientCapabilities),
        ),
      ),
      agentInfo: _server.config.agentInfo,
    );
    return Reply(acp.acpInitialize.encodeResult(response));
  }

  /// Блок объявлений расширений CodeLab `agentCapabilities._meta` (design.md
  /// change `add-subagents-and-tasks`, D9; §13.2).
  ///
  /// Почему по объявлению клиента: сторонний клиент (Zed) получает ответ
  /// «ровно эти поля», поэтому блок уходит, только если клиент прислал объект
  /// `clientCapabilities._meta.codelab` (пусть пустой). Неизвестные ключи и
  /// значения клиента игнорируются. `tasks` — всегда; `subagents` с
  /// `maxDepth` — только если ядро включило субагентов: [subagents] читается
  /// живым геттером `AgentRuntime.subagents` в момент `initialize` (D37), так
  /// что перезагрузка конфига меняет блок для следующих соединений.
  /// `usage` объявляется всегда рядом с `tasks` (change `add-usage-extension`,
  /// D3, D9).
  /// `subagentToolCalls` идёт рядом с `subagents` (D47 Т12): вызовы потомков
  /// проецируются только при включённых субагентах, а состав блока от того,
  /// что объявил клиент, не зависит; согласие клиента мост читает отдельно
  /// (D47 Т3).
  ///
  /// `background` — вывод фоновых задач клиенту и остановка пользователем
  /// (change `stream-background-job-output`, D14): ключ идёт, только если
  /// [background] истинно — клиент объявил его с целым `version: 1`; от режима
  /// фона сессий и профиля ответ не зависит (режим решается при открытии
  /// сессии). Иначе ключа нет, а `_codelab/background/kill` отвечает `-32601`.
  ///
  /// `terminalEvents` — поток вывода терминала клиента (change
  /// `stream-background-job-output`, D4): ключ идёт, только если
  /// [terminalEvents] истинно — клиент объявил `terminal: true` и ключ с целым
  /// `version: 1`; иначе ключа нет и фон идёт опросом (D5).
  ///
  /// `sessionActions` — действия над сессией по id (change
  /// `add-session-management-actions`, D3, D17): ключ идёт, только если
  /// [sessionActions] истинно — клиент объявил его с `version: 1` **и** у
  /// агента включён `sessionPersistence`; иначе ключа нет, а методы
  /// `_codelab/session/*` отвечают `-32601`.
  static Map<String, Object?>? _codelabExtensions(
    Map<String, Object?>? clientMeta,
    SubagentsInfo? subagents, {
    required bool sessionActions,
    required bool background,
    required bool terminalEvents,
  }) {
    if (clientMeta?['codelab'] is! Map) {
      return null;
    }
    return {
      'codelab': {
        'subagents': ?(subagents == null
            ? null
            : {'version': 1, 'maxDepth': subagents.maxDepth}),
        'subagentToolCalls': ?(subagents == null ? null : {'version': 1}),
        'tasks': {'version': 1},
        // Всегда, когда агент отвечает блоком (D3, D9): `usage` не зависит от
        // субагентов; согласие клиента мост читает через `usageConsent`.
        'usage': {'version': 1},
        // Всегда рядом с `usage` (change `add-usage-ledger`, D7): агент
        // принимает запрос `_codelab/session/usage/ledger`; ключ клиента
        // `usageLedger` ни на что не влияет.
        'usageLedger': {'version': 1},
        if (sessionActions) sessionActionsKey: {'version': 1},
        if (background) backgroundKey: {'version': 1},
        if (terminalEvents) terminalEventsKey: {'version': 1},
      },
    };
  }

  /// Ключи `_meta.codelab` клиента, признанные согласованными (D14, D19 п. 7).
  ///
  /// Признаётся известный агенту ключ, согласованный по [codelabKeyAgreed]
  /// (объект с целым `version: 1`); неизвестные ключи и другие версии
  /// пропускаются, как и требует forward compatibility
  /// (`15-Extensibility.md`).
  static List<String> _negotiatedKeys(Map<String, Object?>? clientMeta) {
    return [
      for (final key in _knownExtensionKeys)
        if (codelabKeyAgreed(clientMeta, key)) key,
    ];
  }

  static const _knownExtensionKeys = [
    'subagents',
    'subagentToolCalls',
    'tasks',
    'usage',
    sessionActionsKey,
    backgroundKey,
    terminalEventsKey,
  ];

  /// `session/new` (§13.4) в объёме этапа 4.
  Future<Reply> _sessionNew(Object? params, acp.JsonRpcId requestId) async {
    final request = acp.acpSessionNew.decodeParams(params);
    final checked = await _checkCwd(
      request.cwd,
      method: acp.sessionNewMethod,
      requestId: requestId,
    );
    final cwd = checked.core;
    final mapped = _mapMcpServers(request.mcpServers);
    final wiring = _wire(cwd, checked.driveLetter);
    final AgentSession session;
    try {
      session = await _server._runtime.createSession(
        SessionSpec(cwd: cwd, ports: wiring.ports, mcpServers: mapped.servers),
      );
    } on ProjectConfigException catch (error) {
      throw _projectConfigInvalid(error, cwd: request.cwd);
    }
    // Пропуски пишутся после создания: id сессии известен только теперь.
    _logMcpSkips(session.id.value, mapped.skips);
    wiring.link.sessionId = session.id.value;
    _logBackgroundOff(session.id.value);
    _logExecution(session.id.value, wiring.execution);
    wiring.bridge.attach(session);
    _server._sessions[session.id.value] = wiring.bridge;
    final sessionId = acp.SessionId(session.id.value);
    final response = acp.NewSessionResponse(
      sessionId: sessionId,
      modes: sessionModes(session),
      configOptions: wiring.bridge.configOptions,
    );
    return Reply(
      acp.acpSessionNew.encodeResult(response),
      // Команды сессии `AgentSession.commands`: встроенные в порядке D2
      // (design.md change `add-agent-builtin-slash-commands`), затем шаблоны
      // (D9 change `add-agent-project-files`); без команд список пуст.
      after: () => _update(sessionId, wiring.bridge.availableCommandsUpdate),
    );
  }

  /// Лог причины, по которой у сессии нет фонового режима (design.md change
  /// `add-background-jobs`, D15, D15.1): клиент соединения не объявил
  /// `terminal`.
  ///
  /// Почему здесь, а не в `_wire`: id сессии `session/new` известен только
  /// после её создания, а лог несёт `session_id` (`AGENTS.md` §16). Пишется
  /// ровно один раз на сессию — на её открытии, не при `reattach`. При
  /// заданном хостом `localEnv` этот лог не пишется (D15.1).
  void _logBackgroundOff(String sessionId) {
    if (_server.config.localEnv != null || _client!.terminal) {
      return;
    }
    _logger.log(
      LogLevel.info,
      'acp.session.background_off',
      fields: {
        'session_id': sessionId,
        'reason': 'client_terminal_not_declared',
      },
    );
  }

  /// Сторона команд и листинга сессии (change `add-agent-remote-exec`, D10).
  ///
  /// Почему здесь, а не в `_wire`: `session_id` известен после создания
  /// сессии (как у [_logBackgroundOff]). Пишется один раз на открытие, не при
  /// `reattach`.
  /// Команды, пути и аргументы в запись не попадают.
  void _logExecution(String sessionId, _Execution e) {
    _logger.log(
      LogLevel.info,
      'acp.session.execution',
      fields: {
        'session_id': sessionId,
        'exec': e.exec,
        'listing': e.listing,
        if (e.reason != null) 'reason': e.reason,
      },
    );
  }

  /// Ошибка `session/new` / `session/load` для [ProjectConfigException]:
  /// `-32603` с `data.codelab.reason: "projectConfigInvalid"` (design.md
  /// change `require-project-folder`, D21, Q20 (a)).
  ///
  /// Почему явный `catch` у вызывающих: общий обработчик маршрутизатора
  /// отвечает на любое постороннее исключение `Internal error` без `data`, и
  /// клиент не отличил бы сбой конфигурации папки от ошибки агента. Почему
  /// такой `message`: это одна строка из всех проблем через `; ` без значений
  /// секретов (`ProjectConfigException.message`); других полей в `data`, кроме
  /// `codelab.reason`, нет, кодов ACP не добавляется — соглашение
  /// `acp_error.dart`.
  ///
  /// Лог несёт идентификаторы корреляции (`AGENTS.md` §16, C5.5): [cwd]
  /// запроса и, у `session/load`, [sessionId]. Значений конфига и текста
  /// проблем в нём нет — они могут содержать пути и секреты (CFG-2), в лог
  /// идёт только число проблем.
  AcpRequestError _projectConfigInvalid(
    ProjectConfigException error, {
    required String cwd,
    String? sessionId,
  }) {
    _logger.log(
      LogLevel.warning,
      'acp.session.project_config_invalid',
      fields: {
        'cwd': cwd,
        'session_id': ?sessionId,
        'issues': error.issues.length,
      },
    );
    return AcpRequestError(
      acp.jsonRpcInternalErrorCode,
      error.message,
      data: const {
        'codelab': {'reason': 'projectConfigInvalid'},
      },
    );
  }

  /// Отображает `mcpServers` запроса в `McpServerConfig` с `origin: session`
  /// (§13.4, шаг 2; design.md change `add-agent-mcp-client`, D11).
  ///
  /// Почему здесь пропускаются только `sse` и неизвестный `type`: это
  /// решение протокольного слоя (транспорт не поддерживается ACP-адаптером);
  /// capability, транспорт профиля, дубликаты и коллизии имён решает ядро
  /// (D6), поэтому правила одинаковы для ACP, встроенного режима и конфига.
  /// Пропуск — не ошибка запроса: остальные серверы и сессия живут.
  /// `_meta` серверов игнорируется.
  ({List<McpServerConfig> servers, List<_McpSkip> skips}) _mapMcpServers(
    List<acp.McpServer> servers,
  ) {
    final skips = <_McpSkip>[];
    void skip(String server, String transport, String reason) =>
        skips.add(_McpSkip(server, transport, reason));
    final result = <McpServerConfig>[];
    for (final server in servers) {
      switch (server) {
        case acp.McpServerStdio(:final name, :final command, :final args):
          result.add(
            McpStdioServerConfig(
              name: name,
              command: command,
              args: args,
              // При повторе имени переменной побеждает последняя (D11).
              env: {for (final v in server.env) v.name: v.value},
            ),
          );
        case acp.McpServerHttp(:final name, :final url, :final headers):
          final uri = Uri.tryParse(url);
          if (uri == null) {
            skip(name, 'http', 'invalid url');
            continue;
          }
          result.add(
            McpHttpServerConfig(
              name: name,
              url: uri,
              headers: [for (final h in headers) (h.name, h.value)],
            ),
          );
        case acp.McpServerSse(:final name):
          skip(name, 'sse', 'transport sse is not supported');
        case acp.McpServerUnknown(:final type, :final name):
          // Совместимость вперёд (`AGENTS.md` §7): неизвестный транспорт не
          // роняет запрос.
          skip(name ?? '', type, 'unknown transport');
      }
    }
    return (servers: result, skips: skips);
  }

  /// Пишет пропуски `mcp.server.skipped` с `session_id`. `name` и `type`
  /// пришли от клиента, поэтому в лог идут обрезанными до 64 рун (как
  /// `method` в D13).
  void _logMcpSkips(String sessionId, List<_McpSkip> skips) {
    for (final skip in skips) {
      _logger.log(
        LogLevel.info,
        'mcp.server.skipped',
        fields: {
          'session_id': sessionId,
          'server': _capRunes(skip.server),
          'transport': _capRunes(skip.transport),
          'reason': skip.reason,
        },
      );
    }
  }

  /// Env, gate и мост сессии этого соединения (D5, D6): файлы и команды —
  /// через клиента, листинг — локально, если хост его дал.
  ///
  /// Если хост задал `localEnv`, env сессии — `localEnv(cwd)` целиком
  /// (change `add-embedded-agent-mode`, D4; §13.1): `fs/*` и `terminal/*`
  /// не отправляются, даже если клиент их объявил. `ClientLink` остаётся
  /// для `AcpPermissionGate`, а `clientEnv` не создаётся: отменять
  /// незавершённые запросы к клиенту нечему.
  ///
  /// Без `localEnv` env сессии — `AcpClientBackgroundEnv`, если клиент
  /// объявил `terminal`, иначе `AcpClientExecutionEnv` без фонового режима
  /// (design.md change `add-background-jobs`, D15.1).
  ///
  /// [cwd] — путь ядра (`/c/proj`), [driveLetter] — буква диска `cwd` запроса
  /// в её регистре (D14). Исходящие пути сессии — один [SessionPaths] на мост,
  /// шлюз и env: буква диска обновляется в одном месте.
  ({
    ClientLink link,
    SessionBridge bridge,
    SessionHostPorts ports,
    _Execution execution,
  })
  _wire(String cwd, String? driveLetter) {
    final link = ClientLink(requests: _requests, capabilities: _client!);
    final paths = SessionPaths(
      hostPaths: _server.config.hostPaths,
      root: cwd,
      logger: _logger,
      sessionId: () => link.sessionId,
      driveLetter: driveLetter,
    );
    final localEnv = _server.config.localEnv;
    if (localEnv != null) {
      // Выбор исполнения команд (D2): правило D12 проверяется первым, до
      // `terminal`. Файлы и листинг всегда локальны.
      String? reason;
      var viaClient = false;
      if (_server.config.shellThroughClient) {
        if (_server.config.requireLocalShell?.call(cwd) ?? false) {
          reason = 'sandbox_required';
        } else if (_server.config.hostPaths.isWindows) {
          // Хост Windows (D13): `terminal/create` несёт `/bin/sh -c`, а
          // оболочки по стилю хоста у env клиента нет; команды остаются
          // локальными (`cmd /d /s /c`), как до change. Стиль берётся из
          // `hostPaths`, а не из `Platform` (`AGENTS.md` §11).
          reason = 'host_shell_unsupported';
        } else if (!link.capabilities.terminal) {
          reason = 'client_no_terminal';
        } else {
          viaClient = true;
        }
      }
      final AcpClientBackgroundEnv? clientEnv = viaClient
          ? AcpClientBackgroundEnv(
              link: link,
              cwd: cwd,
              timeouts: _server.config.timeouts,
              clock: _server.clock,
              logger: _logger,
              paths: paths,
            )
          : null;
      final bridge = SessionBridge(
        owner: this,
        sink: _notify,
        usageSink: _notifyFrame,
        link: link,
        clock: _server.clock,
        logger: _logger,
        clientEnv: clientEnv,
        paths: paths,
      );
      final ports = SessionHostPorts(
        env: clientEnv == null
            ? localEnv(cwd)
            : ClientShellOverlayEnv(local: localEnv(cwd), shell: clientEnv),
        gate: AcpPermissionGate(
          link,
          logger: _logger,
          waitForReconnect: bridge.waitForReconnect,
          announced: bridge.announced,
          paths: paths,
        ),
        extraBeforeToolCall: [bridge.markInProgress],
        // Команды `localEnv` идут на машине агента, а не у клиента через
        // `terminal/*`: рантайму можно разрешить `exec` с `cwd` в корне
        // навыка (design.md `add-agent-skills`, D5, D17, Q23). Через клиента
        // команды каталог навыка не видят (как в режиме без `localEnv`).
        execOnHost: clientEnv == null,
      );
      clientEnv
        ?..terminalShown = bridge.terminalShown
        ..terminalCreated = bridge.terminalCreated;
      return (
        link: link,
        bridge: bridge,
        ports: ports,
        execution: (
          exec: viaClient ? 'client' : 'local',
          listing: 'local',
          reason: reason,
        ),
      );
    }
    // Фоновый режим — только при объявленном `terminal` (`10-Terminal.md`,
    // «Checking Support»; design.md change `add-background-jobs`, D15, D15.1).
    // Решение принимается здесь, при открытии сессии (`session/new` и
    // `session/load` не открытой сессии), и в `AcpClientExecutionEnv` не
    // прячется: иначе лог причины пришлось бы писать из конструктора env.
    // `localListing` (`ListingOverlayEnv`) на возможность не влияет: обёртка
    // реализует `BackgroundShell` вместе с внутренним env (D3).
    final background = link.capabilities.terminal;
    final clientEnv = background
        ? AcpClientBackgroundEnv(
            link: link,
            cwd: cwd,
            timeouts: _server.config.timeouts,
            clock: _server.clock,
            logger: _logger,
            paths: paths,
          )
        : AcpClientExecutionEnv(
            link: link,
            cwd: cwd,
            timeouts: _server.config.timeouts,
            clock: _server.clock,
            logger: _logger,
            paths: paths,
          );
    final listing = _server.config.localListing;
    final bridge = SessionBridge(
      owner: this,
      sink: _notify,
      usageSink: _notifyFrame,
      link: link,
      clock: _server.clock,
      logger: _logger,
      clientEnv: clientEnv,
      paths: paths,
    );
    final ports = SessionHostPorts(
      env: listing == null
          ? clientEnv
          : ListingOverlayEnv(clientEnv, listing(cwd)),
      gate: AcpPermissionGate(
        link,
        logger: _logger,
        waitForReconnect: bridge.waitForReconnect,
        announced: bridge.announced,
        paths: paths,
      ),
      extraBeforeToolCall: [bridge.markInProgress],
      // `execOnHost` остаётся `false`: `terminal/*` исполняет клиент и не
      // видит каталог навыка агента (D17).
    );
    clientEnv
      ..terminalShown = bridge.terminalShown
      ..terminalCreated = bridge.terminalCreated;
    return (
      link: link,
      bridge: bridge,
      ports: ports,
      execution: (
        exec: 'client',
        listing: listing == null ? 'none' : 'local',
        reason: null,
      ),
    );
  }

  /// `session/load` (§13.5) в объёме MVP: реплей, хвост, затем ответ;
  /// переподключение идущего хода (шаги 3b, 8, 9).
  Future<Reply> _sessionLoad(Object? params, acp.JsonRpcId requestId) async {
    final request = acp.acpSessionLoad.decodeParams(params);
    final checked = await _checkCwd(
      request.cwd,
      method: acp.sessionLoadMethod,
      requestId: requestId,
      sessionId: request.sessionId.value,
    );
    final cwd = checked.core;
    final id = request.sessionId.value;
    final mapped = _mapMcpServers(request.mcpServers);
    _logMcpSkips(id, mapped.skips);
    final mcpServers = mapped.servers;
    var reconnect = false;
    final int generation;
    var bridge = _server._sessions[id];
    if (bridge != null) {
      // MVP: второй живой клиент идущего хода не подключается (шаг 3c).
      if (bridge.turnActive && !bridge.detached) {
        throw const AcpRequestError.invalidParams(
          'the session is busy in another connection',
          data: {
            'codelab': {'reason': 'sessionBusy'},
          },
        );
      }
      // Соединение могло закрыться, пока проверялась папка: его `_detach` уже
      // прошёл и второго не будет. Подхватив сессию, оно остановило бы окно
      // ожидания и заняло ход до его конца или отняло бы её у живого клиента
      // (`handle-late-terminal-create`, D11). Свою сессию без хода оно
      // загружает: у stdio выход живёт дольше входа (§13.10).
      if (_requests.isDisconnected &&
          (bridge.turnActive || !identical(bridge.owner, this))) {
        _logger.log(
          LogLevel.info,
          'acp.session.load_abandoned',
          fields: {'session_id': id, 'request_id': requestId.toJsonValue()},
        );
        throw const AcpRequestError(
          acp.jsonRpcInternalErrorCode,
          'connection closed',
        );
      }
      // Сначала проверка и `reattach` без `await` между ними: пока набор
      // серверов применяется (подключение бывает долгим), сессия уже
      // принадлежит этому соединению, и параллельный `session/load` другого
      // соединения упрётся в `sessionBusy` (шаг 3c), а не перехватит ход.
      reconnect = bridge.reattach(
        owner: this,
        requests: _requests,
        capabilities: _client!,
        sink: _notify,
        usageSink: _notifyFrame,
      );
      generation = bridge.generation;
      // Клиент мог открыть ту же папку в другом регистре буквы диска: пути
      // сессии идут в регистре последнего `cwd` (D14). Для другого диска
      // буква не применяется: `SessionPaths` сверяет её с диском пути.
      bridge.paths?.driveLetter = checked.driveLetter;
      // Открытая сессия: серверы клиента заменяются без пересоздания (D11).
      // Без хода набор применяется до ответа; во время хода метод
      // возвращается сразу, набор применит ядро после `TurnEnded`.
      try {
        await bridge.session.setMcpServers(mcpServers);
      } on Object catch (error) {
        // Сбой замены не должен ронять `session/load`, но и теряться не может.
        _logger.log(
          LogLevel.warning,
          'mcp.servers.replace_failed',
          fields: {'session_id': id, 'error': error.runtimeType.toString()},
        );
      }
      // Зеркало проверки ветки нового load (DEL-2; design.md change
      // `add-session-management-actions`, D5): реаттач простаивающей сессии
      // не под `_serialById` рантайма, и пока `setMcpServers` ждёт, другое
      // соединение удаляет её через `_codelab/session/delete`. Без проверки
      // ушёл бы реплей из устаревшего снимка и успех на удалённую сессию.
      // `release()` не зовём: `_codelab/session/delete` сам снимает мост с
      // реестра и освобождает его, повтор был бы двойным освобождением.
      if (bridge.session.isClosed) {
        throw AcpRequestError.notFound('Session not found: $id');
      }
    } else {
      final wiring = _wire(cwd, checked.driveLetter)..link.sessionId = id;
      final AgentSession session;
      // Рантайм передаёт путь только функции допуска. Сохраняем его для
      // диагностики отказа, клиенту пути журнала не раскрываем (D2).
      late String headerCwd;
      try {
        session = await _server._runtime.loadSession(
          SessionId(id),
          wiring.ports,
          cwd: cwd,
          mcpServers: mcpServers,
          admitJournalCwd: _server._roots == null
              ? null
              : (path) {
                  headerCwd = path;
                  return _admitJournalCwd(path);
                },
        );
      } on SessionCwdNotAdmitted {
        throw _outsideRoots(headerCwd, sessionId: id, journal: true);
      } on SessionNotFound {
        throw AcpRequestError.notFound('Session not found: $id');
      } on ProjectConfigException catch (error) {
        throw _projectConfigInvalid(error, cwd: request.cwd, sessionId: id);
      }
      _logBackgroundOff(id);
      bridge = wiring.bridge..attach(session);
      generation = bridge.generation;
      // Засев суммы сессии журналом (D8): до реплея, пока событий хода нет.
      await bridge.seedUsage();
      // Окно между `loadSession` и регистрацией не под `_serialById` рантайма:
      // `_codelab/session/delete` (в том числе с другого соединения) видит
      // сессию простаивающей, закрывает её и стирает журнал. Мёртвый мост в
      // реестр не кладём, иначе следующий `session/load` переподключился бы
      // к нему вместо `-32002`, а `session/prompt` упал бы (DEL-2; design.md
      // change `add-session-management-actions`, D5).
      if (session.isClosed) {
        await bridge.release();
        throw AcpRequestError.notFound('Session not found: $id');
      }
      _server._sessions[id] = bridge;
      _logExecution(id, wiring.execution);
    }
    // За время setMcpServers или чтения журнала тот же клиент мог
    // загрузить сессию повторно. Старая загрузка больше ею не управляет.
    void checkGeneration() {
      if (bridge!.generation != generation) {
        throw const AcpRequestError(
          acp.jsonRpcInternalErrorCode,
          'session load superseded',
        );
      }
    }

    // Кадры живого хода, придержанные на время реплея дерева, уходят после
    // него; мост отпускает их сам, в том числе при ошибке.
    final Object? result;
    try {
      checkGeneration();
      await bridge.replayInto((update) => _update(request.sessionId, update));
      checkGeneration();
      result = acp.acpSessionLoad.encodeResult(
        acp.LoadSessionResponse(
          modes: sessionModes(bridge.session),
          configOptions: bridge.configOptions,
        ),
      );
    } on Object {
      // Загрузка не удалась, `resume` не придёт: сессия снова ждёт
      // переподключения. Иначе вопрос разрешения висел бы без срока, а
      // повторный `session/load` получал бы `sessionBusy` (D11).
      if (reconnect && _holds(bridge, generation) && !bridge.session.isClosed) {
        bridge.loadFailed(
          _server.config.detachGrace,
          disconnected: ClientRequests(
            outbound: _outbound,
            pending: PendingRequests()..failAll(const ClientDisconnected()),
            clock: _server.clock,
            logger: _logger,
          ),
        );
      }
      rethrow;
    }
    return Reply(
      result,
      // Снимок `load` идёт сразу после ответа и до возобновления идущего хода
      // (D8): реплей к этому моменту выпущен, сброс usage клиента v1 при
      // загрузке стереть его уже не может.
      after: () {
        // Пока шёл реплей, соединение закрылось, и сессию мог подхватить
        // другой клиент: запоздалое завершение отпустило бы вопрос раньше
        // ответа на его `session/load` (AGENTS.md §9; D11).
        if (!_holds(bridge!, generation)) {
          return;
        }
        // Сбой снимка не отнимает возобновление хода у нового владельца и
        // не уходит необработанным из роутера: только warning с классом
        // исключения, без текста (D8, D15).
        try {
          bridge.sendLoadSnapshot();
        } on Object catch (error) {
          _logger.log(
            LogLevel.warning,
            'acp.usage.load_snapshot_failed',
            fields: {
              'session_id': id,
              'error_class': error.runtimeType.toString(),
            },
          );
        } finally {
          if (reconnect) {
            bridge.resume();
          }
        }
        // Догон вывода фоновых задач — после ответа и реплея (D14); сбой
        // догона не отнимает у клиента загруженную сессию.
        try {
          final jobs = bridge.startBackgroundCatchUp();
          if (jobs > 0) {
            _logger.log(
              LogLevel.info,
              'acp.background.catch_up',
              fields: {'session_id': id, 'jobs': jobs},
            );
          }
        } on Object catch (error) {
          _logger.log(
            LogLevel.warning,
            'acp.background.catch_up_failed',
            fields: {
              'session_id': id,
              'error_class': error.runtimeType.toString(),
            },
          );
        }
      },
    );
  }

  /// Сессия подключена к этому соединению. Нужна `session/load` после
  /// ожиданий: за это время соединение могло закрыться, а владелец смениться.
  bool _holds(SessionBridge bridge, int generation) =>
      bridge.generation == generation &&
      identical(bridge.owner, this) &&
      !bridge.detached;

  /// `session/set_config_option` (§13.6): сначала сессия, затем значение;
  /// ответ — полный список опций без дублирующего уведомления (ACP-11).
  Future<Reply> _setConfigOption(Object? params) async {
    final request = acp.acpSessionSetConfigOption.decodeParams(params);
    final bridge = _bridge(request.sessionId, acp.sessionSetConfigOptionMethod);
    final value = request.value.value;
    switch (request.configId.value) {
      case 'mode':
        await bridge.setMode(_mode(value));
      case 'model'
          when bridge.session.models.models.any((m) => m.id.value == value):
        await bridge.setModel(ModelId(value));
      case 'effort' when bridge.session.model.supportsReasoning:
        await bridge.setEffort(
          parseEffort(value) ??
              (throw AcpRequestError.invalidParams('unknown value: $value')),
        );
      case agentConfigId
          when bridge.session.agents.any((a) => a.name == value) ||
              (bridge.session.agents.isNotEmpty && value == defaultAgentName):
        await bridge.setAgent(value);
      case 'model' || agentConfigId:
        throw AcpRequestError.invalidParams('unknown value: $value');
      default:
        throw AcpRequestError.invalidParams(
          'unknown config option: ${request.configId.value}',
        );
    }
    return Reply(
      acp.acpSessionSetConfigOption.encodeResult(
        acp.SetSessionConfigOptionResponse(configOptions: bridge.configOptions),
      ),
    );
  }

  /// `session/set_mode` (§13.6): та же смена, что `configId: "mode"`;
  /// ответ `{}` после `current_mode_update`.
  Future<Reply> _setMode(Object? params) async {
    final request = acp.acpSessionSetMode.decodeParams(params);
    final bridge = _bridge(request.sessionId, acp.sessionSetModeMethod);
    await bridge.setMode(_mode(request.modeId.value));
    return Reply(
      acp.acpSessionSetMode.encodeResult(const acp.SetSessionModeResponse()),
    );
  }

  static ModeId _mode(String value) =>
      ModeId.tryParse(value) ??
      (throw AcpRequestError.invalidParams('unknown mode: $value'));

  /// `session/list` (§13.5): страница хранилища.
  ///
  /// `cwd` запроса переводится в путь ядра (D6); `SessionInfo.cwd` уходит в
  /// форме хоста, а для записей той же папки, что `cwd` запроса, — с буквой
  /// диска запроса (D14): «две записи одной папки» не расходятся по регистру.
  Future<Reply> _sessionList(Object? params, acp.JsonRpcId requestId) async {
    final request = acp.acpSessionList.decodeParams(params);
    final hostCwd = request.cwd;
    final cwd = hostCwd == null
        ? null
        : _translateCwd(
            hostCwd,
            method: acp.sessionListMethod,
            requestId: requestId,
          );
    final letter = hostCwd == null
        ? null
        : SessionPaths.letterOf(_server.config.hostPaths, hostCwd);
    final SessionPage page;
    try {
      page = await _server._runtime.listSessions(
        cwd: cwd,
        cursor: request.cursor,
      );
    } on InvalidCursor {
      throw const AcpRequestError.invalidParams('invalid cursor');
    }
    // `archived` в `_meta.codelab` — только клиенту с согласием: без него
    // ответ остаётся прежним (agent-acp-server, «session/list без
    // согласования не несёт archived»; `15-Extensibility.md`).
    final withArchived = _sessionActionsAgreed;
    final response = acp.ListSessionsResponse(
      sessions: [
        for (final summary in page.items)
          if (_insideRoots(summary.cwd))
            acp.SessionInfo(
              sessionId: acp.SessionId(summary.id.value),
              cwd: SessionPaths(
                hostPaths: _server.config.hostPaths,
                root: summary.cwd,
                logger: _logger,
                sessionId: () => summary.id.value,
                driveLetter: summary.cwd == cwd ? letter : null,
              ).path(summary.cwd, 'SessionInfo.cwd'),
              title: summary.title,
              updatedAt: formatJournalTime(summary.updatedAt),
              meta: withArchived
                  ? {
                      'codelab': {'archived': summary.archived},
                    }
                  : null,
            ),
      ],
      nextCursor: page.nextCursor,
    );
    return Reply(acp.acpSessionList.encodeResult(response));
  }

  /// `session/prompt` (§13.7): ход в фоне, ответ — по `TurnEnded`.
  Future<Reply> _sessionPrompt(Object? params) async {
    final request = acp.acpSessionPrompt.decodeParams(params);
    final bridge = _bridge(request.sessionId, acp.sessionPromptMethod);
    final content = promptContent(request.prompt);
    if (bridge.turnActive) {
      _logger.log(
        LogLevel.info,
        'acp.prompt.rejected',
        fields: {'session_id': request.sessionId.value, 'reason': 'turnActive'},
      );
      throw const AcpRequestError.invalidParams(
        'a turn is already running',
        data: {
          'codelab': {'reason': 'turnActive'},
        },
      );
    }
    final response = await bridge.prompt(content);
    return Reply(acp.acpSessionPrompt.encodeResult(response));
  }

  /// Запрос клиента `_codelab/session/usage/ledger` (change `add-usage-ledger`,
  /// D6; `15-Extensibility.md`, «Custom Requests»; правила расширения —
  /// D17 change `add-usage-extension`): история usage сессии ходами, шагами
  /// и моделями.
  ///
  /// Сессия ищется среди открытых в сервере, как у `session/prompt`; путь к
  /// файлу из параметров не строится (D13). Запрос только читает: во время
  /// хода он обслуживается, а `session/cancel` его не отменяет — ответ
  /// строится из снимка журнала. Исключение свёртки — `-32603` с
  /// `data.codelab.reason: "usageLedgerFailed"`; сбой записи файла ошибкой не
  /// является (статус `notSaved`).
  Future<Reply> _usageLedger(Object? params) async {
    final map = params is Map ? params : const <Object?, Object?>{};
    final sessionId = map['sessionId'];
    final rebuild = map['rebuild'];
    if (sessionId is! String) {
      throw const AcpRequestError.invalidParams('sessionId must be a string');
    }
    if (rebuild != null && rebuild is! bool) {
      throw const AcpRequestError.invalidParams('rebuild must be a boolean');
    }
    final bridge = _bridge(acp.SessionId(sessionId), usageLedgerMethod);
    final started = _server.clock.now();
    final UsageLedgerResult built;
    try {
      built = await bridge.usageLedgerResult(rebuild: rebuild == true);
    } on Object catch (error) {
      _logger.log(
        LogLevel.warning,
        'acp.usage.ledger_failed',
        fields: {
          'session_id': sessionId,
          'error': error.runtimeType.toString(),
        },
      );
      throw const AcpRequestError(
        acp.jsonRpcInternalErrorCode,
        'usage ledger failed',
        data: {
          'codelab': {'reason': 'usageLedgerFailed'},
        },
      );
    }
    _logger.log(
      LogLevel.debug,
      'acp.usage.ledger',
      fields: {
        'session_id': sessionId,
        'rebuild': rebuild == true,
        'status': (built.result['ledger']! as Map)['status'],
        'turns': built.turns,
        'steps': built.steps,
        'duration_ms': _server.clock.now().difference(started).inMilliseconds,
      },
    );
    return Reply(built.result);
  }

  /// Согласованы ли на этом соединении действия над сессией по id: клиент
  /// объявил `sessionActions` (`version: 1`) **и** у агента есть
  /// `sessionPersistence` (design.md change `add-session-management-actions`,
  /// D3, D17). Читается в момент запроса, а не при `initialize`.
  bool get _sessionActionsAgreed {
    final client = _client;
    return client != null &&
        _server._persistent &&
        sessionActionsConsent(client);
  }

  /// Запросы клиента `_codelab/session/rename`, `_codelab/session/archive` и
  /// `_codelab/session/delete` (change `add-session-management-actions`, D1,
  /// D2, D5, D14, D16; `15-Extensibility.md`, «Custom Requests»).
  ///
  /// Почему по id без загрузки: действия идут из сайдбара над любой сессией,
  /// в том числе не загруженной (D14), поэтому мост сессии не нужен — рантайм
  /// пишет в журнал или стирает его сам (`AgentRuntime.renameSession`,
  /// `archiveSession`, `deleteSession`). Без корней достаточно абсолютности
  /// `cwd` (D5, Q6). При заданных корнях проверяем также папку запроса и
  /// исходную папку журнала, даже у живой сессии (add-agent-remote-exec, D2).
  ///
  /// Коды (D5 «Коды ошибок»): не согласовано — `-32601`; параметры неверного
  /// типа, не ULID, не абсолютный `cwd`, пустой `title` — `-32602`; нет сессии
  /// у `rename`/`archive` — `-32002`; занятая сессия при `delete` — `-32602`
  /// с `data.codelab.reason: "sessionBusy"`; отказ хранилища — `-32603`
  /// (общий обработчик маршрутизатора, без текста исключения). Успех всех трёх
  /// методов — пустой результат (D16); `delete` неизвестной сессии тоже успех.
  Future<Reply> _sessionAction(acp.JsonRpcRequest request) async {
    // Без согласия метод для клиента не существует (D3).
    if (!_sessionActionsAgreed) {
      throw AcpRequestError.methodNotFound(
        'Method not found: ${request.method}',
      );
    }
    final method = request.method;
    final params = request.params is Map
        ? request.params! as Map<Object?, Object?>
        : const <Object?, Object?>{};
    String text(String key) => switch (params[key]) {
      final String value => value,
      _ => throw AcpRequestError.invalidParams('$key must be a string'),
    };
    final sessionId = text('sessionId');
    final hostCwd = text('cwd');
    if (!isSessionIdFormat(sessionId)) {
      throw const AcpRequestError.invalidParams('sessionId must be a ULID');
    }
    final restricted = _server._roots != null;
    final cwd = restricted
        ? (await _checkCwd(
            hostCwd,
            method: method,
            requestId: request.id,
            sessionId: sessionId,
            hidePath: true,
          )).core
        : _translateCwd(hostCwd, method: method, requestId: request.id);
    late String headerCwd;
    Future<bool> admit(String path) {
      headerCwd = path;
      return _admitJournalCwd(path);
    }

    final admitJournalCwd = restricted ? admit : null;
    final id = SessionId(sessionId);
    final runtime = _server._runtime;
    try {
      switch (method) {
        case sessionRenameMethod:
          await runtime.renameSession(
            cwd,
            id,
            text('title'),
            admitJournalCwd: admitJournalCwd,
          );
        case sessionArchiveMethod:
          final archived = params['archived'];
          if (archived is! bool) {
            throw const AcpRequestError.invalidParams(
              'archived must be a boolean',
            );
          }
          await runtime.archiveSession(
            cwd,
            id,
            archived,
            admitJournalCwd: admitJournalCwd,
          );
        default:
          await runtime.deleteSession(
            cwd,
            id,
            admitJournalCwd: admitJournalCwd,
          );
          // Рантайм уже закрыл сессию и стёр журнал: мост снимается с
          // реестра сервера, иначе следующий `session/load` переподключился
          // бы к удалённой сессии, а не получил `-32002`. Занятая сессия
          // (`SessionBusy`) сюда не доходит, её мост остаётся.
          await _server._sessions.remove(sessionId)?.release();
      }
    } on SessionCwdNotAdmitted {
      throw _outsideRoots(headerCwd, sessionId: sessionId, journal: true);
    } on SessionNotFound {
      throw AcpRequestError.notFound('Session not found');
    } on SessionBusy {
      throw const AcpRequestError.invalidParams(
        'the session is busy: cancel the turn first',
        data: {
          'codelab': {'reason': 'sessionBusy'},
        },
      );
    } on SessionActionException catch (error) {
      throw AcpRequestError.invalidParams(switch (error) {
        InvalidSessionId() => 'sessionId must be a ULID',
        InvalidSessionCwd() => 'cwd must be an absolute path',
        EmptySessionTitle() => 'title must not be empty',
        SessionBusy() => 'the session is busy',
      });
    }
    return const Reply(<String, Object?>{});
  }

  /// Запрос клиента `_codelab/background/kill` `{sessionId, jobId}` (change
  /// `stream-background-job-output`, D13, D14; `15-Extensibility.md`,
  /// «Custom Requests»): остановка фоновой задачи пользователем.
  ///
  /// Почему без разрешений: действие пользователя сужает, а не расширяет
  /// работу агента; допустимо во время хода и вне его. Работает для задач
  /// обеих моделей — `kind: local` (дерево процессов) и `kind: terminal`
  /// (`terminal/kill` и один `terminal/release`): путь один,
  /// `JobKillReason.user`. Ответ `{"state": "<wire>"}` — после остановки, не
  /// дольше `killTimeout` ядра; уже завершённая задача даёт своё состояние.
  ///
  /// Коды: расширение не согласовано — `-32601`; `sessionId` или `jobId` не
  /// строка — `-32602`; сессия неизвестна или привязана к другому соединению —
  /// `-32002`; `jobId` не из задач сессии — `-32602` с
  /// `data.codelab.reason: "unknownJob"`. Лог `acp.background.kill` — без
  /// текста вывода, команды и `cwd`.
  Future<Reply> _backgroundKill(Object? params) async {
    final client = _client;
    if (client == null || !backgroundConsent(client)) {
      _logKillRejected('not_negotiated');
      throw AcpRequestError.methodNotFound(
        'Method not found: $backgroundKillMethod',
      );
    }
    final map = params is Map ? params : const <Object?, Object?>{};
    final sessionId = map['sessionId'];
    final jobId = map['jobId'];
    if (sessionId is! String) {
      throw const AcpRequestError.invalidParams('sessionId must be a string');
    }
    if (jobId is! String) {
      throw const AcpRequestError.invalidParams('jobId must be a string');
    }
    final bridge = _server._sessions[sessionId];
    // Чужая сессия: остановить задачу может только соединение, к которому
    // сессия привязана; её существование другому соединению не раскрывается.
    if (bridge == null || !identical(bridge.owner, this) || bridge.detached) {
      _logKillRejected('session_not_found', sessionId: sessionId, jobId: jobId);
      throw AcpRequestError.notFound('Session not found: $sessionId');
    }
    final JobSnapshot job;
    try {
      job = await bridge.stopBackgroundJob(jobId);
    } on AcpRequestError {
      // Единственный отказ моста — `unknownJob`; другие ошибки остановки
      // уходят в общий роутер (`acp.handler.failed`).
      _logKillRejected('unknown_job', sessionId: sessionId, jobId: jobId);
      rethrow;
    }
    _logger.log(
      LogLevel.info,
      'acp.background.kill',
      fields: {
        'session_id': sessionId,
        'job_id': jobId,
        'state': job.state.wire,
      },
    );
    // Ответ уходит раньше `exit` задачи (agent-acp-server «Остановка»):
    // удержание снимает `after` роутера, когда ответ уже в очереди (так же,
    // как догон `session/load`).
    return Reply({
      'state': job.state.wire,
    }, after: bridge.releaseBackgroundExit);
  }

  /// Отказ `_codelab/background/kill`: `acp.background.kill_rejected` с
  /// `reason` (`not_negotiated`, `session_not_found`, `unknown_job`) и
  /// корреляторами; текст вывода, команда и `cwd` не пишутся (`AGENTS.md` §16).
  void _logKillRejected(String reason, {String? sessionId, String? jobId}) {
    _logger.log(
      LogLevel.warning,
      'acp.background.kill_rejected',
      fields: {'reason': reason, 'session_id': ?sessionId, 'job_id': ?jobId},
    );
  }

  Future<Reply> _cancelRequest(Object? params) async {
    _cancel(params);
    return const Reply(null);
  }

  /// `session/cancel` (§13.7): без хода — только лог, ничего не уходит.
  void _cancel(Object? params) {
    final cancel = acp.acpSessionCancel.decodeParams(params);
    final bridge = _server._sessions[cancel.sessionId.value];
    if (bridge != null && !_owns(bridge, acp.sessionCancelMethod)) {
      return;
    }
    if (bridge == null || !bridge.cancel()) {
      _logger.log(
        LogLevel.info,
        'acp.cancel.no_turn',
        fields: {'session_id': cancel.sessionId.value},
      );
      return;
    }
    _logger.log(
      LogLevel.info,
      'acp.cancel',
      fields: {'session_id': cancel.sessionId.value},
    );
  }

  /// Проверяем владельца до первого await обработчика (D4). Если во время
  /// операции сессия перейдёт к другому соединению, уже принятый запрос
  /// завершится с ответом прежнему владельцу.
  SessionBridge _bridge(acp.SessionId id, String method) {
    final bridge = _server._sessions[id.value];
    if (bridge == null) {
      throw AcpRequestError.notFound('Session not found: ${id.value}');
    }
    if (!_owns(bridge, method)) {
      throw AcpRequestError.notFound(
        'Session not found: ${id.value}',
        data: const {
          'codelab': {'reason': 'sessionNotOwned'},
        },
      );
    }
    return bridge;
  }

  /// У отмены и запросов общий журнал отказов, но разные ответы на проводе.
  bool _owns(SessionBridge bridge, String method) {
    if (identical(bridge.owner, this) && !bridge.detached) {
      return true;
    }
    _logger.log(
      LogLevel.warning,
      'acp.session.not_owned',
      fields: {
        'session_id': bridge.session.id.value,
        'method': capMethodForLog(method),
      },
    );
    return false;
  }

  /// Переводит `cwd` запроса в путь ядра по `AcpServerConfig.hostPaths` до
  /// любого IO (design.md change `unify-host-paths`, D6).
  ///
  /// Почему здесь, а не в ядре: только сервер знает, что строка пришла от
  /// клиента и в каком стиле её читать (D7). Отказ — `-32602` с текстом D6 и
  /// событие `acp.cwd.rejected` (`method`, `request_id`, `reason`). Путь в лог
  /// не пишется: это непроверенная строка клиента (D10).
  String _translateCwd(
    String cwd, {
    required String method,
    required acp.JsonRpcId requestId,
  }) {
    switch (_server.config.hostPaths.toCore(cwd)) {
      case Ok(:final value):
        return value;
      case Err(:final error):
        _logCwdRejected(method, requestId, error.reason.name);
        // Текст причины — общая функция ядра (D6 «Тексты причин отказа»);
        // префикс зависит от класса отказа и принадлежит вызывающему.
        throw AcpRequestError.invalidParams(switch (error.reason) {
          HostPathRejection.unc ||
          HostPathRejection.device ||
          HostPathRejection.invalidSegment =>
            'cwd is not supported: ${hostPathRejectionText(error.reason)}',
          _ => 'cwd must be an absolute path',
        });
    }
  }

  void _logCwdRejected(String method, acp.JsonRpcId requestId, String reason) =>
      _logger.log(
        LogLevel.info,
        'acp.cwd.rejected',
        fields: {
          'method': method,
          'request_id': requestId.toJsonValue(),
          'reason': reason,
        },
      );

  /// Проверка без IO, общая для запроса, журнала и страницы списка (D2).
  /// Нормализуем только для сравнения: реальная ФС должна раскрывать
  /// исходный путь, включая возможную ссылку перед `..`.
  bool _insideRoots(String cwd, {bool resolved = false}) {
    final roots = _server._roots;
    if (roots == null) return true;
    if (!cwd.startsWith('/')) return false;
    final path = normalizePath('/', cwd)!;
    return roots.any(
      (root) =>
          isInside(root.resolved, path) ||
          (!resolved && isInside(root.path, path)),
    );
  }

  /// Заголовок может ссылаться на уже удалённую папку. Только подтверждённое
  /// отсутствие позволяет ограничиться лексической проверкой (D2).
  Future<bool> _admitJournalCwd(String cwd) async {
    if (!_insideRoots(cwd)) return false;
    final env = _server.config.localEnv!(cwd);
    if (env is! PathResolver) return false;
    return switch (await (env as PathResolver).realpath(cwd)) {
      Ok(:final value) => _insideRoots(value, resolved: true),
      Err(:final error) => error.code == FileErrorCode.notFound,
    };
  }

  AcpRequestError _outsideRoots(
    String cwd, {
    String? sessionId,
    bool journal = false,
  }) {
    _logger.log(
      LogLevel.warning,
      'acp.session.cwd_rejected',
      fields: {
        'cwd': _capRunes(cwd, 256),
        'session_id': ?sessionId,
        'reason': journal
            ? 'journal_outside_workspace_roots'
            : 'outside_workspace_roots',
      },
    );
    return const AcpRequestError.invalidParams(
      'cwd is outside the workspace roots of the agent',
      data: {
        'codelab': {'reason': 'cwdOutsideWorkspaceRoots'},
      },
    );
  }

  /// Переводит `cwd` в путь ядра; при локальном листинге или `localEnv`
  /// проверяет, что это существующий каталог. Возвращает путь ядра и букву
  /// диска запроса (D14).
  ///
  /// Без листинга проверить каталог нечем: в ACP нет stat каталога
  /// (design.md, D5). `realpath` существующего каталога не удался — отказ
  /// `cannot resolve real path`, а не открытие сессии с лексическим корнем:
  /// иначе junction на UNC прошёл бы как путь внутри корня (D6, «Ошибка
  /// `realpath`»).
  ///
  /// Отказ по `realpath` — когда `stat` даёт `directory` или `link`: junction
  /// или symlink на UNC `stat` показывает ссылкой, а раскрыть её нельзя, и
  /// ответ «cwd does not exist» скрыл бы настоящую причину (D6). Файл и ошибка
  /// `stat` оставляют прежнее `cwd does not exist`.
  Future<({String core, String? driveLetter})> _checkCwd(
    String hostCwd, {
    required String method,
    required acp.JsonRpcId requestId,
    String? sessionId,
    bool hidePath = false,
  }) async {
    final cwd = _translateCwd(hostCwd, method: method, requestId: requestId);
    if (!_insideRoots(cwd)) {
      throw _outsideRoots(cwd, sessionId: sessionId);
    }
    final result = (
      core: cwd,
      driveLetter: SessionPaths.letterOf(_server.config.hostPaths, hostCwd),
    );
    // Env от хоста (`localEnv`) приоритетнее `localListing`: в базовой
    // спецификации несуществующий каталог при локальном листинге — -32602.
    final listing = _server.config.localEnv ?? _server.config.localListing;
    if (listing == null) {
      return result;
    }
    final missing = hidePath
        ? 'cwd does not exist'
        : 'cwd does not exist: $hostCwd';
    final env = listing(cwd);
    if (_server._roots != null && env is! PathResolver) {
      throw AcpRequestError.invalidParams(missing);
    }
    // Рабочая папка может быть ссылкой на каталог (/tmp на macOS): stat —
    // по разрешённому пути.
    var target = cwd;
    if (env case final PathResolver resolver) {
      switch (await resolver.realpath(cwd)) {
        case Ok(:final value):
          target = value;
        case Err():
          if (_server._roots != null) {
            throw AcpRequestError.invalidParams(missing);
          }
          final stat = await env.stat(cwd);
          if (stat case Ok(
            value: FileStat(type: FileType.directory || FileType.link),
          )) {
            _logCwdRejected(method, requestId, 'realpath');
            throw const AcpRequestError.invalidParams(
              'cwd is not supported: cannot resolve real path',
            );
          }
      }
    }
    final stat = await env.stat(target);
    if (stat case Ok(value: FileStat(type: FileType.directory))) {
      if (!_insideRoots(target, resolved: true)) {
        throw _outsideRoots(cwd, sessionId: sessionId);
      }
      return result;
    }
    throw AcpRequestError.invalidParams(missing);
  }

  void _update(acp.SessionId sessionId, acp.SessionUpdate update) =>
      _notify(acp.SessionNotification(sessionId: sessionId, update: update));

  /// Очередь уведомлений соединения: мосты его сессий ставят сюда кадры
  /// в порядке событий ядра (D6).
  void _notify(acp.SessionNotification notification) {
    unawaited(
      _outbound.enqueue(
        acp.encodeAcpNotification(
          method: acp.sessionUpdateMethod,
          params: notification,
        ),
      ),
    );
  }

  /// Кадр вне `session/update` (`_codelab/session/usage`) — в ту же очередь,
  /// чтобы порядок с `session/update` держала она (D18 Т5, R7).
  void _notifyFrame(acp.JsonRpcMessage frame) {
    unawaited(_outbound.enqueue(frame));
  }
}

/// Пропущенный MCP-сервер до записи в лог: `session_id` на `session/new`
/// появляется только после `createSession`.
final class _McpSkip {
  const _McpSkip(this.server, this.transport, this.reason);

  final String server;
  final String transport;
  final String reason;
}

/// Имя метода в журнале отказов ограничено 64 рунами (D4).
String capMethodForLog(String method) => _capRunes(method);

String _capRunes(String value, [int max = 64]) {
  final runes = value.runes;
  return runes.length <= max ? value : String.fromCharCodes(runes.take(max));
}
