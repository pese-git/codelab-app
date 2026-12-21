/// Проекции журнала: контекст модели, реплей, сводка и ремонт прерванного
/// хода (`agent-core-architecture` §8.3, §8.7, §8.8, §8.10).
///
/// Почему проекции, а не отдельные копии истории: журнал — единственный
/// источник истины (§8.1). Транскрипт `Agent`, события `session/load` и
/// строка списка сессий строятся из него чистыми функциями, поэтому
/// одинаковый снимок всегда даёт одинаковый результат (SES-7).
///
/// Как использовать: сессия вызывает [buildLlmContext] при загрузке и после
/// сжатия, [buildReplay] для `replay()`, [findInterruptedCalls] и
/// [healInterruptedTurn] сразу после открытия журнала; хранилища вызывают
/// [summarize] для списка.
library;

import '../llm/messages.dart';
import '../llm/usage.dart';
import '../loop/agent_events.dart';
import '../permissions/modes.dart';
import '../prompts/prompts.g.dart';
import '../skills/reattach.dart';
import '../skills/skill_catalog.dart';
import '../skills/skills_config.dart';
import '../subagents/subagent_model.dart';
import '../subagents/subagent_report.dart';
import '../tools/fence.dart';
import '../tools/agent_tool.dart';
import '../tools/tasks/task_list.dart';
import '../util/clock.dart';
import '../util/ids.dart';
import '../util/logger.dart';
import 'command_display.dart';
import 'ids.dart';
import 'records.dart';
import 'session_store.dart';
import 'tree.dart';
import 'user_words.dart';

/// Контекст модели из журнала (§8.7).
final class LlmContextProjection {
  LlmContextProjection({
    required List<Message> messages,
    required Map<String, String> config,
    this.model,
    this.modeId,
    this.lastCompaction,
    this.compactionCovered = 0,
  }) : messages = List.unmodifiable(messages),
       config = Map.unmodifiable(config);

  /// То, что уйдёт модели (до `transformContext`).
  final List<Message> messages;

  /// Последняя `model_change` ветки.
  final ModelChangeRecord? model;

  /// Последняя `mode_change` ветки.
  final String? modeId;

  /// Последние `config_change` по `optionId`.
  final Map<String, String> config;
  final CompactionRecord? lastCompaction;

  /// Число начальных сообщений [messages], порождённых последней записью
  /// `compaction` и сохранённой частью до неё: резюме, сообщение навыков (если
  /// есть) и сохранённые сообщения; 0 без сжатия.
  ///
  /// Почему поле: `tokensAfter` записи покрывает ровно эту часть контекста, а
  /// сообщения после записи — хвост. Якорь сжатия (§9.3, design.md change
  /// `anchor-context-estimate-after-compaction`, D1, D4) считает `raw` по
  /// покрытым сообщениям, поэтому границу знает проекция, а не оценщик.
  /// Читает его `compactionAnchorOf`.
  final int compactionCovered;
}

/// Записи активной ветки [path], которые видит модель: последнее сжатие,
/// сохранённая часть до него и всё после (§8.7, CMP-9).
///
/// Почему отдельная функция: контекст модели и `activeSkills` (какие навыки
/// ещё в контексте, design.md change `add-agent-skills`, D15) обязаны резать
/// путь одинаково, иначе повтор активации опирался бы на записи, которых
/// модель уже не видит. [compactionIndex] — индекс последней записи
/// `compaction` в [path] (`-1` — сжатий нет, путь возвращается как есть).
/// Потерянный якорь `firstKeptId` пишет предупреждение и оставляет только
/// записи после сжатия.
({CompactionRecord? compaction, List<SessionRecord> kept}) keptPath(
  List<SessionRecord> path, {
  required int compactionIndex,
  Logger? logger,
}) {
  if (compactionIndex < 0) {
    return (compaction: null, kept: path);
  }
  final compaction = path[compactionIndex] as CompactionRecord;
  final firstKept = path.indexWhere((r) => r.id == compaction.firstKeptId);
  // Прошлые записи compaction внутри сохранённой части заменены последним
  // резюме: оно обновляет их (CMP-9), повторять их не нужно.
  final before = firstKept >= 0 && firstKept < compactionIndex
      ? [
          for (final r in path.sublist(firstKept, compactionIndex))
            if (r is! CompactionRecord) r,
        ]
      : const <SessionRecord>[];
  if (firstKept < 0) {
    logger?.log(
      LogLevel.warning,
      'session.compaction.lost_anchor',
      fields: {'first_kept_id': compaction.firstKeptId},
    );
  }
  return (
    compaction: compaction,
    kept: [compaction, ...before, ...path.sublist(compactionIndex + 1)],
  );
}

/// Индекс последней записи `compaction` в [path] или `-1`.
int lastCompactionIndex(List<SessionRecord> path) =>
    path.lastIndexWhere((r) => r is CompactionRecord);

/// Сообщения активной ветки для модели (§8.7).
///
/// После последнего сжатия записи до `firstKeptId` заменяются резюме.
/// Usage ответов до сжатия в проекции обнуляется: оценка токенов (§9.3)
/// якорится на usage последнего ответа, а ответы до сжатия несут размер
/// несжатого контекста — без обнуления сжатие запускалось бы снова и снова.
/// Ремонт парности здесь не делается: он применяется только к payload
/// запроса (§6.3).
///
/// [skillCatalog] и [skillsConfig] включают приложение навыков после резюме
/// (design.md change `add-agent-skills`, D15, D20): одно сообщение
/// пользователя с блоками навыков из `compaction.skills`, производное и в
/// журнал не пишется. `skillCatalog == null` — приложения нет, проекция
/// побайтово прежняя. Расхождение отпечатка пишет предупреждение
/// `skills.reattach.changed` в [logger].
LlmContextProjection buildLlmContext(
  SessionSnapshot snapshot, {
  Logger? logger,
  SkillCatalog? skillCatalog,
  SkillsConfig skillsConfig = const SkillsConfig(),
}) {
  final path = pathToLeaf(snapshot, logger: logger);
  ModelChangeRecord? model;
  String? modeId;
  final config = <String, String>{};
  var compactionIndex = -1;
  for (final (i, record) in path.indexed) {
    switch (record) {
      case ModelChangeRecord():
        model = record;
      case ModeChangeRecord(modeId: final mode):
        modeId = mode;
      case ConfigChangeRecord(:final optionId, :final value):
        config[optionId] = value;
      case CompactionRecord():
        compactionIndex = i;
      default:
        break;
    }
  }
  final (:compaction, :kept) = keptPath(
    path,
    compactionIndex: compactionIndex,
    logger: logger,
  );
  final position = {for (final (i, r) in path.indexed) r.id: i};
  final messages = <Message>[];
  // Записи `kept` после сжатия — хвост; всё до него покрыто `tokensAfter`
  // (D1): резюме с навыками и сохранённая часть.
  final coveredRecords = compaction == null
      ? 0
      : kept.length - (path.length - compactionIndex - 1);
  var covered = 0;
  for (final (index, record) in kept.indexed) {
    if (index == coveredRecords) {
      covered = messages.length;
    }
    switch (record) {
      case MessageRecord(:final message):
        messages.add(
          message is AssistantMessage && position[record.id]! < compactionIndex
              ? message.copyWith(usage: Usage.zero)
              : message,
        );
      case CompactionRecord(
        :final summary,
        :final timestamp,
        skills: final recorded,
      ):
        messages.add(
          UserMessage([
            TextContent(
              Prompts.compactionSummaryWrapper.render({'summary': summary}),
            ),
          ], timestamp: timestamp),
        );
        if (skillCatalog != null && recorded != null) {
          final result = reattachSkills(recorded, skillCatalog, skillsConfig);
          for (final skill in result.attached) {
            if (skill.fingerprintChanged) {
              logger?.log(
                LogLevel.warning,
                'skills.reattach.changed',
                fields: {
                  'session_id': snapshot.header.id.value,
                  'name': skill.skill.name,
                },
              );
            }
          }
          if (result.attached.isNotEmpty) {
            messages.add(
              UserMessage([
                TextContent(renderReattachedMessage(result)),
              ], timestamp: timestamp),
            );
          }
        }
      default:
        break;
    }
  }
  if (coveredRecords > 0 && coveredRecords == kept.length) {
    covered = messages.length;
  }
  return LlmContextProjection(
    messages: messages,
    config: config,
    model: model,
    modeId: modeId,
    lastCompaction: compaction,
    compactionCovered: covered,
  );
}

/// События журнала активной ветки для `session/load` (design.md, D4).
///
/// Служебные user-сообщения (подсказки цикла и прочие без слов
/// пользователя) пропускаются: клиент не должен показывать их репликой
/// человека. Записи до сжатия реплей показывает — журнал их хранит.
List<AgentEvent> buildReplay(SessionSnapshot snapshot, {Logger? logger}) {
  final session = snapshot.header.id;
  final calls = <String, ToolCall>{};
  final events = <AgentEvent>[];
  final path = pathToLeaf(snapshot, logger: logger);
  // Последняя запись `subagent` по вызову `agent`: из неё реплей берёт id и
  // тип (первый кадр, D28) и итог (D24).
  final children = <String, SubagentRecord>{
    for (final record in path)
      if (record is SubagentRecord) record.toolCallId: record,
  };
  for (final record in path) {
    switch (record) {
      case MessageRecord(message: final ToolResultMessage result):
        final call = calls[result.toolCallId];
        final meta = record.toolMeta;
        final child = result.toolName == 'agent'
            ? children[result.toolCallId]
            : null;
        events.add(
          ToolCallStarted(
            session,
            toolCallId: result.toolCallId,
            tool: result.toolName,
            kind: meta?.kind ?? ToolKind.other,
            title: meta?.title ?? result.toolName,
            input: call?.arguments ?? const {},
            locations: meta?.locations ?? const [],
            subagent: child == null
                ? null
                : SubagentCallRef(id: child.subagentId, type: child.agent),
          ),
        );
        if (child != null && child.status != 'running') {
          final failure = parseFailure(child.failure);
          events.add(
            SubagentFinished(
              session,
              subagentId: child.subagentId,
              parentToolCallId: child.toolCallId,
              agent: child.agent,
              description: child.description,
              status: switch (child.status) {
                'completed' => SubagentState.completed,
                'cancelled' => SubagentState.cancelled,
                _ => SubagentState.failed,
              },
              failure: failure.failure,
              budgetExceeded: failure.limit,
              usage: child.usage ?? Usage.zero,
              toolCalls: child.toolCalls ?? 0,
              duration: Duration(milliseconds: child.durationMs ?? 0),
              report: child.report ?? '',
            ),
          );
        }
        events.add(
          ToolCallFinished(
            session,
            toolCallId: result.toolCallId,
            outcome: _outcome(record.outcome, result),
            content: result.content,
            diffs: [?record.diff],
            interrupted: record.outcome == 'interrupted',
          ),
        );
      case MessageRecord(:final message):
        if (message is UserMessage && !isUserWords(record, logger: logger)) {
          continue;
        }
        if (message is AssistantMessage) {
          for (final call in message.toolCalls) {
            calls[call.id] = call;
          }
        }
        // Развёрнутая команда показывается тем, что набрал пользователь:
        // `/<name> <args>` вместо тела шаблона. Неизвестный источник не
        // трогаем, его развёртку знает только его автор (agent-sessions «Поле
        // записи command»).
        final shown = switch (record.command) {
          final command? when command.showsTyped && message is UserMessage =>
            UserMessage([
              TextContent(command.displayText),
              ...message.content.skip(1),
            ], timestamp: message.timestamp),
          _ => message,
        };
        events
          ..add(MessageStarted(session, message: shown))
          ..add(MessageEnded(session, message: shown));
      case ModeChangeRecord(:final modeId):
        if (ModeId.values.where((m) => m.value == modeId).firstOrNull
            case final mode?) {
          events.add(ModeChanged(session, mode: mode));
        }
      case CompactionRecord(
        :final tokensBefore,
        :final tokensAfter,
        :final details,
      ):
        // Usage и модель суммаризатора — из `details` (design.md change
        // `add-usage-ledger`, D4); у старой записи без них — `null`.
        final usage = details?['usage'];
        final model = details?['summaryModel'];
        events.add(
          ContextCompacted(
            session,
            tokensBefore: tokensBefore,
            tokensAfter: tokensAfter,
            usage: usage is Map<String, Object?> ? Usage.fromJson(usage) : null,
            model: model is String ? model : null,
          ),
        );
      case SessionInfoRecord(
            title: final title?,
            :final timestamp,
            :final source,
          )
          when title.isNotEmpty:
        events.add(
          SessionTitleChanged(
            session,
            title: title,
            updatedAt: timestamp,
            // Пользовательский заголовок реплеится как `user`; отсутствующее
            // или неизвестное поле — автоматика (SESM-6).
            source: source == TitleSource.user.name
                ? TitleSource.user
                : TitleSource.auto,
          ),
        );
      default:
        break;
    }
  }
  // Реплей плана (`agent-core/17-16-task-list.md` §17.16.6): после истории
  // уходит один снимок списка активной ветки, если список непуст или в ветке
  // была хоть одна запись task/plan — иначе клиент, продолжающий показывать
  // прежний список, не узнал бы, что он опустел. Это не операция модели:
  // `op: restore`, журнал его не пишет.
  final state = buildTaskList(snapshot, logger: logger);
  if (state.items.isNotEmpty ||
      path.any((r) => r is TaskRecord || r is PlanRecord)) {
    events.add(
      TaskListChanged(
        session,
        items: state.items,
        change: TaskChange(
          op: TaskChange.restoreOp,
          actor: const MainActor(),
          changed: state.items,
          deleted: const [],
        ),
      ),
    );
  }
  return events;
}

/// Список задач и счётчик id из журнала (`agent-core/17-16-task-list.md`
/// §17.16.6; change `add-subagents-and-tasks`, D12, D29).
///
/// Почему чистая функция над снимком: список выводится из журнала
/// детерминированно, поэтому после `session/load` и смены ветки он равен
/// списку до закрытия (TSK-6, TSK-7), а восстановление ничего не пишет.
///
/// Что считается: `items` — свёртка записей **активной ветки** по порядку
/// (`task` вставляет или заменяет пункты и убирает `deleted`; запись `plan`
/// старого формата заменяет весь список пунктами «1»…«n» с `owner: main`);
/// `nextId` — максимум id, выданных во **всём журнале** (все ветки: `items` и
/// `deleted` записей `task`, число entries записей `plan`), плюс 1. Счётчик
/// по одной ветке выдал бы снова id, занятый на покинутой ветке (TSK-3).
({List<TaskItem> items, int nextId}) buildTaskList(
  SessionSnapshot snapshot, {
  Logger? logger,
}) {
  // Dart-словарь хранит порядок вставки: замена пункта оставляет его место.
  final items = <TaskId, TaskItem>{};
  for (final record in pathToLeaf(snapshot, logger: logger)) {
    switch (record) {
      case TaskRecord(items: final changed, :final deleted):
        for (final item in changed) {
          items[item.id] = item;
        }
        deleted.forEach(items.remove);
      case PlanRecord(:final entries):
        items.clear();
        for (final (i, entry) in entries.indexed) {
          items['${i + 1}'] = TaskItem(
            id: '${i + 1}',
            subject: entry.content,
            status: entry.status,
            priority: entry.priority,
          );
        }
      default:
        break;
    }
  }
  var issued = 0;
  void note(TaskId id) {
    final n = int.tryParse(id);
    if (n != null && n > issued) {
      issued = n;
    }
  }

  for (final record in snapshot.records) {
    switch (record) {
      case TaskRecord(items: final changed, :final deleted):
        changed.map((i) => i.id).forEach(note);
        deleted.forEach(note);
      case PlanRecord(:final entries):
        if (entries.length > issued) {
          issued = entries.length;
        }
      default:
        break;
    }
  }
  return (items: List.unmodifiable(items.values), nextId: issued + 1);
}

ToolOutcome _outcome(String? outcome, ToolResultMessage result) =>
    switch (outcome) {
      'completed' => ToolOutcome.completed,
      'cancelled' => ToolOutcome.cancelled,
      'rejected' => ToolOutcome.rejected,
      'failed' || 'interrupted' => ToolOutcome.failed,
      _ => result.isError ? ToolOutcome.failed : ToolOutcome.completed,
    };

/// Текст синтетического результата прерванного вызова (§8.8).
const interruptedResultText =
    'Tool call was interrupted: the agent process stopped before the result '
    'was recorded. The tool may have partially run. Check the current state '
    '(for example, re-read the file) before retrying.';

/// Вызовы последнего ответа ветки без результата (§8.8, шаг 1).
List<ToolCall> findInterruptedCalls(SessionSnapshot snapshot) {
  final path = pathToLeaf(snapshot);
  final last = path.lastIndexWhere(
    (r) => r is MessageRecord && r.message is AssistantMessage,
  );
  if (last < 0) {
    return const [];
  }
  final answer = (path[last] as MessageRecord).message as AssistantMessage;
  final answered = {
    for (final record in path.skip(last + 1))
      if (record case MessageRecord(message: final ToolResultMessage result))
        result.toolCallId,
  };
  return [
    for (final call in answer.toolCalls)
      if (!answered.contains(call.id)) call,
  ];
}

/// Синтетические результаты `interrupted` для вызовов без результата
/// (§8.8, шаг 2; SES-10).
///
/// Почему не повтор: `exec` или `write` могли быть неидемпотентны;
/// повторить `git push` после сбоя опаснее, чем потерять шаг. Модель
/// получает честный результат и решает сама.
///
/// Записи идут цепочкой от листа снимка; [meta] — заголовки вызовов,
/// которые сессия получила от `present()`; без него — имя инструмента.
List<MessageRecord> healInterruptedTurn(
  SessionSnapshot snapshot,
  IdGenerator ids,
  Clock clock, {
  Map<String, ToolMeta> meta = const {},
}) {
  final taken = {...snapshot.byId.keys};
  var parent = snapshot.leafId;
  final now = clock.now();
  final healed = <MessageRecord>[];
  for (final call in findInterruptedCalls(snapshot)) {
    final id = newRecordId(ids, taken.contains);
    taken.add(id);
    // Вызов `agent` с итоговой записью `subagent`: сбой случился между
    // записью итога и записью результата — отчёт не теряется, вызов не
    // повторяется (S-13; `17-3-subagents.md` §17.3.6, «Прерывание»).
    final done = call.name == 'agent'
        ? _lastSubagentRecord(snapshot, call.id)
        : null;
    final finished = done != null && done.status != 'running';
    final isFailure = finished && done.status != 'completed';
    healed.add(
      MessageRecord(
        id: id,
        parentId: parent,
        timestamp: now,
        outcome: finished
            ? switch (done.status) {
                'completed' => 'completed',
                'cancelled' => 'cancelled',
                _ => 'failed',
              }
            : 'interrupted',
        toolMeta:
            meta[call.id] ?? ToolMeta(title: call.name, kind: ToolKind.other),
        message: ToolResultMessage(
          toolCallId: call.id,
          toolName: call.name,
          content: [
            TextContent(
              finished
                  ? fenceUntrusted(
                      wrapSubagentReport(_reportOf(done), withSteps: false),
                      source: 'agent',
                    )
                  : interruptedResultText,
            ),
          ],
          isError: finished ? isFailure : true,
          timestamp: now,
        ),
      ),
    );
    parent = id;
  }
  return healed;
}

/// Последняя запись `subagent` активной ветки для вызова [toolCallId].
SubagentRecord? _lastSubagentRecord(
  SessionSnapshot snapshot,
  String toolCallId,
) {
  SubagentRecord? last;
  for (final record in pathToLeaf(snapshot)) {
    if (record is SubagentRecord && record.toolCallId == toolCallId) {
      last = record;
    }
  }
  return last;
}

/// Отчёт, восстановленный из итоговой записи `subagent`.
SubagentReport _reportOf(SubagentRecord record) {
  final failure = parseFailure(record.failure);
  return SubagentReport(
    id: record.subagentId,
    agent: record.agent,
    status: switch (record.status) {
      'completed' => SubagentState.completed,
      'cancelled' => SubagentState.cancelled,
      _ => SubagentState.failed,
    },
    failure: failure.failure,
    budgetExceeded: failure.limit,
    text: record.report ?? '',
    truncated: record.truncated,
    toolCalls: record.toolCalls ?? 0,
    usage: record.usage ?? Usage.zero,
    duration: Duration(milliseconds: record.durationMs ?? 0),
  );
}

/// Записи `subagent{status: failed, failure: interrupted}` для вызовов
/// `agent` без результата, чья последняя запись — `running` (S-13).
///
/// Ребёнок после сбоя не перезапускается: журнал честно фиксирует, что он
/// прерван. Записи — шаблоны без `id`, родителя и времени: вызывающий вызывает
/// функцию до [healInterruptedTurn] и дописывает их после синтетических
/// результатов через `SessionWriter.append`; рекурсивное лечение журнала самого ребёнка —
/// задача 4.4.
List<SubagentRecord> interruptedSubagentRecords(SessionSnapshot snapshot) {
  final out = <SubagentRecord>[];
  for (final call in findInterruptedCalls(snapshot)) {
    final last = call.name == 'agent'
        ? _lastSubagentRecord(snapshot, call.id)
        : null;
    if (last == null || last.status != 'running') {
      continue;
    }
    out.add(
      SubagentRecord(
        id: '',
        parentId: null,
        timestamp: DateTime.fromMillisecondsSinceEpoch(0),
        subagentId: last.subagentId,
        toolCallId: last.toolCallId,
        agent: last.agent,
        description: last.description,
        childSessionId: last.childSessionId,
        journal: last.journal,
        status: 'failed',
        failure: 'interrupted',
      ),
    );
  }
  return out;
}
