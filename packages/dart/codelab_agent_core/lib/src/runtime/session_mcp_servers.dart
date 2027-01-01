import 'dart:async';

import '../cancel/cancel_token.dart';
import '../config/core_config.dart';
import '../host/host_profile.dart';
import '../loop/turn_ids.dart';
import '../mcp/mcp_connector.dart';
import '../mcp/mcp_server_config.dart';
import '../mcp/mcp_tool_name.dart';
import '../secrets/secret_resolver.dart';
import '../tools/agent_tool.dart';
import '../tools/registry.dart';
import '../util/logger.dart';
import 'mcp_server_secrets.dart';

/// MCP-серверы одной корневой сессии: какие подключены и какие их инструменты
/// стоят в реестре сессии (design.md change `add-agent-mcp-client`, D6, D11).
///
/// Почему отдельный класс: слияние серверов, подключение и сверка реестра с
/// коннектором не зависят от ходов и журнала, а внутри рантайма каждый их шаг
/// получал id, реестр и журнал сессии параметрами.
///
/// Для чего: единственный, кто меняет MCP-инструменты в реестре сессии и
/// закрывает серверы. Когда менять набор (очередь, граница шага), решает
/// `SessionMcpUpdates`.
///
/// Как использовать: `RootSessionBuilder.build` создаёт объект до агента и
/// зовёт [connect]; дальше им пользуется сессия. [cancelConnections] прерывает
/// идущее подключение, [close] закрывает серверы. Сбой коннектора не бросается,
/// а пишется `mcp.server.failed`: сессия работает без серверов.
final class SessionMcpServers {
  /// [baseNames] — имена базового реестра: инструмент MCP с таким именем не
  /// регистрируется. [connector] — `null`, если хост не дал MCP-клиента.
  SessionMcpServers({
    required SessionId sessionId,
    required String cwd,
    required ToolRegistry registry,
    required Set<String> baseNames,
    required HostProfile profile,
    required McpConnector? connector,
    required SecretResolver? secrets,
    required Logger logger,
    required CancelTokenSource cancel,
  }) : _sessionId = sessionId,
       _cwd = cwd,
       _registry = registry,
       _baseNames = baseNames,
       _profile = profile,
       _connector = connector,
       _secrets = secrets,
       _logger = logger,
       _cancel = cancel;

  final SessionId _sessionId;
  final String _cwd;
  final ToolRegistry _registry;
  final Set<String> _baseNames;
  final HostProfile _profile;
  final McpConnector? _connector;
  final SecretResolver? _secrets;
  final Logger _logger;

  /// Отмена подключений серверов этой сессии (первого и замен): `close()`
  /// сессии отменяет её до ожидания идущей замены.
  final CancelTokenSource _cancel;

  McpSessionTools? _tools;
  var _summaries = const <McpServerSummary>[];
  var _names = <String>[];

  /// Токен подключений; фазы загрузки до MCP используют его же.
  CancelToken get cancelToken => _cancel.token;

  /// Набор коннектора; `null` — ни один сервер ещё не подключали.
  McpSessionTools? get tools => _tools;

  /// Сводки всех серверов, в том числе упавших и выключенных, на момент
  /// последней сверки реестра: секция `mcp` промпта.
  List<McpServerSummary> get summaries => _summaries;

  /// Поток состояний серверов для `McpStatusPort` (D12, Q18): один
  /// контроллер на сессию. Он переживает смену `McpSessionTools` (первый
  /// сервер после перезагрузки конфига создаёт его позже) и закрывается
  /// только с сессией. `sync`: событие коннектора доходит до подписчика
  /// порта в том же вызове, как у самого коннектора.
  final _status = StreamController<List<McpServerSummary>>.broadcast(
    sync: true,
  );
  StreamSubscription<List<McpServerSummary>>? _statusSubscription;
  var _statusClosed = false;

  /// Полные списки серверов после каждой смены состояния; без повтора
  /// последнего значения.
  Stream<List<McpServerSummary>> get statusChanges => _status.stream;

  /// Подключает серверы до возврата сессии (D6): слияние конфигурации и
  /// клиента, фильтр по capability `mcp`, подключение коннектором,
  /// регистрация инструментов в реестре сессии.
  Future<void> connect({
    required CoreConfig settings,
    required List<McpServerConfig> servers,
  }) async {
    final accepted = _plan(settings, servers);
    if (accepted.isEmpty) {
      return;
    }
    await _connect(accepted);
  }

  /// `AgentSession.setMcpServers` (D11): тот же список, что при создании
  /// сессии, но из новых серверов клиента. Коннектору отдаётся полный
  /// желаемый список — серверы конфига и клиента в порядке регистрации, —
  /// поэтому серверы конфига остаются нетронутыми, а вытесненный клиентом
  /// сервер конфига закрывается и возвращается, когда клиент перестаёт его
  /// присылать. Реестр сессии обновляется по итогу, даже если коннектор
  /// сломался на полпути: правдой остаётся то, что он сейчас держит.
  Future<void> replace({
    required CoreConfig settings,
    required List<McpServerConfig> servers,
  }) async {
    final accepted = _plan(settings, servers, logConfigSkips: false);
    final current = _tools;
    if (current == null) {
      // Сессия начиналась без серверов: подключаем как при создании.
      if (accepted.isNotEmpty) {
        await _connect(accepted);
      }
      return;
    }
    try {
      await current.replaceServers(accepted);
    } on Object catch (error, stack) {
      _logConnectorFailure(accepted, error, stack);
    }
    refresh();
  }

  /// Приводит реестр сессии к тому, что держит коннектор: после
  /// `replaceServers` (D11) и ручных действий.
  void refresh() {
    if (_tools case final connected?) {
      _register(connected.tools, connected.servers);
    }
  }

  /// Ожидающее `tools/list_changed`; `true` — набор сессии изменился.
  bool takeUpdate() {
    final update = _tools?.takeUpdate();
    if (update == null) {
      return false;
    }
    _register(update.tools, update.servers);
    return true;
  }

  /// Прерывает идущее подключение и замену; серверы закрывает [close].
  void cancelConnections(Object reason) => _cancel.cancel(reason);

  /// Закрывает поток состояний и серверы. Открытая сессия зовёт его после
  /// простоя хода и конца идущей смены, рантайм — если сессия не выдана
  /// (отмена во время подключения, сбой открытия); сбой коннектора выходит наружу — его пишет в лог
  /// владелец сессии.
  Future<void> close() async {
    // Поток порта закрывается первым: события закрывающегося коннектора и
    // поздние события после `close()` до хоста не доходят (D21).
    _statusClosed = true;
    await _statusSubscription?.cancel();
    _statusSubscription = null;
    await _status.close();
    await _tools?.close();
  }

  /// Слияние и фильтр списка серверов (D6) — общая часть первого подключения
  /// и `AgentSession.setMcpServers`, поэтому правила у них одни. Возвращает
  /// принятые серверы в порядке регистрации: серверы конфига, затем серверы
  /// клиента; отброшенные пишутся `mcp.server.skipped`.
  List<McpServerConfig> _plan(
    CoreConfig settings,
    List<McpServerConfig> servers, {
    bool logConfigSkips = true,
  }) {
    if (settings.mcpServers.isEmpty && servers.isEmpty) {
      return const [];
    }
    // Повторная смена набора не переписывает в лог пропуски серверов
    // конфига: они уже записаны при создании сессии.
    final configServers = Set<McpServerConfig>.identity()
      ..addAll(settings.mcpServers);
    void skipped(McpServerConfig server, String reason) {
      if (!logConfigSkips && configServers.contains(server)) {
        return;
      }
      _logger.log(
        LogLevel.info,
        'mcp.server.skipped',
        fields: {
          'session_id': _sessionId.value,
          'server': server.name,
          'transport': server.transport,
          'reason': reason,
        },
      );
    }

    // Серверы клиента заменяют серверы конфига с тем же именем; дубликаты и
    // пустые имена внутри источника пропускаются (§13.4, шаг 2).
    final clientNames = {for (final s in servers) s.name};
    final merged = <McpServerConfig>[];
    for (final (source, list) in [
      (McpServerOrigin.config, settings.mcpServers),
      (McpServerOrigin.session, servers),
    ]) {
      final seen = <String>{};
      for (final server in list) {
        if (server.name.isEmpty) {
          skipped(server, 'empty server name');
        } else if (!seen.add(server.name)) {
          skipped(server, 'duplicate server name in the same source');
        } else if (source == McpServerOrigin.config &&
            clientNames.contains(server.name)) {
          skipped(
            server,
            'replaced by a server of the client with the same name',
          );
        } else {
          merged.add(server);
        }
      }
    }

    final capability = _profile.states[HostCapability.mcp];
    final accepted = <McpServerConfig>[];
    for (final server in merged) {
      switch (capability) {
        case CapabilityOff(:final reason):
          skipped(server, reason);
        case CapabilityTransport(:final transports, :final reason)
            when !transports.contains(server.transport):
          skipped(
            server,
            'transport ${server.transport} is off in profile '
            '${_profile.name}: $reason',
          );
        case _ when _connector == null:
          skipped(server, 'сервис MCP не передан');
        case _:
          accepted.add(server);
      }
    }
    return accepted;
  }

  /// Подключает принятые серверы; сбой коннектора целиком не роняет сессию.
  Future<void> _connect(List<McpServerConfig> accepted) async {
    final connector = _connector;
    if (connector == null) {
      return;
    }
    try {
      final connected = await connector.connect(
        McpConnectRequest(
          sessionId: _sessionId,
          cwd: _cwd,
          servers: accepted,
          reservedNames: _baseNames,
          logger: _logger,
          cancel: _cancel.token,
          expandSecrets: mcpSecretExpander(_secrets),
        ),
      );
      _tools = connected;
      _watch(connected);
      _register(connected.tools, connected.servers);
    } on Object catch (error, stack) {
      _logConnectorFailure(accepted, error, stack);
    }
  }

  /// Подписка на `changes` нового `McpSessionTools` (Q18): сразу шлёт текущий
  /// список — подписчик порта, взятого до появления сервера, узнаёт о нём без
  /// нового `mcpStatus`. Вызывается из [_connect], то есть один раз за сессию:
  /// `McpSessionTools` создаётся при первом подключении и не заменяется, а
  /// дальнейшие перезагрузки идут через его `replaceServers`. Отмена прежней
  /// подписки — защита на случай, если рантайм когда-нибудь начнёт заменять
  /// `McpSessionTools`; сегодня она ничего не отменяет.
  void _watch(McpSessionTools connected) {
    unawaited(_statusSubscription?.cancel());
    _statusSubscription = null;
    if (_statusClosed) {
      return;
    }
    _statusSubscription = connected.changes.listen((list) {
      if (!_statusClosed) {
        _status.add(List.unmodifiable(list));
      }
    });
    _status.add(List.unmodifiable(connected.servers));
  }

  /// Приводит реестр сессии и [summaries] к набору [next].
  void _register(List<AgentTool> next, List<McpServerSummary> nextSummaries) {
    for (final name in _names) {
      _registry.unregister(name);
    }
    final accepted = <AgentTool>[];
    for (final tool in next) {
      // Защита в глубину: коннектор уже проверил коллизии, но порт открыт
      // для других реализаций (HOST-5, TOOL-10).
      final reason = !isMcpToolName(tool.name)
          ? 'name has no mcp__ prefix'
          : _baseNames.contains(tool.name) ||
                _registry.lookup(tool.name) != null
          ? 'name collides with a built-in tool'
          : null;
      if (reason != null) {
        _logger.log(
          LogLevel.warning,
          'mcp.tool.invalid',
          fields: {
            'session_id': _sessionId.value,
            'tool': tool.name,
            'reason': reason,
          },
        );
        continue;
      }
      _registry.register(tool);
      accepted.add(tool);
    }
    _names = [for (final tool in accepted) tool.name];
    _summaries = List.unmodifiable(nextSummaries);
  }

  void _logConnectorFailure(
    List<McpServerConfig> servers,
    Object error,
    StackTrace stack,
  ) {
    // Сбой коннектора не должен ронять `session/new` (§13.4, шаг 4).
    _logger.log(
      LogLevel.warning,
      'mcp.server.failed',
      fields: {
        'session_id': _sessionId.value,
        'server': servers.map((s) => s.name).join(','),
        'transport': servers.map((s) => s.transport).toSet().join(','),
        'reason': 'MCP connector failed: ${error.runtimeType}',
      },
      error: error.runtimeType,
      stack: stack,
    );
  }
}
