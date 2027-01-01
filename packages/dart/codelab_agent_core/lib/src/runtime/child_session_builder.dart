import '../cancel/cancel_token.dart';
import '../config/core_config.dart';
import '../env/execution_env.dart';
import '../host/host_profile.dart';
import '../host/services.dart';
import '../llm/messages.dart';
import '../llm/stream_function.dart';
import '../loop/agent.dart';
import '../loop/loop_config.dart';
import '../loop/turn_ids.dart';
import '../permissions/modes.dart';
import '../permissions/policy.dart';
import '../project/project_context.dart';
import '../session/ids.dart';
import '../session/records.dart';
import '../session/session_store.dart';
import '../session/session_writer.dart';
import '../skills/active_skills.dart' as active;
import '../subagents/subagent_manager.dart';
import '../subagents/subagent_tool.dart';
import '../tools/agent_tool.dart';
import '../tools/builtin/exec.dart';
import '../tools/builtin/skill.dart';
import '../tools/executor.dart';
import '../tools/registry.dart';
import '../tools/tasks/task_tools.dart' show TaskUpdateTool;
import '../util/logger.dart';
import 'core_agent_info.dart';
import 'session_mcp_servers.dart';
import 'session_options.dart' show modelChangeRecord;
import 'session_system_prompt.dart';

/// Собирает дочернюю сессию субагента (`agent-core/17-3-subagents.md`
/// §17.3.3; design.md change `add-subagents-and-tasks`, D36 Т2, Т3, Т9, Т10,
/// Т11).
///
/// Почему отдельно от рантайма: ребёнок собирается из снимков корня и не
/// обращается ни к списку сессий, ни к применённой конфигурации. Публичный
/// интерфейс фабрику не получает: её зовёт только `SubagentManager`
/// (`AGENTS.md` §19). Фаз загрузки файлов проекта, навыков и MCP нет:
/// каталог навыков и подключения родителя берутся как есть.
///
/// Для чего: набор инструментов — `selectChildTools` из схем текущего шага
/// родителя; политика — свои режим (`narrow` при каждом решении), общие
/// хранилище решений, правила и защищаемые пути корня, gate из запроса
/// запуска; `ToolServices.tasks` — `SubagentTaskList` над списком корня;
/// журнал — `SessionStore.createChild`. Хуки хоста `extraBeforeToolCall`
/// корня стоят в цикле ребёнка последними (D48 п. 1, ограничение D36 Т2 снято
/// только для `before`-хуков).
///
/// Как использовать: `RootSessionBuilder.build` создаёт экземпляр на каждый
/// запуск ребёнка корнем и зовёт [create]: `settings` — конфигурация корня на
/// этот момент. Внуки собираются тем же экземпляром (D45 Т2).
final class ChildSessionBuilder {
  const ChildSessionBuilder({
    required AgentCoreServices services,
    required HostProfile profile,
    required SessionId rootId,
    required String cwd,
    required StreamFunction stream,
    required CoreConfig settings,
    required PathResolver? pathResolver,
    required SessionMcpServers mcp,
    required ProjectContext? projectContext,
  }) : _services = services,
       _profile = profile,
       _rootId = rootId,
       _cwd = cwd,
       _stream = stream,
       _settings = settings,
       _pathResolver = pathResolver,
       _mcp = mcp,
       _projectContext = projectContext;

  final AgentCoreServices _services;
  final HostProfile _profile;
  final SessionId _rootId;
  final String _cwd;
  final StreamFunction _stream;
  final CoreConfig _settings;
  final PathResolver? _pathResolver;
  final SessionMcpServers _mcp;
  final ProjectContext? _projectContext;

  /// Создаёт журнал, агента и писатель ребёнка по [spec].
  ///
  /// [parentMode] — режим промпта родителя: у внука это режим ребёнка, а не
  /// корня. Если в наборе ребёнка есть `agent`, он получает свой менеджер на
  /// общем дереве слотов и свой `SubagentTool` (D45 Т2).
  Future<ChildSession> create(
    ChildSessionSpec spec, {
    required ModeId parentMode,
  }) async {
    final sub = spec.subagent;
    final childId = newSessionId(_services.clock, _services.ids);
    final logger = BoundLogger(spec.logger, {'session_id': childId.value});
    final header = SessionHeader(
      id: childId,
      cwd: _cwd,
      created: _services.clock.now(),
      agent: coreAgentInfo,
      metadata: {'profile': _profile.name},
      parent: SessionParent(
        sessionId: sub.parentSessionId,
        rootSessionId: _rootId,
        toolCallId: sub.parentToolCallId,
        subagentId: sub.id,
        agent: sub.type.name,
        depth: sub.depth,
      ),
    );
    final journalPath = await _services.sessions.createChild(header);
    late final SessionWriter writer;
    late final Agent agent;
    final skills = spec.skills;
    // Режим промпта — более строгий из режима родителя и типа на момент
    // запуска: промпт стабилен ради кэша, а смена режима родителя посреди
    // работы действует через политику (D36 Т3). У внука `parentMode` — режим
    // промпта ребёнка, а не корня.
    final typeMode = sub.type.mode;
    final mode =
        typeMode != null &&
            (typeMode.softness ?? 99) < (parentMode.softness ?? 99)
        ? typeMode
        : parentMode;
    // Ребёнку с `agent` в наборе — свой менеджер на общем дереве (D45 Т2).
    SubagentManager? nested;
    final rootTool = spec.tools.whereType<SubagentTool>().firstOrNull;
    final nestedParent = spec.parent;
    final tree = spec.tree;
    if (rootTool != null && nestedParent != null && tree != null) {
      nested = SubagentManager(
        tree: tree,
        limits: () => tree.config,
        emit: (event) => agent.emit(event),
        create: (nestedSpec) => create(nestedSpec, parentMode: mode),
        clock: _services.clock,
        logger: logger,
        sessionId: childId,
        rootSessionId: spec.rootSessionId ?? _rootId,
        // Бюджет ребёнка против его usage вместе с внуками, затем цепочка
        // предков (D4, D45 Т5).
        ownBudget: () => spec.budget,
        upstreamBudget: spec.ancestorBudget,
        link: spec.link,
        parent: () => nestedParent.nestedFor(
          tools: () => agent.tools,
          model: () => spec.model,
          mode: spec.mode,
        ),
      );
    }
    final registry = ToolRegistry();
    for (final tool in spec.tools) {
      // Фон — только у корня (JOB-10, D3): `job_*` в набор ребёнка не
      // попадают (`selectChildTools`), а `exec` пересобирается здесь без
      // `run_in_background`.
      registry.register(
        tool is ExecTool && tool.backgroundEnabled
            ? ExecTool(
                readOnlyRoots: tool.readOnlyRoots,
                execInReadOnlyRoots: tool.execInReadOnlyRoots,
              )
            : tool is SubagentTool && nested != null
            ? tool.nested(
                manager: nested,
                parentSessionId: childId,
                logger: logger,
                owner: sub,
              )
            : tool is TaskUpdateTool
            // Детский вариант описания `task_update` (D46, п. 4).
            ? TaskUpdateTool(forSubagent: true)
            : tool is SkillTool && skills != null
            // Свой `SkillTool`: повтор активации считается по журналу ребёнка
            // (D34, «Только задача»); каталог — тот же снимок родителя.
            ? SkillTool(
                skills,
                sessionId: childId,
                activeSkills: () => active.activeSkills(
                  writer.snapshot,
                  skills,
                  _settings.skills,
                ),
              )
            : tool,
      );
    }
    final childPolicy = PermissionPolicy(
      mode: mode,
      gate: spec.gate,
      rules: spec.rules,
      extraDeniedTiers: spec.extraDeniedTiers,
      decisions: spec.decisions,
      logger: logger,
      agentConfigPaths: spec.agentConfigPaths,
      pathResolver: _pathResolver,
      modeOf: spec.mode,
    );
    final toolServices = ToolServices(
      clock: _services.clock,
      logger: logger,
      tasks: spec.tasks,
    );
    agent = Agent(
      config: AgentLoopConfig(
        sessionId: childId,
        model: spec.model,
        stream: _stream,
        executor: ToolCallExecutor(
          registry: registry,
          env: spec.env,
          services: toolServices,
          // Очередь путей корня: правки одного файла родителем и детьми
          // упорядочены (TOOL-7).
          locks: spec.locks,
        ),
        clock: _services.clock,
        ids: _services.ids,
        budget: spec.budget,
        // Хуки хоста корня — последними после политики потомка, как у корня
        // (§10.7, шаг 6; D48 п. 1). Вызов приходит с `id`-цепочкой D8 — тем же,
        // что у запроса разрешения; префикс — отдельное значение
        // `SubagentSpec.sessionChain`, строка id не разбирается (D45 Т3).
        // `extraAfterToolCall` к потомкам не подключаются.
        beforeToolCall: [
          childPolicy.asHook(registry.lookup),
          for (final hook in spec.hostBeforeToolCall)
            _chainedHook(hook, sub.sessionChain),
        ],
        approvalWait: toolServices.approvalWait,
        logger: logger,
        onOwnUsage: (own) {
          spec.onOwnUsage(own);
          nested?.ownUsage = own;
        },
        ancestorBudget: spec.ancestorBudget,
        // Usage внуков входит в `TurnEnded.usage` и бюджет ребёнка (D45 Т5).
        subagentUsage: nested == null ? null : () => nested!.childrenUsage,
      ),
      systemPrompt: composeSessionPrompt(
        services: _services,
        profile: _profile,
        cwd: _cwd,
        mode: mode,
        registry: registry,
        mcp: _mcp,
        projectContext: _projectContext,
        skills: skills,
        skillsCatalogMaxChars: _settings.skills.catalogMaxChars,
        subagent: (name: sub.type.name, body: sub.type.prompt, task: spec.task),
      ),
      tools: registry.tools,
    );
    writer = SessionWriter(
      store: _services.sessions,
      snapshot: SessionSnapshot.empty(header),
      ids: _services.ids,
      clock: _services.clock,
      logger: logger,
      onFailure: (error) => agent.abort(StorageFailure(error)),
    );
    // Писатель ребёнка — первый подписчик его агента (SES-8).
    agent.subscribe(writer.handle);
    await writer.append(
      (id, parent, at) => modelChangeRecord(id, parent, at, spec.model),
    );
    await writer.append(
      (id, parent, at) => ModeChangeRecord(
        id: id,
        parentId: parent,
        timestamp: at,
        modeId: mode.value,
      ),
    );
    return ChildSession(
      id: childId,
      journalPath: journalPath,
      agent: agent,
      subagents: nested,
      close: () async {
        // Внуки останавливаются раньше сессии ребёнка (SUB-6).
        await nested?.closeAll(const ShutdownCancel());
        await agent.waitForIdle();
        await _services.sessions.close(childId);
      },
    );
  }

  /// Оборачивает хук хоста корня для цикла потомка: вызов отдаётся с `id`
  /// `<префикс>/<id>` (D8, D48 п. 1), остальное — как есть.
  static BeforeToolCallHook _chainedHook(
    BeforeToolCallHook hook,
    String prefix,
  ) =>
      (call, args, ctx) => hook(
        ToolCall(
          id: '$prefix/${call.id}',
          name: call.name,
          arguments: call.arguments,
          signature: call.signature,
        ),
        args,
        ctx,
      );
}
