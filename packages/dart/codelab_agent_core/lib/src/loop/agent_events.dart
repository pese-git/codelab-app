import 'dart:async';

import '../llm/errors.dart';
import '../llm/messages.dart';
import '../llm/model_ref.dart';
import '../jobs/job_types.dart' show JobSnapshot;
import '../llm/usage.dart';
import '../permissions/modes.dart';
import '../subagents/subagent_model.dart';
import '../tools/pairing.dart';
import '../tools/tasks/task_list.dart';
import '../tools/tool_presentation.dart';
import '../tools/tool_types.dart';
import 'step_result.dart';
import 'turn_budget.dart';
import 'turn_ids.dart';

// События — привычное место импорта идентификаторов; сами типы лежат в листе
// без зависимостей, чтобы не замыкать цикл с субагентами.
export 'turn_ids.dart';

/// Events of a turn (`agent-core-architecture` §5.3): a closed hierarchy;
/// later stages add branches without changing these. The loop waits for
/// every emit (LOOP-2), and [TurnEnded] is the last event of a turn,
/// emitted exactly once (LOOP-1).

sealed class AgentEvent {
  const AgentEvent(this.sessionId);

  final SessionId sessionId;
}

/// Приёмник событий хода; цикл ждёт каждый вызов (LOOP-2).
typedef AgentEventSink = FutureOr<void> Function(AgentEvent event);

/// The first event of a turn.
final class TurnStarted extends AgentEvent {
  TurnStarted(
    super.sessionId, {
    required this.turnId,
    required List<Message> input,
  }) : input = List.unmodifiable(input);

  final TurnId turnId;
  final List<Message> input;
}

/// Before every model request; [stepIndex] starts at 0.
final class StepStarted extends AgentEvent {
  const StepStarted(super.sessionId, {required this.stepIndex});

  final int stepIndex;
}

/// Запрос к модели вот-вот уйдёт: сразу перед вызовом `StreamFunction`.
///
/// Для чего: диагностика и индикатор заполнения окна — оценка payload
/// считается той же функцией окна, что порог сжатия (CMP-6). Синтетический
/// ответ `overflow` проверки перед запросом этого события не даёт: запроса
/// нет.
final class ModelRequested extends AgentEvent {
  const ModelRequested(
    super.sessionId, {
    required this.model,
    required this.estimatedTokens,
    required this.messageCount,
  });

  final ModelRef model;

  /// Оценка payload (§9.3); 0, если у цикла нет оценщика.
  final int estimatedTokens;
  final int messageCount;
}

/// A message entered the transcript: a prompt, the first snapshot of an
/// answer, a tool result or a service message of the loop.
final class MessageStarted extends AgentEvent {
  const MessageStarted(super.sessionId, {required this.message, this.origin});

  final Message message;

  /// A service message of the loop (§5.4.1); `null` — a prompt or an
  /// answer.
  final MessageOrigin? origin;
}

final class MessageDelta extends AgentEvent {
  const MessageDelta(
    super.sessionId, {
    required this.delta,
    required this.partial,
  });

  final String delta;
  final AssistantMessage partial;
}

final class ThoughtDelta extends AgentEvent {
  const ThoughtDelta(
    super.sessionId, {
    required this.delta,
    required this.partial,
  });

  final String delta;
  final AssistantMessage partial;
}

/// The message is complete — the save point of the host.
final class MessageEnded extends AgentEvent {
  const MessageEnded(super.sessionId, {required this.message});

  final Message message;
}

/// A call entered the single execution point.
final class ToolCallStarted extends AgentEvent {
  ToolCallStarted(
    super.sessionId, {
    required this.toolCallId,
    required this.tool,
    required this.kind,
    required this.title,
    required Map<String, Object?> input,
    List<Location> locations = const [],
    this.subagent,
  }) : input = Map.unmodifiable(input),
       locations = List.unmodifiable(locations);

  final String toolCallId, tool, title;
  final ToolKind kind;

  /// Arguments as the model sent them.
  final Map<String, Object?> input;
  final List<Location> locations;

  /// Признак вызова `agent` с первого кадра: id и тип субагента из
  /// `ToolPresentation.subagent` (change `add-subagents-and-tasks`, D28).
  final SubagentCallRef? subagent;
}

/// A partial result through `onUpdate` or `onTerminal`.
final class ToolCallProgress extends AgentEvent {
  ToolCallProgress(
    super.sessionId, {
    required this.toolCallId,
    required List<ToolCallContent> content,
  }) : content = List.unmodifiable(content);

  final String toolCallId;
  final List<ToolCallContent> content;
}

final class ToolCallFinished extends AgentEvent {
  ToolCallFinished(
    super.sessionId, {
    required this.toolCallId,
    required this.outcome,
    required List<ContentBlock> content,
    List<FileDiff> diffs = const [],
    this.interrupted = false,
  }) : content = List.unmodifiable(content),
       diffs = List.unmodifiable(diffs);

  final String toolCallId;
  final ToolOutcome outcome;
  final List<ContentBlock> content;

  /// One per changed file; empty — no edits.
  final List<FileDiff> diffs;

  /// Только у реплея: синтетический результат прерванного вызова (§8.8).
  /// Домен знает четыре исхода, а прерванный вызов показывается как
  /// `failed` с этим признаком — ACP-проекция этапа 4 ставит по нему
  /// `_meta.codelab.outcome: "interrupted"`.
  final bool interrupted;
}

/// The payload of a request needed a pairing repair (§6.3.3).
final class ToolPairingRepaired extends AgentEvent {
  const ToolPairingRepaired(super.sessionId, {required this.report});

  final PairingReport report;
}

/// Заполнение контекста сессии после шага (change `add-usage-extension`, D5).
///
/// Почему в ядре: адаптер токены не оценивает, а оценка с якорем на usage
/// (`agent-core-architecture` §9.3) и порог автосжатия известны только циклу.
///
/// Для чего: клиент показывает «сколько окна занято» и когда сработает
/// сжатие; поле лежит в [StepEnded], а не в `StepResult`, который получает и
/// `prepareNextStep`.
///
/// Как использовать: цикл считает значение сам, если в `AgentLoopConfig`
/// задан `contextEstimator`; потребитель события только читает поля.
final class ContextFill {
  const ContextFill({required this.used, required this.window, this.compactAt});

  /// Оценка токенов контекста после результатов инструментов шага.
  final int used;

  /// Эффективное окно текущей модели цикла (`effectiveContextWindow`, CMP-6).
  final int window;

  /// Порог автосжатия `afterTurn` в токенах; `null` — автосжатие выключено
  /// (`AgentLoopConfig.compaction == null`, Q10 (а)).
  final int? compactAt;
}

final class StepEnded extends AgentEvent {
  const StepEnded(
    super.sessionId, {
    required this.result,
    this.context,
    this.budget,
  });

  /// Прогресс бюджета хода после шага (D8): тем же значением цикл решает
  /// остановку. `null` — событие собрано вне цикла (например, в тестах).
  final BudgetProgress? budget;

  final StepResult result;

  /// Заполнение контекста после шага (D5); `null`, если в конфигурации цикла
  /// нет `contextEstimator`.
  final ContextFill? context;
}

/// Список задач изменился (`agent-core/17-16-task-list.md` §17.16.2; change
/// `add-subagents-and-tasks`, D13): заменяет `PlanUpdated`.
///
/// Почему весь список: ACP `plan` клиент только заменяет, поэтому [items] —
/// список целиком после операции, а [change] — что именно изменилось (запись
/// журнала `task`, TSK-1). Приходит до `ToolCallFinished` вызова, который его
/// вызвал.
final class TaskListChanged extends AgentEvent {
  TaskListChanged(
    super.sessionId, {
    required List<TaskItem> items,
    required this.change,
  }) : items = List.unmodifiable(items);

  final List<TaskItem> items;
  final TaskChange change;
}

/// Ребёнок получил слот, журнал создан, запрос к модели ещё не сделан
/// (`agent-core/17-3-subagents.md` §17.3.2). Событие уровня сессии родителя:
/// `sessionId` — родительский; писатель журнала пишет запись `subagent`
/// со `status: running` (`durable`).
final class SubagentStarted extends AgentEvent {
  const SubagentStarted(
    super.sessionId, {
    required this.subagentId,
    required this.parentToolCallId,
    required this.agent,
    required this.description,
    required this.childSessionId,
    required this.journalPath,
  });

  final SubagentId subagentId;

  /// Вызов `agent` в сессии родителя.
  final String parentToolCallId;

  /// Имя типа (в журнале поле называется `agent`, D28).
  final String agent, description;
  final SessionId childSessionId;

  /// Непрозрачный адрес журнала от `SessionStore.createChild`.
  final String journalPath;
}

/// Смена состояния, шаг или вызов потомка — не чаще `progress_interval`
/// (смена состояния — всегда). В журнал не пишется.
final class SubagentProgress extends AgentEvent {
  const SubagentProgress(super.sessionId, {required this.snapshot});

  final SubagentSnapshot snapshot;
}

/// Итог потомка: отчёт готов, до `ToolCallFinished(agent)` (SUB-10).
///
/// Писатель журнала пишет итоговую запись `subagent` (`durable`). Поля
/// [toolCalls] и [duration] вместе с [usage] — источник
/// `_meta.codelab.subagent.summary` ACP (D24).
final class SubagentFinished extends AgentEvent {
  const SubagentFinished(
    super.sessionId, {
    required this.subagentId,
    required this.parentToolCallId,
    this.agent = '',
    this.description = '',
    required this.status,
    this.failure,
    this.childSessionId,
    this.journalPath,
    this.usage = Usage.zero,
    this.toolCalls = 0,
    this.duration = Duration.zero,
    this.report = '',
    this.reportPreview = '',
    this.budgetExceeded,
    this.truncated = false,
  });

  final SubagentId subagentId;
  final String parentToolCallId, agent, description;
  final SubagentState status;
  final SubagentFailure? failure;

  /// `null` у ребёнка, отменённого в очереди.
  final SessionId? childSessionId;
  final String? journalPath;

  /// Usage и число вызовов вместе с потомками; нули у отменённого в очереди.
  final Usage usage;
  final int toolCalls;
  final Duration duration;

  /// Тело отчёта после усечения, без обёртки (поле `report` записи).
  final String report;

  /// Первые 200 символов отчёта.
  final String reportPreview;

  /// Лимит при `failure == budgetExceeded`.
  final BudgetLimit? budgetExceeded;

  /// Отчёт усечён по `report_max_bytes` или оборван лимитом ответа; писатель
  /// журнала сохраняет признак в итоговой записи `subagent` (D43 п. 5).
  final bool truncated;
}

/// Фоновая задача зарегистрирована в `JobManager`, результат `exec` ещё не
/// отдан модели (`agent-core/17-9-background-commands.md` §17.9.10; design.md
/// change `add-background-jobs`, D13.3).
///
/// Событие уровня сессии: писатель журнала пишет запись `job` со `status:
/// running` (`durable`) раньше `ToolCallFinished(exec)` (JOB-2). Почему
/// менеджер его *ждёт* (`await emit`), а не публикует в поток: иначе `start`
/// не мог бы дождаться записи, и сбой процесса сразу после запуска оставил бы
/// сироту без следа. [processStart] и [host] — от `ProcessProbe` (D13.2); без
/// пробы пусты. Проекция ACP событие не отправляет (D18).
final class JobStarted extends AgentEvent {
  const JobStarted(
    super.sessionId, {
    required this.job,
    required this.maxDuration,
    this.processStart,
    this.host,
    this.ownerPid,
  });

  /// Снимок задачи в момент запуска (`state: running`).
  final JobSnapshot job;

  /// Срок жизни задачи (`maxDurationMs` записи).
  final Duration maxDuration;

  /// Время старта процесса от пробы, целые секунды UTC; `null` — нет пробы,
  /// pid или время недоступно (`procStart` записи).
  final DateTime? processStart;

  /// Имя машины агента от пробы; `null` без пробы.
  final String? host;

  /// Pid процесса агента от пробы (`ownerPid` записи, D13.8, задача 2.4a);
  /// `null` — нет пробы или она не проверяет жизнь процессов (Windows).
  final int? ownerPid;
}

/// Фоновая задача перешла в терминальное состояние (D13.3): писатель
/// пишет итоговую запись `job` (`durable`) раньше постановки уведомления в
/// очередь менеджера, поэтому сбой между ними восстанавливается по записи
/// (D13.7). Последняя запись с данным `jobId` выигрывает. Проекция ACP событие
/// не отправляет (D18).
final class JobSettled extends AgentEvent {
  const JobSettled(
    super.sessionId, {
    required this.job,
    required this.notice,
    this.ownerPid,
  });

  /// Снимок задачи после перехода.
  final JobSnapshot job;

  /// `false` только для остановки моделью (`killedBy: model`): итог ей уже
  /// сообщил `job_kill`; в журнал пишется `notice: false`.
  final bool notice;

  /// Pid процесса агента, только если уведомление встало в очередь его
  /// менеджера (`exited`, `timed_out`): `ownerPid` итоговой записи (D13.8).
  /// У остановки моделью и закрытия сессии — `null`: держать нечего.
  final int? ownerPid;
}

/// Событие потомка, переизлучённое в поток родителя (SUB-24). Обёртка
/// плоская: [event] никогда не `SubagentActivity`. `SessionWriter` и
/// ACP-проекция базового этапа её не пишут и не отправляют.
final class SubagentActivity extends AgentEvent {
  const SubagentActivity(
    super.sessionId, {
    required this.subagentId,
    required this.parentToolCallId,
    required this.path,
    required this.depth,
    required this.event,
  });

  final SubagentId subagentId;

  /// Вызов `agent` в сессии родителя, запустившего потомка.
  final String parentToolCallId;

  /// Предки потомка от глубины 1, без него самого.
  final List<SubagentId> path;
  final int depth;
  final AgentEvent event;
}

/// The mode of the session changed (level of `AgentSession`); it applies
/// from the next tool call.
final class ModeChanged extends AgentEvent {
  const ModeChanged(super.sessionId, {required this.mode, this.changeId});

  final ModeId mode;

  /// Номер смены конфигурации сессии, вызвавшей событие: тот же номер лежит в
  /// `ConfigChangeResult.changeId` вызова `setMode`/`setAgent`. По нему
  /// адаптер сопоставляет эхо с запросом клиента, не держа общего поля на
  /// сессию. `null` — событие без вызова (воспроизведение журнала).
  final int? changeId;
}

enum AgentErrorClass { provider, fallback, compaction, hook, storage }

/// A failure or a retry: provider, fallback, compaction, hook, journal.
final class AgentError extends AgentEvent {
  const AgentError(
    super.sessionId, {
    required this.cls,
    required this.message,
    this.errorClass,
    this.retrying = false,
  });

  final AgentErrorClass cls;

  /// Only with [AgentErrorClass.provider].
  final LlmErrorClass? errorClass;
  final String message;
  final bool retrying;
}

/// Сжатие записано в журнал (§9.8): запись `compaction` пишется до
/// события, событие её подтверждает.
final class ContextCompacted extends AgentEvent {
  const ContextCompacted(
    super.sessionId, {
    required this.tokensBefore,
    required this.tokensAfter,
    this.usage,
    this.model,
  });

  final int tokensBefore, tokensAfter;

  /// Usage вызова суммаризатора (design.md change `add-usage-ledger`, D4).
  /// `null` — у реплея старой записи без `details.usage`. В `TurnEnded.usage`
  /// не входит; учитывается в сумме сессии и в `summaries` журнала.
  final Usage? usage;

  /// Модель ответа суммаризатора, `<provider>/<id>` (D4); `null` вместе с
  /// [usage] у старой записи.
  final String? model;
}

/// Оплаченный вызов суммаризатора, после которого сжатие не записано
/// (CMP-13; design.md change `fix-discarded-compaction-usage`, D2).
///
/// Почему отдельное событие: [ContextCompacted] означает «сжатие записано» и
/// несёт `used = tokensAfter`; у прохода без выигрыша (CMP-10) или устаревшего
/// (CMP-12) записи `compaction` нет, но запрос к модели уже оплачен. Флаг в
/// [ContextCompacted] заставил бы ветвиться всех его потребителей.
///
/// Для чего: хост (мост ACP) добавляет [usage] в сумму сессии, не меняя
/// транскрипт и заполнение контекста. В `TurnEnded.usage` вызов не входит.
///
/// Как использовать: компактор эмитит событие после записи учёта
/// `codelab.compaction_discarded` в журнал; реплей его не даёт — после
/// загрузки сумму даёт свёртка журнала. Потребители, которым учёт не нужен,
/// пропускают ветку.
final class CompactionDiscarded extends AgentEvent {
  const CompactionDiscarded(
    super.sessionId, {
    required this.tokensBefore,
    required this.tokensAfter,
    required this.usage,
    required this.model,
  });

  /// Согласованные оценки прохода (CMP-5, D1 change
  /// `fix-compaction-estimate-and-no-gain`); `tokensAfter >= tokensBefore`
  /// у `no reduction`.
  final int tokensBefore, tokensAfter;

  /// Usage вызова суммаризатора: сумма запросов прохода.
  final Usage usage;

  /// Модель ответа, `<provider>/<id>`, как у [ContextCompacted.model].
  final String model;
}

/// Заголовок сессии записан в журнал (событие уровня `AgentSession`,
/// §8.3, §8.10).
///
/// Почему событие, а не только запись: ACP-проекция этапа 4 отправляет по
/// нему `session_info_update`, а клиенту не нужно читать журнал.
final class SessionTitleChanged extends AgentEvent {
  const SessionTitleChanged(
    super.sessionId, {
    required this.title,
    required this.updatedAt,
    this.source = TitleSource.auto,
  });

  final String title;
  final DateTime updatedAt;

  /// Кто задал заголовок: по умолчанию автоматика (первый ход), `user` —
  /// переименование (`/rename`, `AgentRuntime.renameSession`). Писатель
  /// журнала кладёт значение в поле `source` записи `session_info`.
  final TitleSource source;
}

/// Источник заголовка сессии (`agent-core-architecture` §8.2.4,
/// §17.6.4; SESM-6).
///
/// Почему enum: значение уходит в поле `source` записи `session_info`, а
/// автоматика не должна перезаписывать [user] — закрытый список не даёт
/// опечатки в строке.
enum TitleSource {
  /// Заголовок из слов пользователя первого хода.
  auto,

  /// Заголовок, который пользователь задал сам.
  user,
}

/// Признак архива сессии записан в журнал (событие уровня `AgentSession`;
/// design.md change `add-session-management-actions`, D4).
///
/// Почему событие: у открытой сессии клиент узнаёт о смене архива так же, как
/// о смене заголовка ([SessionTitleChanged]), без чтения журнала. ACP-мост
/// проецирует его в `session_info_update` (задача 6.5 того же change). У не
/// открытой в процессе сессии события нет: значение приходит следующим
/// `session/list`.
final class SessionArchivedChanged extends AgentEvent {
  const SessionArchivedChanged(
    super.sessionId, {
    required this.archived,
    required this.updatedAt,
  });

  final bool archived;
  final DateTime updatedAt;
}

/// Опции сессии, связанные с каталогом моделей, изменились: список моделей
/// после перезагрузки конфигурации или модель сессии после `/model` (событие
/// уровня сессии; design.md changes `add-config-writer-and-reload`, D8,
/// шаг 7б, и `add-agent-builtin-slash-commands`, D6).
///
/// Почему событие без полезной нагрузки: сессия показывает клиенту опцию
/// `model` со всем каталогом, и адаптер ACP строит её из текущего снимка
/// (`config_option_update`, §13.6), а не из списка в событии. После
/// перезагрузки событие получает каждая живая сессия — возвращённая
/// вызывающему до замены каталога и не закрытая; сессия, создаваемая во время
/// замены, получит исправление со следующей перезагрузки (D8, «Создание
/// сессии»). После `/model` оно входит в события хода команды: идёт после
/// записи `model_change`, до сообщения агента и `TurnEnded`.
///
/// Как использовать: подписчик `AgentSession.events` читает опции сессии заново.
/// В журнал событие не пишется.
final class ModelOptionsChanged extends AgentEvent {
  const ModelOptionsChanged(super.sessionId);
}

enum TurnEndReason { completed, maxTokens, refused, cancelled, failed }

/// The last event of a turn.
final class TurnEnded extends AgentEvent {
  const TurnEnded(
    super.sessionId, {
    required this.reason,
    required this.usage,
    this.budgetExceeded,
    this.held,
    this.subagentUsage,
    this.budget,
  });

  /// Итоговый прогресс бюджета хода (D8), включая usage потомков; `null` —
  /// событие собрано вне цикла (отмена, сбой до цикла).
  final BudgetProgress? budget;

  final TurnEndReason reason;

  /// Sum of the steps.
  final Usage usage;
  final BudgetLimit? budgetExceeded;

  /// The final-response hook held the answer (after MVP, §17.12.4).
  final String? held;

  /// Usage детей хода (транзитивно), уже включённый в [usage]; `null` — детей
  /// не было (change `add-subagents-and-tasks`, D36 Т8, SUB-11).
  final Usage? subagentUsage;
}

/// Domain outcome of a call; ACP has no `cancelled` and `rejected` — the
/// projection is in §13.
enum ToolOutcome { completed, failed, cancelled, rejected }

/// Who wrote a service message of the loop (§5.4.1).
sealed class MessageOrigin {
  const MessageOrigin();
}

enum LoopNudgeReason { emptyResponse, deadline }

/// A user message written by the loop, not by a human.
final class LoopNudgeOrigin extends MessageOrigin {
  const LoopNudgeOrigin(this.reason, this.attempt);

  final LoopNudgeReason reason;

  /// Number of the retry, from 1.
  final int attempt;
}

/// Уведомление о завершении фоновой задачи (`add-background-jobs`, D8,
/// JOB-11): сообщение `user`, написанное ядром, а не человеком, поэтому
/// клиенту оно не уходит как `user_message_chunk` (`isUserWords`, S-16).
final class JobNoticeOrigin extends MessageOrigin {
  const JobNoticeOrigin(this.jobId);

  /// Задача, о которой уведомление; пишется в запись как `jobId`.
  final String jobId;
}

/// A synthetic assistant note of the loop.
final class LoopNoteOrigin extends MessageOrigin {
  const LoopNoteOrigin(this.reason);

  final LoopNudgeReason reason;
}
