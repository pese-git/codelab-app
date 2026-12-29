import '../commands/expand_command.dart' show CommandRef;
import '../env/background_shell.dart' show BackgroundEnvKind;
import '../jobs/job_types.dart';
import '../llm/messages.dart';
import '../loop/agent_events.dart';
import '../subagents/subagent_report.dart' show failureWire;
import '../tools/agent_tool.dart';
import '../tools/tasks/task_list.dart';
import '../util/clock.dart';
import '../util/ids.dart';
import '../util/logger.dart';
import 'ids.dart';
import 'records.dart';
import 'session_store.dart';
import 'tree.dart';
import 'user_words.dart';

/// В журнале есть пользовательский заголовок (`session_info` с `source:
/// "user"` и непустым `title`) на активной ветке (SESM-6).
bool hasUserTitle(SessionSnapshot snapshot) => pathToLeaf(snapshot).any(
  (r) => r is SessionInfoRecord && r.source == 'user' && (r.title ?? '') != '',
);

/// Собирает запись по выданным писателем id, родителю и времени.
typedef RecordBuilder<R extends SessionRecord> =
    R Function(String id, String? parentId, DateTime timestamp);

/// Писатель журнала одной сессии (`agent-core-architecture` §8.3).
///
/// Почему подписчик, а не вызовы из цикла: цикл только эмитит события и не
/// знает о хранилище (LOOP-6, «хост сохраняет, цикл эмитит»). Писатель
/// стоит первым подписчиком `Agent`, а цикл ждёт каждого `emit` (LOOP-2),
/// поэтому сообщение записано до следующего действия цикла (SES-8).
///
/// Для чего: держит текущий лист и снимок журнала в памяти, выдаёт id
/// записей, проставляет `parentId` и время и пишет записи по таблице §8.3.
/// Результат инструмента пишется с `durable` (SES-9), конец хода — сброс.
///
/// Очередь записей (SES-16, `agent-core-architecture` §8.5, change
/// `fix-config-change-during-background-compaction`, D1). Почему: запись
/// ждёт хранилища, а родитель берётся из листа снимка; две одновременные
/// записи (смена режима во время хода или сжатия) получали бы один и тот же
/// родитель, и вторая уходила на боковую ветку, невидимую для
/// `buildLlmContext`. Поэтому [append], [appendBuilt], [appendWith] и записи
/// из [handle] встают в одну цепочку: родитель, id и время вычисляются, когда
/// до записи дошла очередь, то есть после всех предыдущих. Сбой одной записи
/// уходит её вызывающему и очередь не останавливает.
///
/// Как использовать: сессия создаёт писателя над снимком (новым или
/// открытым), вызывает [handle] для каждого события и [append] — для своих
/// записей (`model_change`, синтетические результаты); компактор пишет
/// запись сжатия через [appendWith]. Ошибка записи [handle] не бросается
/// наружу: писатель логирует `session.append.failed`, зовёт [onFailure] и до
/// конца хода больше ничего не пишет. Построители внутри очереди не должны
/// вызывать писателя: очередь ждала бы сама себя.
final class SessionWriter {
  SessionWriter({
    required SessionStore store,
    required SessionSnapshot snapshot,
    required IdGenerator ids,
    required Clock clock,
    required Logger logger,
    required void Function(Object error) onFailure,
  }) : _store = store,
       _snapshot = snapshot,
       _ids = ids,
       _clock = clock,
       _logger = logger,
       _onFailure = onFailure;

  final SessionStore _store;
  final IdGenerator _ids;
  final Clock _clock;
  final Logger _logger;
  final void Function(Object error) _onFailure;
  SessionSnapshot _snapshot;

  /// Служебные сообщения: `origin` приходит в `MessageStarted`, а запись
  /// пишется на `MessageEnded` того же сообщения.
  final _origins = Expando<MessageOrigin>();

  /// Исходные команды развёрнутых сообщений: сессия помечает сообщение до
  /// хода, запись пишется на `MessageEnded` того же объекта (design.md change
  /// `add-agent-project-files`, D8).
  final _commands = Expando<CommandRef>();
  final _meta = <String, ToolMeta>{};

  /// `JobStarted` задач этой сессии: итоговая запись `job` повторяет их
  /// неизменяемые поля (`procStart`, `host`, `maxDurationMs`), которых нет в
  /// снимке `JobSettled` (design.md change `add-background-jobs`, D13.4).
  final _jobStarts = <String, JobStarted>{};
  final _finished = <String, ToolCallFinished>{};

  /// Ход, запись которого не удалась: до следующего `TurnStarted` писатель
  /// молчит, иначе в журнале появились бы записи с пропуском посередине.
  ///
  /// Предел для записей `job` (design.md change `add-background-jobs`, D13.3):
  /// в этом окне они тоже пропускаются, задача работает, а её `running` или
  /// итог в журнал не попадает. Пропуск не молчаливый: на каждое событие
  /// `JobStarted`/`JobSettled` — лог `job.record_skipped`. Обход `_failed` для
  /// `job` отвергнут: запись легла бы на лист после пропущенных сообщений
  /// хода, а цепочка `parentId` описывает именно этот порядок.
  var _failed = false;

  SessionId get _id => _snapshot.header.id;

  /// Запоминает, что [message] получено разворачиванием [command]: его запись
  /// получит поле `command`. Вызывается до `Agent.prompt`.
  void noteCommand(Message message, CommandRef command) =>
      _commands[message] = command;

  /// Журнал в памяти после последней успешной записи.
  SessionSnapshot get snapshot => _snapshot;

  Future<void> handle(AgentEvent event) async {
    if (event is TurnStarted) {
      _failed = false;
    }
    // Запоминаем до проверки сбоя: итог задачи, начатой до сбоя записи, всё
    // равно должен повторить неизменяемые поля `running` (D13.4).
    if (event is JobStarted) {
      _jobStarts[event.job.id] = event;
    }
    if (_failed) {
      final skipped = switch (event) {
        JobStarted(:final job) || JobSettled(:final job) => job.id,
        _ => null,
      };
      if (skipped != null) {
        // Без команды и `cwd`: только корреляция (D9, D13.3).
        _logger.log(
          LogLevel.warning,
          'job.record_skipped',
          fields: {'session_id': _id.value, 'job_id': skipped},
        );
      }
      return;
    }
    switch (event) {
      case MessageStarted(:final message, origin: final origin?):
        _origins[message] = origin;
      case MessageEnded(message: final ToolResultMessage result):
        final finished = _finished.remove(result.toolCallId);
        final diffs = finished?.diffs ?? const <FileDiff>[];
        await _write(
          (id, parent, at) => MessageRecord(
            id: id,
            parentId: parent,
            timestamp: at,
            message: result,
            outcome: finished?.outcome.name,
            diff: diffs.length == 1 ? diffs.single : null,
            toolMeta: _meta.remove(result.toolCallId),
          ),
          durable: true,
        );
      case MessageEnded(:final message):
        final origin = _origins[message];
        final fields = origin == null ? null : originFieldsOf(origin);
        await _write(
          (id, parent, at) => MessageRecord(
            id: id,
            parentId: parent,
            timestamp: at,
            message: message,
            origin: fields?.origin,
            nudge: fields?.nudge,
            attempt: fields?.attempt,
            jobId: fields?.jobId,
            command: _commands[message],
          ),
        );
      case ToolCallStarted(
        :final toolCallId,
        :final title,
        :final kind,
        :final locations,
      ):
        _meta[toolCallId] = ToolMeta(
          title: title,
          kind: kind,
          locations: locations,
        );
      case ToolCallFinished(:final toolCallId):
        _finished[toolCallId] = event;
      case ModeChanged(:final mode):
        await _write(
          (id, parent, at) => ModeChangeRecord(
            id: id,
            parentId: parent,
            timestamp: at,
            modeId: mode.value,
          ),
        );
      case TaskListChanged(:final change):
        // Восстановление списка не операция: состояние выводится из ветки
        // журнала, запись продублировала бы её (TSK-1, D29).
        if (change.op != TaskChange.restoreOp) {
          await _write(
            (id, parent, at) => TaskRecord(
              id: id,
              parentId: parent,
              timestamp: at,
              op: change.op,
              actor: change.actor,
              items: change.changed,
              deleted: change.deleted,
            ),
          );
        }
      case SubagentStarted():
        // Связь с журналом ребёнка, `durable`: после сбоя по ней видно, что
        // ребёнок был запущен (SUB-9; agent-sessions, таблица событий).
        await _write(
          (id, parent, at) => SubagentRecord(
            id: id,
            parentId: parent,
            timestamp: at,
            subagentId: event.subagentId,
            toolCallId: event.parentToolCallId,
            agent: event.agent,
            description: event.description,
            childSessionId: event.childSessionId.value,
            journal: event.journalPath,
            status: 'running',
          ),
          durable: true,
        );
      case SubagentFinished():
        // Итоговая запись — точка восстановления отчёта; пишется до
        // `ToolCallFinished(agent)` (SUB-10).
        await _write(
          (id, parent, at) => SubagentRecord(
            id: id,
            parentId: parent,
            timestamp: at,
            subagentId: event.subagentId,
            toolCallId: event.parentToolCallId,
            agent: event.agent,
            description: event.description,
            childSessionId: event.childSessionId?.value,
            journal: event.journalPath,
            status: event.status.name,
            failure: failureWire(event.failure, event.budgetExceeded),
            report: event.report,
            usage: event.usage,
            toolCalls: event.toolCalls,
            durationMs: event.duration.inMilliseconds,
            truncated: event.truncated,
          ),
          durable: true,
        );
      case JobStarted():
        // `running` раньше результата `exec` (JOB-2): менеджер ждёт этот
        // вызов до отдачи результата (D13.3).
        await _write(
          (id, parent, at) => _jobRecord(
            id,
            parent,
            at,
            event.job,
            started: event,
            status: JobState.running,
            ownerPid: event.ownerPid,
          ),
          durable: true,
        );
      case JobSettled():
        // Итог — раньше постановки уведомления; `notice: false` только у
        // остановки моделью (D13.3, D13.4).
        await _write(
          (id, parent, at) => _jobRecord(
            id,
            parent,
            at,
            event.job,
            started: _jobStarts.remove(event.job.id),
            status: event.job.state,
            notice: event.notice ? null : false,
            ownerPid: event.ownerPid,
          ),
          durable: true,
        );
      case SessionTitleChanged(:final title, :final source):
        // Автозаголовок не перезаписывает пользовательский (SESM-6): решение
        // принимается внутри очереди, по снимку после всех предыдущих записей,
        // иначе `/rename`, вставший в очередь первым, был бы затёрт.
        await _guard(
          () => appendWith(
            (current) => source == TitleSource.auto && hasUserTitle(current)
                ? null
                : SessionInfoRecord(
                    id: newRecordId(_ids, current.byId.containsKey),
                    parentId: current.leafId,
                    timestamp: _clock.now(),
                    title: title,
                    source: source.name,
                  ),
          ),
        );
      case TurnEnded():
        await _guard(() => _store.flush(_id));
      default:
        break;
    }
  }

  /// Запись `job` по снимку [job] и неизменяемым полям [started] (D13.4).
  JobRecord _jobRecord(
    String id,
    String? parent,
    DateTime at,
    JobSnapshot job, {
    required JobStarted? started,
    required JobState status,
    bool? notice,
    int? ownerPid,
  }) => JobRecord(
    id: id,
    parentId: parent,
    timestamp: at,
    jobId: job.id,
    toolCallId: job.toolCallId,
    command: job.command,
    cwd: job.cwd,
    kind: job.kind.name,
    status: status.wire,
    exitCode: job.exitCode,
    signal: job.signal,
    killedBy: job.killedBy?.wire,
    notice: notice,
    recovery: job.recovery?.wire,
    pid: job.kind == BackgroundEnvKind.local ? job.pid : null,
    terminalId: job.kind == BackgroundEnvKind.terminal ? job.terminalId : null,
    procStart: started?.processStart,
    host: started?.host,
    ownerPid: ownerPid,
    startedAt: job.startedAt,
    endedAt: job.endedAt,
    maxDurationMs: started?.maxDuration.inMilliseconds ?? 0,
  );

  /// Пишет запись сессии; ошибка хранилища уходит вызывающему, снимок при
  /// этом не меняется.
  ///
  /// Почему [build] вызывается не сразу: родитель — лист после всех
  /// предыдущих записей, а они могут быть ещё в очереди (SES-16). Построитель
  /// синхронный и не вызывает писателя.
  Future<R> append<R extends SessionRecord>(
    RecordBuilder<R> build, {
    bool durable = false,
  }) => _enqueue(() async {
    final record = build(
      newRecordId(_ids, _snapshot.byId.containsKey),
      _snapshot.leafId,
      _clock.now(),
    );
    await _commit(record, durable: durable);
    return record;
  });

  /// Пишет уже собранную запись (синтетические результаты §8.8, ремонт).
  ///
  /// `parentId` записи задал вызывающий; очередь только упорядочивает
  /// запись среди других (SES-16).
  Future<void> appendBuilt(SessionRecord record, {bool durable = false}) =>
      _enqueue(() => _commit(record, durable: durable));

  /// Собирает запись по снимку после всех предыдущих записей и пишет её;
  /// `null` от [build] — ничего не пишется, результат `null`.
  ///
  /// Почему: запись, зависящая от состояния журнала (запись сжатия решает,
  /// можно ли ей лечь на текущий лист), не может проверить его до очереди —
  /// между проверкой и записью успела бы вклиниться другая (CMP-12, design.md
  /// change `fix-config-change-during-background-compaction`, D2).
  ///
  /// Как использовать: [build] получает `current` — снимок после последней
  /// успешной записи; он синхронный и не вызывает писателя. Ошибка
  /// хранилища уходит вызывающему.
  Future<R?> appendWith<R extends SessionRecord>(
    R? Function(SessionSnapshot current) build, {
    bool durable = false,
  }) => _enqueue(() async {
    final record = build(_snapshot);
    if (record == null) {
      return null;
    }
    await _commit(record, durable: durable);
    return record;
  });

  /// Хвост очереди записей (SES-16); сбой звена хвост не рвёт.
  Future<void> _tail = Future.value();

  /// Ставит [operation] в хвост очереди.
  ///
  /// Результат ОБЯЗАН ждать вызывающий: хвост очереди ошибку глотает (чтобы
  /// сбой одной записи не рвал остальные), и без `await` у вызывающего ошибка
  /// записи потерялась бы (корневой `AGENTS.md` §12).
  Future<T> _enqueue<T>(Future<T> Function() operation) {
    final run = _tail.then((_) => operation());
    _tail = run.then<void>((_) {}, onError: (_) {});
    return run;
  }

  Future<void> _commit(SessionRecord record, {required bool durable}) async {
    await _store.append(_id, record, durable: durable);
    // Порядок «файл → индекс»: снимок меняется только после записи (§8.5).
    _snapshot = _snapshot.withRecord(record, leafAfter(record));
  }

  Future<void> _write(RecordBuilder build, {bool durable = false}) =>
      _guard(() => append(build, durable: durable));

  Future<void> _guard(Future<void> Function() write) async {
    try {
      await write();
    } on Object catch (error, stack) {
      _failed = true;
      _logger.log(
        LogLevel.error,
        'session.append.failed',
        fields: {'session_id': _id.value},
        error: error,
        stack: stack,
      );
      _onFailure(error);
    }
  }
}
