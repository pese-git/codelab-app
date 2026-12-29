import '../cancel/cancel_token.dart';
import '../env/execution_env.dart';
import '../host/services.dart';
import '../jobs/job_manager.dart';
import '../jobs/job_recovery.dart';
import '../llm/messages.dart';
import '../loop/turn_ids.dart';
import '../session/projections.dart';
import '../session/records.dart';
import '../session/session_writer.dart';
import '../subagents/subagent_tool.dart';
import '../tools/agent_tool.dart';
import '../tools/registry.dart';
import '../util/logger.dart';

/// Приводит журнал загруженной сессии в порядок после сбоя процесса:
/// прерванный ход, журналы субагентов и фоновые задачи.
///
/// Почему отдельный класс: восстановление работает один раз, до выдачи сессии
/// и первого хода, и не зависит от состояния хода, модели и режима.
///
/// Для чего: дописывает в журнал итоги того, что сбой оборвал, и завершает
/// опознанные процессы-сироты фоновых задач (D13). Ничего не перезапускает
/// (SES-10, SUB-9). Что считать прерванным, решают чистые функции
/// `projections.dart`; сирот опознаёт и завершает `job_recovery.dart`.
///
/// Как использовать: `AgentRuntimeImpl.loadSession` зовёт [heal], затем
/// [recoverJobs] — до чтения истории, иначе проекция не увидит дописанных
/// записей. Сбой записи в журнал корня выходит наружу и отменяет открытие.
final class SessionRecovery {
  /// [writer] — писатель журнала корня; [registry], [env] и [tools] нужны
  /// только для заголовков прерванных вызовов. [jobs] — `null`, если фоновый
  /// режим сессии выключен.
  SessionRecovery({
    required SessionId sessionId,
    required SessionWriter writer,
    required AgentCoreServices services,
    required ToolRegistry registry,
    required ExecutionEnv env,
    required ToolServices tools,
    required JobManager? jobs,
    required Logger logger,
  }) : _sessionId = sessionId,
       _writer = writer,
       _services = services,
       _registry = registry,
       _env = env,
       _tools = tools,
       _jobs = jobs,
       _logger = logger;

  /// Предел глубины лечения: `subagents.max_depth` не больше 3 (D3), журнал
  /// глубже — подложенный.
  static const _maxHealDepth = 3;

  final SessionId _sessionId;
  final SessionWriter _writer;
  final AgentCoreServices _services;
  final ToolRegistry _registry;
  final ExecutionEnv _env;
  final ToolServices _tools;
  final JobManager? _jobs;
  final Logger _logger;

  /// Синтетические результаты прерванных вызовов — сразу после открытия, до
  /// реплея и нового шага (§8.8, SES-10).
  Future<void> heal() async {
    final snapshot = _writer.snapshot;
    final meta = <String, ToolMeta>{
      for (final call in findInterruptedCalls(snapshot))
        call.id: await _describe(call),
    };
    final interruptedChildren = interruptedSubagentRecords(snapshot);
    final healed = healInterruptedTurn(
      snapshot,
      _services.ids,
      _services.clock,
      meta: meta,
    );
    for (final record in healed) {
      await _writer.appendBuilt(record, durable: true);
    }
    // Прерванные дети не перезапускаются: журнал фиксирует `failed` с
    // `interrupted` (S-13, SUB-9).
    for (final template in interruptedChildren) {
      await _writer.append(template.placed, durable: true);
    }
    // Журналы самих потомков лечатся рекурсивно, включая ребёнка глубины 1
    // (D45 Т7): иначе его прерванные вызовы остались бы без результатов.
    final visited = <String>{};
    for (final template in interruptedChildren) {
      await _healChild(
        template,
        healer: _sessionId,
        depth: 1,
        visited: visited,
      );
    }
  }

  /// Восстановление фоновых задач после сбоя (`agent-sessions`
  /// «Восстановление фоновых задач после сбоя»; design.md change
  /// `add-background-jobs`, D13.5–D13.7): сироты опознаются и завершаются
  /// пробой, для каждой дописывается `interrupted` с исходом, затем
  /// ожидающие уведомления журнала встают в очередь менеджера (если он есть;
  /// иначе остаются ожидающими в журнале до открытия с фоновым режимом).
  /// Вызывается один раз из `loadSession` после [heal].
  ///
  /// Задачи и уведомления живого владельца (`ownerPid`, D13.8) не трогаются:
  /// лог `job.recovery action: owner_alive` без pid, записи нет.
  Future<void> recoverJobs({required bool ownerSessionOpen}) async {
    final probe = _services.processProbe;
    final owner = OwnerLiveness(
      probe: probe,
      ownerSessionOpen: () => ownerSessionOpen,
      clock: _services.clock,
    );
    final result = await recoverOrphans(
      snapshot: _writer.snapshot,
      probe: probe,
      owner: owner,
      clock: _services.clock,
      logger: _logger,
    );
    final recovered = result.jobs;
    if (result.skipped > 0) {
      // Один лог на открытие, без `job_id` и полей записей (D13.9, мера 8).
      _logger.log(
        LogLevel.warning,
        'job.recovery_skipped',
        fields: {
          'session_id': _sessionId.value,
          'skipped': result.skipped,
          'limit': recoveryMaxRecords,
          'owner_limit': recoveryMaxOwners,
        },
      );
    }
    for (final job in recovered) {
      final outcome = job.outcome;
      if (outcome == null) {
        _logger.log(
          LogLevel.info,
          'job.recovery',
          fields: {
            'session_id': _sessionId.value,
            'job_id': job.running.jobId,
            'action': 'owner_alive',
          },
        );
        continue;
      }
      await _writer.append(
        (rid, parent, at) => interruptedRecord(
          job.running,
          outcome,
          id: rid,
          parentId: parent,
          timestamp: at,
          // Владелец уведомления — мы, если его примет наш менеджер (D13.8).
          ownerPid: _jobs == null ? null : probe?.pid,
          pidConfirmed: job.pidConfirmed,
        ),
        durable: true,
      );
      // Без команды, `cwd` и `pid` (D9, D13.6).
      _logger.log(
        LogLevel.info,
        'job.recovery',
        fields: {
          'session_id': _sessionId.value,
          'job_id': job.running.jobId,
          'action': outcome.wire,
        },
      );
    }
    final jobs = _jobs;
    if (jobs == null) return;
    final snapshot = _writer.snapshot;
    jobs.restoreFromJournal(
      knownIds: knownJobIds(snapshot),
      notices: await pendingJobNotices(
        snapshot,
        owner: owner,
        // Записи этого открытия проверку владельца не проходят (D13.7).
        recoveredJobIds: {
          for (final job in recovered)
            if (job.outcome != null) job.running.jobId,
        },
      ),
    );
  }

  /// Лечит журнал потомка по записи [template] и, рекурсивно, журналы его
  /// детей в статусе `running` (`agent-core/17-3-subagents.md` §17.3.6;
  /// design.md change `add-subagents-and-tasks`, D45 Т7, D46, п. 5).
  ///
  /// Почему ошибка не пробрасывается: потерять лечение журнала потомка лучше,
  /// чем доступ к сессии пользователя; ошибка не теряется — лог
  /// `subagent.heal_failed` (`session_id` — сессия, лечившая запись,
  /// `subagent_id`, `error_class`; без пути и текста), остальные записи и
  /// открытие корня продолжаются.
  Future<void> _healChild(
    SubagentRecord template, {
    required SessionId healer,
    required int depth,
    required Set<String> visited,
  }) async {
    final journal = template.journal;
    // Журнал лечится не больше раза и не глубже предела: ссылки берутся из
    // данных на диске, цикл или цепочка не должны зациклить открытие сессии.
    if (journal == null || depth > _maxHealDepth) {
      _logHealFailed(
        healer,
        template,
        journal == null ? 'MissingJournal' : 'DepthLimit',
      );
      return;
    }
    if (!visited.add(journal)) {
      return;
    }
    try {
      final snapshot = await _services.sessions.openChild(
        journal,
        rootSessionId: _sessionId,
      );
      final childId = snapshot.header.id;
      final writer = SessionWriter(
        store: _services.sessions,
        snapshot: snapshot,
        ids: _services.ids,
        clock: _services.clock,
        logger: _logger,
        onFailure: (_) {},
      );
      try {
        final meta = <String, ToolMeta>{
          for (final call in findInterruptedCalls(snapshot))
            call.id: await _describe(call),
        };
        final running = interruptedSubagentRecords(snapshot);
        for (final record in healInterruptedTurn(
          snapshot,
          _services.ids,
          _services.clock,
          meta: meta,
        )) {
          await writer.appendBuilt(record, durable: true);
        }
        for (final grand in running) {
          await writer.append(grand.placed, durable: true);
        }
        await _services.sessions.flush(childId);
        for (final grand in running) {
          await _healChild(
            grand,
            healer: childId,
            depth: depth + 1,
            visited: visited,
          );
        }
      } finally {
        await _services.sessions.close(childId);
      }
    } on Object catch (error) {
      _logHealFailed(healer, template, error.runtimeType.toString());
    }
  }

  /// `subagent.heal_failed` — без `error` и стека: текст исключения хранилища
  /// содержит путь журнала (D46, п. 5).
  void _logHealFailed(
    SessionId healer,
    SubagentRecord template,
    String errorClass,
  ) => _logger.log(
    LogLevel.warning,
    'subagent.heal_failed',
    fields: {
      'session_id': healer.value,
      'subagent_id': template.subagentId,
      'error_class': errorClass,
    },
  );

  /// Заголовок прерванного вызова — тот же `present()`, что дал бы
  /// `ToolCallStarted`; без инструмента или при ошибке — его имя.
  Future<ToolMeta> _describe(ToolCall call) async {
    final tool = _registry.lookup(call.name);
    if (tool == null) {
      return ToolMeta(title: call.name, kind: ToolKind.other);
    }
    if (tool is SubagentTool) {
      // Заголовок без резерва id: лечение не должно расходовать id (D36 Т6).
      return ToolMeta(title: tool.titleOf(call.arguments), kind: tool.kind);
    }
    try {
      final presented = await tool.present(
        call.arguments,
        ToolContext(
          env: _env,
          cancel: CancelTokenSource().token,
          onUpdate: (_) {},
          toolCallId: call.id,
          services: _tools,
        ),
      );
      return ToolMeta(
        title: presented.title,
        kind: tool.kind,
        locations: presented.locations,
      );
    } on Object {
      return ToolMeta(title: call.name, kind: tool.kind);
    }
  }
}
