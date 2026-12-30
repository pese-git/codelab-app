import '../agents/agent_definition.dart';
import '../cancel/cancel_token.dart';
import '../config/core_config.dart';
import '../env/bounded_env.dart';
import '../env/execution_env.dart';
import '../llm/model_ref.dart';
import '../loop/agent.dart';
import '../loop/agent_events.dart';
import '../loop/loop_config.dart';
import '../mcp/mcp_server_config.dart';
import '../permissions/agent_config_paths.dart';
import '../permissions/gate.dart';
import '../permissions/modes.dart';
import '../permissions/policy.dart';
import '../skills/skill_catalog.dart';
import '../subagents/child_tools.dart' show subagentWindowOk;
import '../subagents/subagent_manager.dart';
import '../session/records.dart';
import '../session/session_store.dart';
import '../tools/agent_tool.dart';
import '../tools/builtin/read.dart';
import '../tools/builtin/skill.dart';
import '../tools/executor.dart';
import '../tools/path_lock.dart';
import '../tools/registry.dart';
import '../tools/tasks/task_list.dart';
import '../util/logger.dart';
import '../host/host_profile.dart';
import '../host/services.dart';
import 'agent_session.dart';
import 'child_session_builder.dart';
import 'config_reloader.dart';
import 'root_session.dart';
import 'session_config_resolver.dart';
import 'session_extensions_loader.dart';
import 'session_jobs.dart';
import 'session_mcp_servers.dart';
import 'session_subagents.dart';
import 'session_system_prompt.dart';

/// Собирает корневую сессию: реестр инструментов, MCP-серверы, окружение,
/// политику разрешений, агента и [RootSession] вокруг них.
///
/// Почему отдельно от `AgentRuntimeImpl`: рантайм решает, какую сессию открыть
/// и когда (id, журнал, модель, очередь операций), а здесь — только из чего она
/// состоит. Части связаны порядком: файлы проекта читаются до подключения
/// MCP, инструменты регистрируются в порядке схем запроса (кэш промпта).
///
/// Для чего: одна дорога для `createSession` и `loadSession`; парный класс для
/// субагентов — [ChildSessionBuilder].
///
/// Как использовать: рантайм создаёт один экземпляр и зовёт [build] на каждую
/// сессию. Готовую сессию сборщик сам отдаёт функции `register` — в том же
/// синхронном отрезке, где проверил остановку рантайма. Записи создания и
/// загрузки в журнал пишет уже рантайм.
final class RootSessionBuilder {
  RootSessionBuilder({
    required AgentCoreServices services,
    required HostProfile profile,
    required ToolRegistry registry,
    required ConfigReloader reloader,
    required bool configCommand,
    required CancelToken shutdown,
    required bool Function() isDisposed,
    required void Function(RootSession session) register,
  }) : _services = services,
       _profile = profile,
       _registry = registry,
       _reloader = reloader,
       _configCommand = configCommand,
       _shutdown = shutdown,
       _isDisposed = isDisposed,
       _register = register;

  final AgentCoreServices _services;
  final HostProfile _profile;

  /// Базовый реестр хоста; сессия получает его копию.
  final ToolRegistry _registry;

  /// Применённый снимок конфигурации и операции команды `/config`.
  final ConfigReloader _reloader;

  /// Объявлять ли сессиям команду `/config` (R0-3).
  final bool _configCommand;

  /// Токен остановки рантайма: родитель токена подключения MCP.
  final CancelToken _shutdown;

  /// Рантайм начал закрываться. Не то же, что [_shutdown]: токен отменяется
  /// позже, после остановки перезагрузки конфигурации.
  final bool Function() _isDisposed;

  /// Кладёт сессию в список рантайма.
  final void Function(RootSession session) _register;

  /// Собирает новую или загруженную сессию по снимку журнала [snapshot]: env,
  /// инструменты, политика, агент, писатель журнала.
  ///
  /// [CancelledException] — рантайм остановили, пока подключались MCP-серверы;
  /// уже подключённые к этому времени закрыты.
  Future<RootSession> build({
    required SessionSnapshot snapshot,
    required String cwd,
    required CoreConfig settings,
    required ModeId mode,
    required ModelRef model,
    required ReasoningEffort effort,
    required SessionHostPorts ports,
    List<BeforeToolCallHook> extraBeforeToolCall = const [],
    List<AfterToolCallHook> extraAfterToolCall = const [],
    List<McpServerConfig> mcpServers = const [],
    required SessionScope scope,
  }) async {
    final id = snapshot.header.id;
    final catalog = scope.applied.catalog;
    final canonicalCwd = scope.canonicalCwd;
    final logger = ports.logger ?? _services.logger;
    // Конфигурация сессии на момент обращения: у сессии папки — её собственная,
    // у остальных — по применённому снимку корня (после перезагрузки новая).
    CoreConfig settingsOf() => scope.isolated
        ? scope.applied.config
        : _reloader.applied.config.forSessionCwd(canonicalCwd);
    // Реестр сессии: копия базового плюс MCP-инструменты её серверов, чужие
    // сессии их не видят (design.md change `add-agent-mcp-client`, D6).
    final sessionRegistry = ToolRegistry();
    for (final tool in _registry.tools) {
      sessionRegistry.register(tool);
    }
    final mcp = SessionMcpServers(
      sessionId: id,
      cwd: cwd,
      registry: sessionRegistry,
      baseNames: {for (final tool in _registry.tools) tool.name},
      profile: _profile,
      connector: _services.mcp,
      secrets: _services.secrets,
      logger: logger,
      // Токен сессии: `close()` отменяет подключение серверов, не дожидаясь
      // `connectTimeout`; отмена рантайма доходит через родителя.
      cancel: CancelTokenSource(parent: _shutdown),
    );
    // Файлы проекта читаются до подключения MCP: отменённая загрузка не
    // оставляет за собой процессов серверов (D6).
    final (:project, skills: skillsLoad) = await SessionExtensionsLoader(
      id: id,
      canonicalCwd: canonicalCwd,
      cwdResolved: scope.cwdResolved,
      settings: settings,
      services: _services,
      profile: _profile,
      models: catalog,
      logger: logger,
      cancel: mcp.cancelToken,
    ).load();
    final skills = skillsLoad.catalog;
    final projectContext = project.context;
    final (:env, :readOnlyRoots, :execOnHost) = await _sessionEnv(
      ports: ports,
      cwd: cwd,
      canonicalCwd: canonicalCwd,
      skills: skills,
    );
    // Сессия создаётся после агента, а части сборки ниже ссылаются на неё
    // (журнал, модель, очередь событий): они получают функцию и зовут её
    // лениво, уже во время работы сессии (D18).
    late final RootSession session;
    RootSession current() => session;
    // Порядок регистрации — порядок схем в запросе (кэш промпта): навыки, фон,
    // субагенты, MCP.
    _registerSkillTools(
      sessionRegistry,
      id: id,
      root: canonicalCwd,
      skills: skills,
      session: current,
    );
    final jobs = registerSessionJobs(
      sessionRegistry,
      profile: _profile,
      services: _services,
      config: settingsOf().jobs,
      env: env,
      readOnlyRoots: readOnlyRoots,
      execOnHost: execOnHost,
      sessionId: id,
      logger: logger,
      emit: (event) => session.loopAgent.emit(event),
    );
    // Блокировки путей — одни на дерево: родитель и дети ждут в одной очереди
    // (TOOL-7, D36 Т2).
    final pathLocks = PathLock();
    final knownChildren = <String>{
      for (final record in snapshot.records)
        if (record is SubagentRecord) record.subagentId,
    };
    // D40: `agent` виден, пока эффективное окно модели не меньше порога;
    // регистрация от окна не зависит, видимость пересчитывается на шаге.
    final windowOk = subagentWindowOk(
      model,
      settings.compaction.contextWindowCap,
    );
    final subagents = registerSessionSubagents(
      sessionRegistry,
      services: _services,
      sessionId: id,
      definitions: project.subagentAgents,
      model: model,
      windowOk: windowOk,
      contextWindowCap: settings.compaction.contextWindowCap,
      settingsOf: settingsOf,
      logger: logger,
      emit: (event) => session.loopAgent.emit(event),
      ownBudget: () => session.loopAgent.config.budget,
    );
    final subagentManager = subagents?.manager;
    await mcp.connect(settings: settings, servers: mcpServers);
    // Отмена во время подключения (`dispose()`, закрытие сессии): коннектор
    // вернулся, не дожидаясь зависшего раскрытия секретов, но серверы,
    // подключившиеся раньше, уже в `mcp`. Сессию с ними не выдаём — иначе она
    // попала бы в `_sessions` после `dispose()` (agent-runtime «Закрытие
    // во время раскрытия секретов»).
    if (_isDisposed() || mcp.cancelToken.isCancelled) {
      await mcp.close();
      mcp.cancelToken.throwIfCancelled();
      throw const CancelledException(ShutdownCancel());
    }
    // Список задач дерева; публикация задаётся ниже, когда есть `Agent`.
    // Владелец пункта — `main` или id субагента, когда-либо запущенного в
    // дереве: из записей `subagent` журнала (переживает перезагрузку сессии)
    // или хэндлов менеджера. Id отклонённого вызова владельцем не делает
    // (D28, D36 Т7).
    final taskList = SessionTaskList(
      logger: logger,
      sessionId: id.value,
      isKnownOwner: (owner) =>
          owner == TaskOwner.main ||
          knownChildren.contains(owner.value) ||
          (subagentManager?.knows(owner.value) ?? false),
    );
    final tools = ToolServices(
      clock: _services.clock,
      logger: logger,
      tasks: taskList,
      jobs: jobs,
    );
    final gate = _profile.isOn(HostCapability.interactiveApproval)
        ? ports.gate ?? _services.gate
        : null;
    // Один набор защищаемых путей на дерево: политика ребёнка получает его же,
    // а не новый расчёт (SUB-1, D34, D36 Т9).
    final configPaths = skillsLoad.configPaths(_services);
    final pathResolver = switch ((ports.env, _services.baseEnv)) {
      (final PathResolver resolver, _) => resolver,
      (_, final PathResolver resolver) => resolver,
      _ => null,
    };
    final policy = _sessionPolicy(
      mode: mode,
      settings: settings,
      gate: gate,
      configPaths: configPaths,
      pathResolver: pathResolver,
      logger: logger,
    );
    final compaction = _profile.isOn(HostCapability.compaction);
    String compose(String cwd, ModeId mode, AgentDefinition? agent) =>
        composeSessionPrompt(
          services: _services,
          profile: _profile,
          cwd: cwd,
          mode: mode,
          registry: sessionRegistry,
          mcp: mcp,
          projectContext: projectContext,
          agent: agent,
          skills: skills,
          skillsCatalogMaxChars: settings.skills.catalogMaxChars,
        );
    final agent = Agent(
      config: _loopConfig(
        id: id,
        model: model,
        settings: settings,
        executor: ToolCallExecutor(
          locks: pathLocks,
          registry: sessionRegistry,
          env: env,
          services: tools,
          // Вызов инструмента вне набора агента (CFG-7, D11): текст ошибки
          // строит сессия, она знает выбранного агента.
          unavailableText: (name) => session.options.unavailableText(name),
        ),
        beforeToolCall: [
          policy.asHook(sessionRegistry.lookup),
          ...extraBeforeToolCall,
        ],
        afterToolCall: extraAfterToolCall,
        approvalWait: tools.approvalWait,
        compaction: compaction,
        subagents: subagentManager,
        logger: logger,
        session: current,
      ),
      systemPrompt: compose(cwd, mode, null),
      tools: [
        for (final tool in sessionRegistry.tools)
          if (tool.name != 'agent' || windowOk) tool,
      ],
    );
    // Список эмитится через очередь агента: TaskListChanged приходит
    // подписчикам между ToolCallStarted и ToolCallFinished своего вызова
    // (TSK-1; design.md этапа 2, D5; change `add-subagents-and-tasks`, D13).
    taskList.publish = (items, change) =>
        agent.emit(TaskListChanged(id, items: items, change: change));
    session = RootSession(
      id: id,
      cwd: cwd,
      mode: mode,
      model: model,
      effort: effort,
      canonicalCwd: canonicalCwd,
      // Сессия папки с портом держит собственную тройку, остальные читают
      // применённый снимок при каждом обращении (D8; D21).
      isolated: scope.isolated,
      catalogOf: scope.isolated
          ? () => scope.applied.catalog
          : () => _reloader.applied.catalog,
      streamOf: scope.isolated
          ? () => scope.applied.stream
          : () => _reloader.applied.stream,
      settingsOf: settingsOf,
      agent: agent,
      policy: policy,
      tools: tools,
      env: env,
      registry: sessionRegistry,
      mcp: mcp,
      clientMcp: mcpServers,
      // Встроенные команды (D12): `config` — только с источником конфига и
      // `configCommand` (R0-3), `mcp` — с capability профиля.
      reloadConfig: _services.config != null && _configCommand
          ? _reloader.reload
          : null,
      checkConfig: _reloader.check,
      // `/status` показывает конфигурацию только там, где объявлена `/config`
      // (R0-3, D7 change `add-agent-builtin-slash-commands`).
      configStatus: _services.config != null && _configCommand
          ? _reloader.status
          : null,
      mcpCommand: _profile.isOn(HostCapability.mcp),
      services: _services,
      logger: logger,
      compose: compose,
      snapshot: snapshot,
      compactionOn: compaction,
      compactionOverrides: compaction ? settings.compaction : null,
      templates: project.templates,
      agents: project.agents,
      skills: skills,
      skillsConfig: settings.skills,
      modeFloor: settings.permissions.mode ?? _profile.defaultMode,
      subagentsShown: windowOk,
      subagents: subagentManager,
      jobs: jobs,
    );
    if (subagents != null) {
      subagents
        ..parent = SubagentParent(
          tools: () => session.loopAgent.tools,
          model: () => session.options.model,
          mode: () => (
            mode: policy.effectiveMode,
            deniedTiers: policy.modeOverride == null
                ? policy.mode.deniedTiers
                : const {},
          ),
          // Gate корня: вопросы потомков идут через него (D8, D42 Т3); у корня
          // без gate потомки получают отказ (PERM-5).
          gate: gate,
          skills: skills,
          agentConfigPaths: configPaths,
          decisions: policy.decisions,
          rules: policy.rules,
          extraDeniedTiers: policy.extraDeniedTiers,
          env: env,
          tasks: taskList,
          locks: pathLocks,
          maxChildDepth: subagents.maxDepth,
          contextWindowCap: () => settingsOf().compaction.contextWindowCap,
          hostBeforeToolCall: extraBeforeToolCall,
        )
        ..createChild = (spec) => ChildSessionBuilder(
          services: _services,
          profile: _profile,
          rootId: id,
          cwd: cwd,
          stream: (ref, context, {cancel}) =>
              session.options.stream(ref, context, cancel: cancel),
          settings: settingsOf(),
          pathResolver: pathResolver,
          mcp: mcp,
          projectContext: projectContext,
        ).create(spec, parentMode: session.options.mode);
    }
    // После проверки остановки выше ожиданий нет: за время ожидания `dispose()`
    // мог бы обойти список без этой сессии и не закрыть её MCP-серверы.
    _register(session);
    return session;
  }

  /// Окружение инструментов сессии: граница рабочей папки плюс корни навыков
  /// только для чтения.
  ///
  /// Почему после фаз загрузки: корни только для чтения — каталоги уже
  /// загруженных навыков вне рабочей папки (D5, D17); сами фазы env сессии не
  /// используют. `execOnHost`: `ports.env == null` — сессия исполняет на
  /// `baseEnv` хоста, то есть на машине агента; клиентский env — только если
  /// хост явно сказал `execOnHost`.
  Future<_SessionEnv> _sessionEnv({
    required SessionHostPorts ports,
    required String cwd,
    required String canonicalCwd,
    required SkillCatalog skills,
  }) async {
    final hostFiles = _services.hostFiles;
    final readOnlyRoots = hostFiles == null
        ? const <String>[]
        : skills.readOnlyRoots(canonicalCwd);
    final execOnHost =
        hostFiles != null && (ports.env == null || ports.execOnHost);
    final env = await BoundedEnv.wrap(
      ports.env ?? _services.baseEnv,
      cwd,
      readOnlyRoots: readOnlyRoots,
      readOnlyFs: hostFiles,
      execInReadOnlyRoots: execOnHost,
    );
    return (env: env, readOnlyRoots: readOnlyRoots, execOnHost: execOnHost);
  }

  /// Регистрирует инструменты сессии, зависящие от снимка навыков (D17).
  ///
  /// `register` заменяет одноимённый инструмент на месте, порядок схем (кэш
  /// промпта) прежний; инструмент хоста другого типа с тем же именем не
  /// заменяется. [session] зовётся только при вызове `skill`.
  static void _registerSkillTools(
    ToolRegistry sessionRegistry, {
    required SessionId id,
    required String root,
    required SkillCatalog skills,
    required RootSession Function() session,
  }) {
    if (skills.modelVisible.isNotEmpty) {
      // Повтор активации: функция читает журнал сессии на момент вызова (D18).
      sessionRegistry.register(
        SkillTool(
          skills,
          sessionId: id,
          activeSkills: () => session().promptExpander.activeSkills(),
        ),
      );
    }
    if (skills.skills.isNotEmpty &&
        sessionRegistry.lookup('read') is ReadTool) {
      sessionRegistry.register(ReadTool(skills: skills, root: root));
    }
  }

  /// Политика разрешений корневой сессии; политики потомков получают её
  /// хранилище решений и правила ([SubagentParent]).
  static PermissionPolicy _sessionPolicy({
    required ModeId mode,
    required CoreConfig settings,
    required PermissionGate? gate,
    required AgentConfigPaths? configPaths,
    required PathResolver? pathResolver,
    required Logger logger,
  }) => PermissionPolicy(
    mode: mode,
    modeOverride: settings.permissions.modeOverride,
    gate: gate,
    rules: settings.permissions.rules,
    extraDeniedTiers: settings.permissions.extraDeniedTiers,
    logger: logger,
    // Пути PERM-11 от хоста пересчитываются через резолвер хоста (D8):
    // через `BoundedEnv` сессии защищаемые пути вне корня не раскрыть.
    // Пути сессии (PERM-11, Q27): корни навыков, зависящие от `cwd`, и
    // каталоги снимка для E1–E3; поле хоста при этом не меняется.
    agentConfigPaths: configPaths,
    // Резолвер — окружение сессии, если оно само `PathResolver`, иначе
    // `baseEnv` хоста. Окружение сессии `serve` клиентское
    // (`AcpClientExecutionEnv`, `ListingOverlayEnv`) и `PathResolver` не
    // реализует; без второй ветки PERM-11 терял канонизацию и второй проход
    // exec (ревью итерации 5).
    pathResolver: pathResolver,
  );

  /// Настройки цикла агента корневой сессии: что и откуда читает каждый шаг.
  ///
  /// [session] зовётся только из обработчиков шага: к моменту сборки сессии
  /// ещё нет. [compaction] — состояние capability `compaction` профиля.
  AgentLoopConfig _loopConfig({
    required SessionId id,
    required ModelRef model,
    required CoreConfig settings,
    required ToolCallExecutor executor,
    required List<BeforeToolCallHook> beforeToolCall,
    required List<AfterToolCallHook> afterToolCall,
    required ApprovalWaitMeter approvalWait,
    required bool compaction,
    required SubagentManager? subagents,
    required Logger logger,
    required RootSession Function() session,
  }) => AgentLoopConfig(
    sessionId: id,
    model: model,
    // Функция модели читается в начале каждого шага из применённого
    // снимка (или закреплённая за сессией, чья модель исчезла из каталога):
    // перезагрузка действует «со следующего шага» (CFG-16, D8).
    stream: (ref, context, {cancel}) =>
        session().options.stream(ref, context, cancel: cancel),
    executor: executor,
    clock: _services.clock,
    ids: _services.ids,
    budget: settings.budget,
    beforeToolCall: beforeToolCall,
    afterToolCall: afterToolCall,
    // Смена модели или усилия посреди хода действует со следующего шага
    // (§13.6): идущий запрос не прерывается.
    prepareNextStep: (_) async => session().options.takeStepUpdate(),
    approvalWait: approvalWait,
    logger: logger,
    // Без capability compaction — поведение этапа 2: размер не
    // проверяется, overflow — обычная ошибка шага.
    estimateTokens: compaction ? (c) => session().compaction.estimate(c) : null,
    emergencyCompact: compaction
        ? (cause, cancel) => session().compaction.emergency(cause, cancel)
        : null,
    contextWindowCap: settings.compaction.contextWindowCap,
    // Заполнение контекста для `StepEnded.context` нужно и без
    // автосжатия (add-usage-extension, D5, Q10 (а)); `compactAt` — только
    // при включённой capability `compaction`.
    contextEstimator: (c) => session().compaction.estimate(c),
    compaction: compaction ? settings.compaction : null,
    // Usage детей входит в бюджет хода корня (SUB-11, D36 Т8).
    subagentUsage: subagents == null ? null : () => subagents.childrenUsage,
    onOwnUsage: subagents == null ? null : (own) => subagents.ownUsage = own,
  );
}

/// Результат [RootSessionBuilder._sessionEnv]: окружение и то, что о нём должны
/// знать инструменты `exec`.
typedef _SessionEnv = ({
  ExecutionEnv env,
  List<String> readOnlyRoots,
  bool execOnHost,
});
