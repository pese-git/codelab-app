import 'dart:async';

import '../agents/agent_definition.dart';
import '../cancel/cancel_token.dart';
import '../commands/builtin_commands.dart';
import '../commands/command_template.dart';
import '../commands/slash_command.dart';
import '../config/config_load_result.dart';
import '../config/core_config.dart';
import '../env/execution_env.dart';
import '../llm/messages.dart';
import '../llm/model_catalog.dart';
import '../llm/model_ref.dart';
import '../llm/stream_function.dart';
import '../loop/agent.dart';
import '../loop/agent_events.dart';
import '../mcp/mcp_server_config.dart';
import '../permissions/modes.dart';
import '../permissions/policy.dart';
import '../skills/skill_commands.dart';
import '../skills/skill_catalog.dart';
import '../skills/skills_config.dart' show SkillsConfig;
import '../subagents/subagent_manager.dart';
import '../session/projections.dart';
import '../session/records.dart';
import '../session/replay_tree.dart';
import '../session/session_store.dart';
import '../session/session_writer.dart';
import '../session/summary.dart';
import '../session/tree.dart';
import '../tools/agent_tool.dart';
import '../jobs/job_manager.dart';
import '../jobs/job_recovery.dart';
import '../jobs/session_background_jobs.dart';
import '../tools/registry.dart';
import '../tools/tasks/task_list.dart';
import '../usage/usage_ledger_keeper.dart';
import '../usage/usage_ledger_report.dart';
import '../usage/usage_report_text.dart';
import '../util/logger.dart';
import '../host/services.dart';
import 'agent_session.dart';
import 'config_reload.dart';
import 'session_builtin_turn.dart';
import 'session_compaction.dart';
import 'session_job_notices.dart';
import 'session_mcp_servers.dart';
import 'session_mcp_updates.dart';
import 'session_options.dart';
import 'session_prompt_expander.dart';
import 'session_recovery.dart';

/// Открытая корневая сессия: реализация [AgentSession] в рантайме.
///
/// Почему отдельно от `AgentRuntimeImpl`: рантайм ведёт список сессий и
/// очередь операций по id, а здесь — жизнь одной сессии: слот хода, события,
/// закрытие. Класс о рантайме не знает, получает от него только функции.
///
/// Для чего: связывает части сессии ([options], [compaction], [mcpUpdates],
/// журнал) и задаёт порядок между ними — кто ждёт кого перед ходом и при
/// закрытии.
///
/// Как использовать: создаёт `RootSessionBuilder.build`; вызывающему рантайм
/// выдаёт её как [AgentSession]. Члены сверх этого интерфейса — для рантайма:
/// barrel пакета класс не экспортирует. Пока не выставлен [handedOut],
/// перезагрузка конфигурации и операции по id сессию не видят.
final class RootSession implements AgentSession {
  RootSession({
    required this.id,
    required this.cwd,
    required ModeId mode,
    required ModelRef model,
    required ReasoningEffort effort,
    required this.canonicalCwd,
    required this.isolated,
    required ModelCatalog Function() catalogOf,
    required StreamFunction Function() streamOf,
    required CoreConfig Function() settingsOf,
    required Agent agent,
    required PermissionPolicy policy,
    required ToolServices tools,
    required ExecutionEnv env,
    required ToolRegistry registry,
    required SessionMcpServers mcp,
    required List<McpServerConfig> clientMcp,
    required Future<ConfigApplyReport> Function()? reloadConfig,
    required Future<ConfigLoadResult> Function() checkConfig,
    required ConfigStatus Function()? configStatus,
    required bool mcpCommand,
    required AgentCoreServices services,
    required Logger logger,
    required String Function(String cwd, ModeId mode, AgentDefinition? agent)
    compose,
    required SessionSnapshot snapshot,
    required bool compactionOn,
    required CompactionOverrides? compactionOverrides,
    required List<CommandTemplate> templates,
    required List<AgentDefinition> agents,
    required this.skills,
    required this.skillsConfig,
    required ModeId modeFloor,
    required bool subagentsShown,
    SubagentManager? subagents,
    JobManager? jobs,
  }) : _subagents = subagents,
       _jobs = jobs,
       agents = List.unmodifiable(agents),
       _catalogOf = catalogOf,
       _settingsOf = settingsOf,
       _compactionOn = compactionOn,
       loopAgent = agent,
       _policy = policy,
       _tools = tools,
       _env = env,
       _registry = registry,
       mcp = mcp,
       _services = services,
       logger = logger,
       commands = List.unmodifiable([
         ...BuiltinCommands.declare(
           compact: compactionOn,
           config: reloadConfig != null,
           mcp: mcpCommand,
         ),
         ...availableCommands(templates),
         ...skillSlashCommands(skills),
       ]),
       _titled = _hasTitle(snapshot) {
    writer = SessionWriter(
      store: services.sessions,
      snapshot: snapshot,
      ids: services.ids,
      clock: services.clock,
      logger: logger,
      onFailure: _onStorageFailure,
    );
    promptExpander = SessionPromptExpander(
      sessionId: id,
      templates: templates,
      skills: skills,
      skillsConfig: skillsConfig,
      writer: writer,
      services: services,
      logger: logger,
    );
    options = SessionOptions(
      sessionId: id,
      agent: loopAgent,
      policy: policy,
      registry: registry,
      writer: writer,
      agents: this.agents,
      mode: mode,
      modeFloor: modeFloor,
      model: model,
      effort: effort,
      subagentsShown: subagentsShown,
      catalogOf: catalogOf,
      streamOf: streamOf,
      settingsOf: settingsOf,
      compose: (mode, agent) => compose(cwd, mode, agent),
      takeMcpUpdate: () => mcpUpdates.takeUpdate(),
      isClosed: () => _closed,
      publish: _publish,
      lastModel: services.lastModel,
      logger: logger,
    );
    mcpUpdates = SessionMcpUpdates(
      sessionId: id,
      servers: mcp,
      clientServers: clientMcp,
      settingsOf: settingsOf,
      isTurnRunning: () => loopAgent.isRunning,
      isClosed: () => _closed,
      onToolsChanged: options.syncTools,
      logger: logger,
    );
    compaction = SessionCompaction(
      sessionId: id,
      agent: loopAgent,
      writer: writer,
      stream: options.stream,
      currentModel: () => options.model,
      emit: _sessionEvent,
      overrides: compactionOverrides,
      skills: skills,
      skillsConfig: skillsConfig,
      services: services,
      logger: logger,
    );
    _usage = UsageLedgerKeeper(
      sessionId: id,
      store: services.usageLedger,
      logger: logger,
      clock: services.clock,
      snapshot: () => writer.snapshot,
      catalog: () => _catalog,
      isClosed: () => _closed,
    );
    // Писатель — первый подписчик агента: запись идёт до того, как событие
    // увидят остальные (§8.3, SES-8).
    loopAgent.subscribe(_onEvent);
    _jobNotices = jobs == null
        ? null
        : SessionJobNotices(
            jobs: jobs,
            agent: loopAgent,
            clock: services.clock,
            isClosed: () => _closed,
          );
    final builtinCommands = BuiltinCommands(
      usageReport: (rebuild) async =>
          formatUsageReport(await _usage.report(rebuild: rebuild)),
      reloadConfig: reloadConfig,
      checkConfig: () async {
        try {
          return await checkConfig();
        } on Object catch (error) {
          // Текст ответа без сообщения исключения (оно может нести путь или
          // значение); причина — в логе только с классом (D12, §16).
          logger.log(
            LogLevel.warning,
            'config.check.failed',
            fields: {
              'session_id': id.value,
              'error_class': error.runtimeType.toString(),
            },
          );
          rethrow;
        }
      },
      configStatus: configStatus,
      compactNow: _compactionOn
          ? (focus, cancel) {
              // `compaction.*` — из снимка на границе хода, как у обычного
              // хода (CFG-16).
              _refreshSettings();
              return compaction.compactNow(focus, cancel);
            }
          : null,
      templateNames: {for (final t in templates) t.name},
      skillCommandNames: {for (final s in skills.commands) s.name},
      skillBranch: skills.skills.isNotEmpty,
      mcpDeclared: mcpCommand,
      currentMode: () => options.mode,
      setMode: setMode,
      currentModel: () => '${options.model.provider}/${options.model.id}',
      hasModel: (model) => _catalog.resolve(ModelId(model)) != null,
      setModel: _setModelFromCommand,
      rename: _renameFromCommand,
      workingDirectory: cwd,
      commands: () => commands,
      servers: () => mcp.tools?.servers ?? const [],
      reconnect: (name, cancelled) => mcpUpdates.runAction(
        (tools) => tools.reconnect(name),
        server: name,
        action: 'reconnect',
        cancelled: cancelled,
      ),
      setEnabled: (name, enabled, cancelled) => mcpUpdates.runAction(
        (tools) => tools.setEnabled(name, enabled),
        server: name,
        action: enabled ? 'enable' : 'disable',
        cancelled: cancelled,
      ),
    );
    _builtin = SessionBuiltinTurn(
      sessionId: id,
      commands: builtinCommands,
      currentModel: () => options.model,
      isClosed: () => _closed,
      publish: _publish,
      services: services,
      logger: logger,
    );
  }

  @override
  final SessionId id;
  final String cwd;

  /// Раскрытие шаблонов и навыков в промпте (D8, D18).
  late final SessionPromptExpander promptExpander;

  @override
  final List<SlashCommand> commands;

  /// Встроенные команды: разбор и исполнение под слотом хода (D12).
  late final SessionBuiltinTurn _builtin;

  /// Операции отчёта журнала usage (design.md change `add-usage-ledger`, D3).
  late final UsageLedgerKeeper _usage;

  @override
  Future<UsageLedgerReport> usageLedger({bool rebuild = false}) =>
      _usage.report(rebuild: rebuild);

  @override
  Future<UsageLedgerReport> usageLedgerInMemory() => _usage.inMemory();

  @override
  final List<AgentDefinition> agents;

  /// Снимок навыков, построенный при открытии (D10, SKL-4): единственное
  /// поле и единственный метод доступа для всех потребителей.
  @override
  final SkillCatalog skills;

  /// Бюджеты приложения навыков после сжатия, снятые при открытии сессии
  /// вместе с каталогом (design.md change `add-agent-skills`, D11, D20 «M1»).
  ///
  /// Почему снимок: ключи `skills.reattach.*` не `restartRequired`, и
  /// `reloadConfig` меняет настройки, а транскрипт живой сессии собран со
  /// старыми бюджетами. `activeSkills`, проекция контекста и `compact` читают
  /// только это поле, поэтому усечённый навык не станет «активным» после
  /// перезагрузки. Новые значения действуют на сессии, открытые после неё.
  final SkillsConfig skillsConfig;

  /// Менеджер потомков сессии; `null` — субагенты выключены в её конфигурации
  /// на момент создания (D37).
  final SubagentManager? _subagents;

  /// Фоновые задачи сессии; `null` — фонового режима нет (D3, D12).
  final JobManager? _jobs;

  @override
  late final SessionBackgroundJobs? backgroundJobs = _jobs == null
      ? null
      : SessionBackgroundJobs(_jobs);

  /// Доставка уведомлений о завершении задач; `null` — фонового режима нет.
  late final SessionJobNotices? _jobNotices;

  /// Модель, усилие, режим и агент сессии и порядок их смены.
  late final SessionOptions options;

  /// Канонический `cwd`: по нему выбирается снимок конфигурации сессии.
  final String canonicalCwd;

  /// Конфигурацию сессии построил `ProjectConfigLoader` (D21): перезагрузка
  /// корня её не меняет (Q19 (a)), события `ModelOptionsChanged` и замена
  /// серверов конфигурации (шаг 7а) её пропускают.
  final bool isolated;

  /// Каталог моделей сессии. У сессии в корне — каталог применённого
  /// снимка, который читается при каждой смене модели, поэтому `setModel`
  /// видит модели после перезагрузки (D8). У сессии папки с портом — каталог
  /// её собственной тройки, построенный при открытии и неизменный до закрытия
  /// (D21).
  final ModelCatalog Function() _catalogOf;
  ModelCatalog get _catalog => _catalogOf();

  @override
  ModelCatalog get models => _catalog;

  /// Конфигурация этой сессии: у сессии в корне — по применённому снимку
  /// (`forSessionCwd`), у сессии папки с портом — её собственный `CoreConfig`
  /// из тройки (D21), он не меняется до закрытия.
  final CoreConfig Function() _settingsOf;

  /// Сессия возвращена вызывающему; до этого перезагрузка её не уведомляет.
  /// Ставит рантайм последним шагом создания и загрузки.
  bool handedOut = false;

  /// Цикл агента корня. Имя не `agent`: так в [AgentSession] называется
  /// выбранный агент сессии. Нужен `RootSessionBuilder`: через него идут
  /// события частей сессии, у него же берут инструменты и бюджет субагенты.
  final Agent loopAgent;
  final PermissionPolicy _policy;
  final ToolServices _tools;
  final ExecutionEnv _env;
  final ToolRegistry _registry;

  /// MCP-серверы сессии; рантайм закрывает их сам, если сессия не дошла до
  /// вызывающего.
  final SessionMcpServers mcp;

  /// Когда меняется набор MCP-серверов: очередь смен и граница шага.
  late final SessionMcpUpdates mcpUpdates;
  var _closed = false;
  final AgentCoreServices _services;

  /// Логгер сессии: из портов хоста или общий.
  final Logger logger;

  /// Единственный писатель журнала сессии (SES-16): рантайм дописывает через
  /// него записи создания и загрузки.
  late final SessionWriter writer;

  final bool _compactionOn;

  /// Сжатие контекста: оценка, якорь и точки срабатывания.
  late final SessionCompaction compaction;

  final _live = StreamController<AgentEvent>.broadcast(sync: true);
  final _turn = <AgentEvent>[];
  TurnEnded? _ended;

  /// Заголовок уже есть в журнале: автоматический больше не пишется.
  bool _titled;

  @override
  ModeId get mode => options.mode;

  @override
  ModelRef get model => options.model;

  @override
  ReasoningEffort get effort => options.effort;

  @override
  String get agent => options.agentName;

  @override
  Future<ConfigChangeResult> setModel(ModelId id) => options.setModel(id);

  @override
  Future<void> setEffort(ReasoningEffort effort) => options.setEffort(effort);

  @override
  Future<ConfigChangeResult> setMode(ModeId mode) => options.setMode(mode);

  @override
  Future<ConfigChangeResult> setAgent(String name) => options.setAgent(name);

  @override
  Stream<AgentEvent> get events => Stream.multi((controller) {
    for (final event in _turn) {
      controller.add(event);
    }
    final subscription = _live.stream.listen(
      controller.add,
      onDone: controller.close,
    );
    controller.onCancel = subscription.cancel;
  }, isBroadcast: true);

  @override
  Future<TurnResult> prompt(
    List<ContentBlock> content, {
    CancelToken? cancel,
  }) async {
    final builtin = _builtin.match(content);
    // Цикл — на случай новой работы, начатой, пока ждали прежнюю: ещё одной
    // смены или сжатия после чужого хода. После последней проверки `await`
    // нет, и слот занимается сразу.
    for (;;) {
      if (compaction.background case final background?) {
        // Хода ещё нет, и отмена должна прервать само сжатие: иначе
        // `cancelled` пришёл бы только после ответа суммаризатора. Конца
        // прерванного сжатия ход всё равно ждёт — оно меняет транскрипт
        // (§9.5). `Future.any`, а не подписка на `onCancel`: она пережила бы
        // ожидание, и поздняя отмена того же токена сорвала бы следующее
        // сжатие.
        if (cancel != null) {
          await Future.any([background, cancel.onCancel]);
          if (cancel.isCancelled) {
            compaction.cancelBackground(cancel.reason ?? const UserCancel());
          }
        }
        await background;
        continue;
      }
      // Смена MCP-серверов, начатая между ходами, заканчивается до хода:
      // иначе набор поменялся бы посреди него (D11).
      if (mcpUpdates.work case final work?) {
        await work;
        continue;
      }
      // То же со сменой режима, модели и агента: иначе первый шаг пошёл бы по
      // прежнему режиму (design.md change `apply-agent-mode-atomically`, D1).
      // Встроенная команда шагов хода не исполняет, поэтому смен не ждёт: она
      // должна сразу занять слот, чтобы её можно было отменить. При занятом
      // слоте ждать нечего — вызов отклоняется ниже (LOOP-10).
      if (options.work case final work?
          when builtin == null && !loopAgent.isRunning && !_builtin.isRunning) {
        await work;
        continue;
      }
      break;
    }
    // Пока ждали, сессию могли закрыть или удалить: слот хода был свободен.
    // Начатый теперь ход никто не отменил бы, и он писал бы в журнал, который
    // закрывается или уже стёрт (DEL-2).
    if (_closed) {
      throw StateError('the session is closed');
    }
    if (loopAgent.isRunning || _builtin.isRunning) {
      throw StateError('a turn is already running');
    }
    // Встроенная команда перехватывается до разворачивания шаблонов под тем
    // же слотом хода; слот занимается без `await` после проверки (D12).
    if (builtin != null) {
      return _builtin.run(builtin, content, cancel);
    }
    _policy.clearTurnGrants();
    _subagents?.beginTurn();
    _tools.approvalWait.reset();
    _refreshSettings();
    _ended = null;
    options.beginTurn();
    final message = promptExpander.expand(content);
    // Уведомления о задачах — перед словами пользователя, в том же ходе (D8).
    final leading = _jobNotices?.takeLeading() ?? const [];
    try {
      await loopAgent.prompt([message], leading: leading, cancel: cancel);
    } finally {
      _jobNotices?.releaseUndelivered(leading);
      // `TurnEnded` уже опубликован: набор, присланный во время хода,
      // применяется теперь, а не в ответе на запрос (D11).
      mcpUpdates.startPending();
    }
    final ended = _ended!;
    // Закрытие, начатое в конце хода, уже прошло отмену фонового сжатия:
    // начатое после неё отменить было бы некому, и `close()` ждал бы ответа
    // модели.
    if (!_closed &&
        (ended.reason == TurnEndReason.completed ||
            ended.reason == TurnEndReason.maxTokens)) {
      compaction.afterTurn();
    }
    return TurnResult(
      reason: ended.reason,
      usage: ended.usage,
      budgetExceeded: ended.budgetExceeded,
      held: ended.held,
      subagentUsage: ended.subagentUsage,
    );
  }

  /// Бюджет хода и параметры сжатия — из применённого снимка на границе хода
  /// (`budget.*`, `compaction.*` действуют «со следующего хода», CFG-16, D8).
  /// Права и режим здесь не читаются: они меняются только перезапуском
  /// (R0-1).
  void _refreshSettings() {
    final settings = _settingsOf();
    loopAgent.config = loopAgent.config.copyWith(
      budget: settings.budget,
      contextWindowCap: (value: settings.compaction.contextWindowCap),
      // `compactAt` в `StepEnded.context` — по тем же параметрам, что и
      // проверка `afterTurn` (D5, CFG-16: со следующего хода).
      compaction: (value: _compactionOn ? settings.compaction : null),
    );
    if (_compactionOn) {
      compaction.overrides = settings.compaction;
    }
  }

  /// Событие уровня сессии вне очереди агента (перезагрузка конфигурации):
  /// закрытой сессии не шлётся (D8, «Гонка с close() сессии»).
  ///
  /// Только живым подписчикам, мимо буфера хода `_turn`: событие описывает
  /// момент перезагрузки, а новый подписчик получает буфер как «события
  /// текущего хода» и не должен проигрывать старое `ModelOptionsChanged`.
  void publishFromRuntime(AgentEvent event) {
    if (!_closed && !_live.isClosed) {
      _live.add(event);
    }
  }

  @override
  Future<void> setMcpServers(List<McpServerConfig> servers) async {
    if (_closed) {
      throw StateError('the session is closed');
    }
    await mcpUpdates.setServers(servers);
  }

  @override
  Future<void> cancel() async {
    loopAgent.abort(const UserCancel());
    _builtin.cancel();
  }

  @override
  List<JobRecord> get jobRecords => latestJobRecords(writer.snapshot);

  @override
  Iterable<AgentEvent> replay() => buildReplay(writer.snapshot, logger: logger);

  @override
  Future<List<AgentEvent>> replayTree() => buildReplayTree(
    // Снимок берётся синхронно, до первого `await` (D47 Т6).
    writer.snapshot,
    store: _services.sessions,
    logger: logger,
  );

  @override
  bool get isClosed => _closed;

  /// Закрытие, начатое первым вызовом [close]; `null` — не начато. Нужен
  /// `loadSession` того же id (D13.8, «Гонка `close()` и `loadSession`»).
  Future<void>? get closing => _closing;
  Future<void>? _closing;

  /// `close()` завершён целиком (включая `jobs.closeAll()` и сброс писателя).
  bool get closeDone => _closeDone;
  var _closeDone = false;

  /// Идемпотентно: повторный вызов возвращает тот же `Future`.
  @override
  Future<void> close() =>
      _closing ??= _close().whenComplete(() => _closeDone = true);

  Future<void> _close() async {
    _closed = true;
    mcpUpdates.dropPending();
    _builtin.cancel();
    // Идущая замена серверов не должна держать закрытие до `connectTimeout`.
    mcp.cancelConnections(const ShutdownCancel());
    loopAgent.abort(const ShutdownCancel());
    compaction.cancelBackground(const ShutdownCancel());
    await _subagents?.closeAll(const ShutdownCancel());
    // Задачи не переживают сессию (JOB-3, D5): после субагентов, потому что
    // ребёнок мог бы ещё запускать команды. Подписка снимается раньше остановки:
    // закрытие уведомлений не ставит, но и слушать больше некого.
    await _jobNotices?.stop();
    await _jobs?.closeAll();
    await loopAgent.waitForIdle();
    await compaction.background;
    // Сжатие или смена по команде не должны писать в журнал после его
    // закрытия (D14): отменённый компактор доходит до выхода, смена — до конца.
    await _builtin.stateWork;
    // Начатая смена конфигурации доходит до конца (запись журнала), стоявшие
    // за ней получают StateError.
    await options.settled;
    // Идущая смена серверов доходит до конца, иначе её новые процессы
    // остались бы без владельца.
    await mcpUpdates.work;
    // Транспорты MCP закрываются после простоя хода: идущий вызов успевает
    // получить отмену (design.md change `add-agent-mcp-client`, D6).
    try {
      await mcp.close();
    } on Object catch (error, stack) {
      logger.log(
        LogLevel.warning,
        'mcp.server.failed',
        fields: {
          'session_id': id.value,
          'reason': 'closing MCP servers failed: ${error.runtimeType}',
        },
        // Текст ошибки может нести путь или адрес сервера (§16).
        error: error.runtimeType,
        stack: stack,
      );
    }
    // Начатая запись `usage.json` доходит до конца (D3), как запись журнала.
    await _usage.settle();
    await _services.sessions.close(id);
    if (!_live.isClosed) {
      await _live.close();
    }
  }

  /// Восстановление журнала после сбоя; нужно только `loadSession`, поэтому
  /// создаётся по запросу, а не хранится в сессии.
  SessionRecovery recovery() => SessionRecovery(
    sessionId: id,
    writer: writer,
    services: _services,
    registry: _registry,
    env: _env,
    tools: _tools,
    jobs: _jobs,
    logger: logger,
  );

  /// История и план из журнала после ремонта (§8.7).
  ///
  /// Транскрипт здесь не ставится: его вместе с якорем сжатия принимает
  /// [SessionCompaction.adoptLoaded] после [SessionOptions.restoreAgent] (D5,
  /// R3). Список задач восстанавливается из ветки журнала без публикации и без
  /// записи (`agent-core/17-16-task-list.md` §17.16.6, TSK-6, D29): клиент
  /// получит его реплеем. Возвращает проекцию журнала для
  /// [SessionCompaction.adoptLoaded].
  Future<LlmContextProjection> restoreHistory() async {
    final snapshot = writer.snapshot;
    final projection = buildLlmContext(
      snapshot,
      logger: logger,
      skillCatalog: skills,
      skillsConfig: skillsConfig,
    );
    final state = buildTaskList(snapshot, logger: logger);
    await _tools.tasks.restore(
      state.items,
      nextId: state.nextId,
      announce: false,
    );
    return projection;
  }

  @override
  TaskList get tasks => _tools.tasks;

  /// `/model <provider/model>`: `setModel` и событие смены опции `model`.
  ///
  /// Почему [ModelOptionsChanged]: смену сделала не опция клиента, поэтому
  /// клиенту нужен `config_option_update` с полным снимком опций; мост ACP
  /// уже проецирует это событие так (§13.6 п. 4, §13.7), строя снимок из
  /// текущего состояния сессии. Событие идёт после записи `model_change` и
  /// до сообщения агента (D6, Q3).
  Future<String> _setModelFromCommand(String model) async {
    final result = await setModel(ModelId(model));
    _publish(ModelOptionsChanged(id));
    final changed = result.model!;
    return '${changed.provider}/${changed.id}';
  }

  Future<void> _onEvent(AgentEvent event) async {
    await writer.handle(event);
    _jobNotices?.acknowledge(event);
    _publish(event);
    if (event is TurnEnded) {
      await _afterTurn();
    }
  }

  /// Сессия занята: идёт ход модели или встроенная команда (слот хода).
  ///
  /// Для `deleteSession`: стирать файлы под живой записью нельзя (DEL-2).
  /// Потомок, остановленный по `cancel_grace` и ещё не закрытый, тоже
  /// занятость: он дописывает свой журнал под каталогом сессии.
  bool get isBusy =>
      loopAgent.isRunning ||
      _builtin.isRunning ||
      (_subagents?.hasLingeringChildren ?? false);

  /// Записывает пользовательский заголовок [title] (уже нормализованный) и
  /// публикует `SessionTitleChanged` с `source: user`: общая операция для
  /// `AgentRuntime.renameSession` над открытой сессией и ярлыка `/rename`
  /// (design.md change `add-session-management-actions`, D1).
  ///
  /// Почему `append` писателя, а не событие через `_sessionEvent`: запись идёт
  /// в той же очереди журнала, что остальные (SES-16), но ошибка хранилища
  /// должна дойти до вызывающего, а не остановить ход через `onFailure`.
  /// Слот хода не занимается: допустимо во время идущего хода. После записи
  /// автозаголовок не пишется (`_titled`, SESM-6).
  Future<void> renameByUser(String title) async {
    final record = await writer.append(
      (id, parent, at) => SessionInfoRecord(
        id: id,
        parentId: parent,
        timestamp: at,
        title: title,
        source: TitleSource.user.name,
      ),
      durable: true,
    );
    _titled = true;
    _publish(
      SessionTitleChanged(
        id,
        title: title,
        updatedAt: record.timestamp,
        source: TitleSource.user,
      ),
    );
    // Текст заголовка — пользовательские данные, в лог не идёт (§16).
    logger.log(
      LogLevel.info,
      'session.rename',
      fields: {'session_id': id.value, 'source': TitleSource.user.name},
    );
  }

  /// Порт `/rename`: нормализует аргумент и пишет заголовок общей операцией
  /// [renameByUser]; пустой после нормализации — `null`, без записи.
  Future<String?> _renameFromCommand(String raw) async {
    final title = sessionTitleFrom(raw);
    if (title == null) {
      return null;
    }
    await renameByUser(title);
    return title;
  }

  /// Записывает признак архива и публикует `SessionArchivedChanged`; как
  /// [renameByUser], в очереди журнала и без слота хода.
  Future<void> archive(bool archived) async {
    final record = await writer.append(
      (id, parent, at) => archivedRecord(id, parent, at, archived),
      durable: true,
    );
    _publish(
      SessionArchivedChanged(
        id,
        archived: archived,
        updatedAt: record.timestamp,
      ),
    );
    logger.log(
      LogLevel.info,
      'session.archive',
      fields: {'session_id': id.value, 'archived': archived},
    );
  }

  /// Автоматический заголовок после первого хода со словами пользователя
  /// (§8.10, design.md D6).
  Future<void> _afterTurn() async {
    // Пользовательский заголовок мог лечь в журнал во время хода (по id, без
    // слота хода): автоматика его не перезаписывает (SESM-6).
    if (_titled || _hasTitle(writer.snapshot)) {
      _titled = true;
      return;
    }
    final title = summarize(writer.snapshot, logger: logger).title;
    if (title == null) {
      return;
    }
    _titled = true;
    await _sessionEvent(
      SessionTitleChanged(id, title: title, updatedAt: _services.clock.now()),
    );
  }

  /// Событие уровня сессии: сначала запись, потом подписчики.
  Future<void> _sessionEvent(AgentEvent event) async {
    await writer.handle(event);
    _publish(event);
  }

  void _onStorageFailure(Object error) {
    loopAgent.abort(StorageFailure(error));
    // Не ждём: событие встаёт в очередь агента следом за текущим, а
    // текущее ждёт этого подписчика.
    unawaited(
      loopAgent.emit(
        AgentError(
          id,
          cls: AgentErrorClass.storage,
          message: 'session journal write failed: $error',
        ),
      ),
    );
  }

  void _publish(AgentEvent event) {
    if (event is TurnStarted) {
      _turn.clear();
    }
    if (event is TurnEnded) {
      _ended = event;
    }
    _turn.add(event);
    if (!_live.isClosed) {
      _live.add(event);
    }
  }

  static bool _hasTitle(SessionSnapshot snapshot) => pathToLeaf(
    snapshot,
  ).any((r) => r is SessionInfoRecord && (r.title?.isNotEmpty ?? false));
}
