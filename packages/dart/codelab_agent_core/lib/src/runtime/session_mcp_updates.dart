import 'dart:async';

import '../config/core_config.dart';
import '../loop/turn_ids.dart';
import '../mcp/mcp_connector.dart';
import '../mcp/mcp_server_config.dart';
import '../mcp/mcp_status_port.dart';
import '../util/logger.dart';
import 'session_mcp_servers.dart';

/// Смены набора MCP-серверов открытой сессии: очередь, поколения и отсрочка
/// до конца хода (design.md change `add-agent-mcp-client`, D11; change
/// `add-config-writer-and-reload`, D10, D11).
///
/// Почему: набор меняют клиент (`setMcpServers`), перезагрузка конфига и
/// человек (`/mcp`, порт состояния), а модель не должна видеть смену посреди
/// хода. Одна очередь даёт порядок, номер поколения — «последний побеждает».
///
/// Для чего: решает, *когда* менять набор; *что* подключить, решает
/// [SessionMcpServers]. Про агента знает только через функции.
///
/// Как использовать: создаёт сессия. Перед ходом она ждёт [work], на границе
/// шага зовёт [takeUpdate], после `TurnEnded` — [startPending]; при закрытии —
/// [dropPending], затем ждёт [work] и закрывает серверы.
final class SessionMcpUpdates {
  /// [onToolsChanged] приводит инструменты и промпт агента к реестру сессии;
  /// зовётся только вне хода. [settingsOf] читается в момент смены.
  SessionMcpUpdates({
    required SessionId sessionId,
    required SessionMcpServers servers,
    required List<McpServerConfig> clientServers,
    required CoreConfig Function() settingsOf,
    required bool Function() isTurnRunning,
    required bool Function() isClosed,
    required void Function() onToolsChanged,
    required Logger logger,
  }) : _sessionId = sessionId,
       _servers = servers,
       _clientServers = List.unmodifiable(clientServers),
       _settingsOf = settingsOf,
       _isTurnRunning = isTurnRunning,
       _isClosed = isClosed,
       _onToolsChanged = onToolsChanged,
       _logger = logger;

  final SessionId _sessionId;
  final SessionMcpServers _servers;
  final CoreConfig Function() _settingsOf;
  final bool Function() _isTurnRunning;
  final bool Function() _isClosed;
  final void Function() _onToolsChanged;
  final Logger _logger;

  /// Серверы клиента (`session/new`, `session/load`, `setMcpServers`): при
  /// перезагрузке конфига к ним добавляются новые серверы конфига (D10).
  /// Берётся последний присланный список, а не тот, с которым сессия
  /// создана.
  List<McpServerConfig> _clientServers;

  Future<void>? _work;

  /// Набор, присланный во время хода: применяется после `TurnEnded`; поздний
  /// вызов заменяет ранний.
  List<McpServerConfig>? _pending;

  /// Номер последней запрошенной смены: устаревший набор, стоявший в очереди,
  /// не применяется после нового (последний вызов побеждает).
  var _generation = 0;

  /// Ручное действие над сервером закончилось во время хода модели: реестр
  /// и схемы инструментов обновит граница шага (D6, D11).
  var _refreshPending = false;

  /// Хвост очереди смен; `null` — смен нет. Ход и закрытие сессии ждут его,
  /// чтобы набор не менялся посреди хода (D11).
  Future<void>? get work => _work;

  /// Порт состояния MCP для хоста (D12, Q18): один на сессию; `reconnect` идёт
  /// через очередь смен.
  late final McpStatusPort status = _StatusPort(
    _servers,
    (name) => runAction(
      (tools) => tools.reconnect(name),
      server: name,
      action: 'reconnect',
      cancelled: () => false,
    ),
  );

  /// Новый список серверов клиента (`AgentSession.setMcpServers`). Вне хода
  /// смена завершена к возврату, во время хода отложена до [startPending].
  Future<void> setServers(List<McpServerConfig> servers) async {
    final next = List<McpServerConfig>.unmodifiable(servers);
    _clientServers = next;
    _generation++;
    if (_isTurnRunning()) {
      _pending = next;
      return;
    }
    await _enqueue(next, _generation);
  }

  /// Шаг 7а перезагрузки конфига (D10): желаемый список — серверы нового
  /// снимка, затем серверы клиента на момент применения — идёт через ту же
  /// очередь и счётчик поколений, что [setServers]: последний побеждает.
  /// Без хода замена завершена к возврату; во время хода (промпт, ушедший в
  /// цикл) она откладывается до `TurnEnded`.
  Future<void> applyConfig() async {
    if (_isClosed()) {
      return;
    }
    _generation++;
    if (_isTurnRunning()) {
      _pending = _clientServers;
      return;
    }
    await _enqueue(_clientServers, _generation);
  }

  /// Запускает смену, присланную во время хода: сессия зовёт после `TurnEnded`.
  void startPending() {
    final pending = _pending;
    _pending = null;
    if (pending != null && !_isClosed()) {
      unawaited(_enqueue(pending, _generation));
    }
  }

  /// Забывает отложенную смену: сессия закрывается.
  void dropPending() => _pending = null;

  /// Забирает накопленные изменения набора в реестр сессии; `true` — набор
  /// изменился, и сессия обновляет агента. Зовётся на границе шага и перед
  /// ходом (D6).
  bool takeUpdate() {
    final changed = _servers.takeUpdate();
    if (!_refreshPending) {
      return changed;
    }
    _refreshPending = false;
    _servers.refresh();
    return true;
  }

  /// Смены идут по одной в порядке вызовов; [_work] — их хвост.
  Future<void> _enqueue(List<McpServerConfig> servers, int generation) =>
      _enqueueJob(() => _apply(servers, generation));

  /// Ставит задание в общую очередь замен: ручное действие `/mcp` не
  /// обгоняет идущую замену и не подключает сервер, который она удаляет
  /// (D10, D11).
  Future<void> _enqueueJob(Future<void> Function() job) {
    final previous = _work ?? Future<void>.value();
    late final Future<void> work;
    work = previous.then((_) => job()).whenComplete(() {
      if (identical(_work, work)) {
        _work = null;
      }
    });
    _work = work;
    return work;
  }

  /// Ручное действие над сервером (`reconnect`, `setEnabled`) через очередь
  /// замен; после него реестр инструментов и промпт приводятся к набору
  /// коннектора. Не бросает: сбой — запись в лог (как у замены).
  ///
  /// [cancelled] — команда отменена, пока задание стояло в очереди: оно не
  /// выполняется. Во время хода модели набор не меняется (D6, D11): реестр и
  /// агент обновит граница шага через [takeUpdate].
  Future<void> runAction(
    Future<void> Function(McpSessionTools tools) run, {
    required String server,
    required String action,
    required bool Function() cancelled,
  }) => _enqueueJob(() async {
    final tools = _servers.tools;
    if (_isClosed() || tools == null || cancelled()) {
      return;
    }
    try {
      await run(tools);
      if (_isTurnRunning()) {
        _refreshPending = true;
        return;
      }
      _servers.refresh();
      _onToolsChanged();
    } on Object catch (error, stack) {
      _logger.log(
        LogLevel.warning,
        'mcp.server.failed',
        fields: {
          'session_id': _sessionId.value,
          'server': server,
          'transport': tools.servers
              .where((s) => s.name == server)
              .map((s) => s.transport)
              .firstOrNull,
          'action': action,
          'reason': 'MCP action failed: ${error.runtimeType}',
        },
        error: error.runtimeType,
        stack: stack,
      );
    }
  });

  /// Не бросает: сбой смены — запись в лог, а прежний набор остаётся
  /// (`session/load` не должен падать из-за сервера MCP, §13.4, шаг 4).
  Future<void> _apply(List<McpServerConfig> servers, int generation) async {
    if (_isClosed() || generation != _generation) {
      return;
    }
    try {
      // Снимок на момент применения, а не на момент создания сессии: после
      // перезагрузки конфига серверы конфига берутся из нового снимка (D10).
      await _servers.replace(settings: _settingsOf(), servers: servers);
      _onToolsChanged();
    } on Object catch (error, stack) {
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
}

/// Порт состояния MCP сессии: `servers` — живое состояние коннектора,
/// `changes` — поток [SessionMcpServers], `reconnect` — действие через очередь
/// замен.
final class _StatusPort implements McpStatusPort {
  _StatusPort(this._state, this._reconnect);

  final SessionMcpServers _state;
  final Future<void> Function(String name) _reconnect;

  @override
  List<McpServerSummary> get servers =>
      List.unmodifiable(_state.tools?.servers ?? const <McpServerSummary>[]);

  @override
  Stream<List<McpServerSummary>> get changes => _state.statusChanges;

  @override
  Future<void> reconnect(String name) => _reconnect(name);
}
