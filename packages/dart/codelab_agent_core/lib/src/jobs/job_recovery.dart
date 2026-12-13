import 'dart:async';

import '../env/background_shell.dart' show BackgroundEnvKind;
import '../env/process_probe.dart';
import '../session/records.dart';
import '../session/session_store.dart';
import '../tools/agent_tool.dart' show ContentTrust;
import '../util/clock.dart';
import '../util/logger.dart';
import 'job_time.dart';
import 'job_types.dart';
import 'probe_call.dart';

/// Восстановление фоновых задач после сбоя по журналу
/// (`agent-core/17-9-background-commands.md` §17.9.9; design.md change
/// `add-background-jobs`, D13.5–D13.7).
///
/// Почему отдельный файл: восстановление идёт при открытии сессии из журнала
/// даже без фонового режима (D13.5), поэтому оно не может жить в
/// `JobManager`, которого у такой сессии нет. Здесь — чистая логика над
/// снимком журнала и пробой процессов; запись `interrupted` и доставку
/// уведомлений делает сессия.

/// Задача, последняя запись которой — `running`, и исход её восстановления.
/// `outcome == null` — владелец задачи жив, задача не тронута (D13.8).
/// [pidConfirmed] — у `left` время старта процесса подтверждено пробой этого
/// открытия, и запись `interrupted` несёт `pidConfirmed: true` (D13.4, Q17).
typedef RecoveredJob = ({
  JobRecord running,
  JobRecovery? outcome,
  bool pidConfirmed,
});

/// Результат проверки владельца записи (D13.8, Q18).
enum OwnerState {
  /// Владелец жив: запись не трогается.
  alive,

  /// Владелец не жив или не проверяется: запись восстанавливается (D13.6).
  dead,

  /// Проверка не сделана — бюджет [recoveryMaxOwners] исчерпан: запись
  /// остаётся как есть до следующего открытия.
  unchecked,
}

/// Ответ на вопрос «жив ли владелец записи `job`» (design.md change
/// `add-background-jobs`, D13.8, решение Q10).
///
/// Почему: без lease один журнал могут открыть два процесса агента, и
/// восстановление второго завершило бы задачу первого и забрало бы его
/// уведомление. Запись несёт `ownerPid`, и задачи живого владельца не
/// трогаются — ни при восстановлении, ни при постановке уведомлений.
///
/// Порядок проверок (D13.8): (1) в этом рантайме открыта другая сессия с тем
/// же id ([ownerSessionOpen]) — владелец жив для ВСЕХ записей журнала, до
/// проверок `ownerPid`, `host` и пробы: задачи живы в памяти той сессии, а
/// записи без `ownerPid` (Windows, нет пробы, записи до 2.4a) иначе
/// считались бы сиротами; (2) без пробы, без `ownerPid` или при другом `host`
/// владелец не проверяется; (3) `ownerPid == probe.pid` без открытой сессии —
/// pid унаследован у упавшего предшественника, владелец не жив; (4)
/// `ownerPid <= 1` — невалиден (процесс агента не бывает init), владелец не
/// жив, проба не вызывается (Q18); (5) иначе `isAlive(ownerPid)` не дольше
/// 5 с по [clock] (D13.9, мера 4), ошибка и срок — «жив» (безопасная
/// сторона).
///
/// Бюджет (Q18, D13.9, мера 8): `isAlive` вызывается не более чем по
/// [recoveryMaxOwners] разным `ownerPid` за открытие; запись с владельцем
/// сверх бюджета получает [OwnerState.unchecked]. Ответ запоминается по pid
/// вместе с ещё идущим запросом: параллельные записи одного владельца делят
/// один вызов `isAlive`, а не запускают по вызову на запись.
///
/// Как использовать: сессия создаёт один экземпляр на открытие и передаёт и в
/// [recoverOrphans], и в [pendingJobNotices] — бюджет и ответы общие.
/// [ownerSessionOpen] — открыта ли в этом рантайме другая сессия с тем же id
/// (сам рантайм, восстанавливающий журнал, не считается: он ещё не владелец);
/// вычисляется один раз за открытие (D13.8, «Гонка `close()` и
/// `loadSession`»). [clock] приходит от хоста (PKG-6).
final class OwnerLiveness {
  OwnerLiveness({
    required this.probe,
    required this.ownerSessionOpen,
    required this.clock,
  });

  final ProcessProbe? probe;
  final bool Function() ownerSessionOpen;
  final Clock clock;

  /// Ответы и идущие запросы по `ownerPid`; размер — израсходованный бюджет.
  final _byPid = <int, Future<bool>>{};

  /// Ответ [ownerSessionOpen] вычисляется один раз за открытие: сессия,
  /// начавшая закрываться уже во время восстановления, для этого открытия
  /// остаётся живым владельцем — ошибка в безопасную сторону.
  bool? _sessionOpen;

  /// Состояние владельца [job] (порядок проверок — в описании класса).
  ///
  /// Бюджет занимается синхронно, до первого `await`: порядок обращений
  /// пула однозначно задаёт, какие владельцы попали в предел.
  Future<OwnerState> stateOf(JobRecord job) async {
    if (_sessionOpen ??= ownerSessionOpen()) return OwnerState.alive;
    final probe = this.probe;
    final owner = job.ownerPid;
    if (probe == null || owner == null || job.host != probe.host) {
      return OwnerState.dead;
    }
    if (owner == probe.pid || owner <= 1) return OwnerState.dead;
    var pending = _byPid[owner];
    if (pending == null) {
      if (_byPid.length >= recoveryMaxOwners) return OwnerState.unchecked;
      pending = _byPid[owner] = boundedProbeCall(
        clock,
        () => probe.isAlive(owner),
        orElse: true,
      );
    }
    return await pending ? OwnerState.alive : OwnerState.dead;
  }
}

/// Последние записи `job` по `jobId` — по ВСЕМ веткам журнала, а не по пути к
/// листу: процесс принадлежит процессу агента, а не ветке (D13). Порядок —
/// по месту последней записи в журнале.
List<JobRecord> latestJobRecords(SessionSnapshot snapshot) {
  final latest = <String, JobRecord>{};
  for (final record in snapshot.records) {
    if (record is JobRecord) {
      // Повторная запись меняет и порядок: итог стоит позже `running`.
      latest.remove(record.jobId);
      latest[record.jobId] = record;
    }
  }
  return latest.values.toList();
}

/// Все `jobId` журнала: id новой задачи с ними не совпадёт (D13.7).
Set<String> knownJobIds(SessionSnapshot snapshot) => {
  for (final record in snapshot.records)
    if (record is JobRecord) record.jobId,
};

/// Сколько задач восстановления идёт одновременно (D13.9, мера 5): журнал с
/// тысячами записей `running` (накопленный или подделанный) иначе запускал бы
/// тысячи `ps` разом при каждом открытии. Константа, не ключ конфигурации:
/// потребителя настройки нет (`AGENTS.md` §13).
const recoveryConcurrency = 4;

/// Сколько записей `running` обрабатывается за одно открытие сессии
/// (D13.9, мера 8; решение Q14, Q15): подделанный журнал иначе заставил бы
/// проверять владельцев и процессы без предела. 64 = четыре сбоя с полным
/// числом задач (`jobs.max_running` ≤ 16). Записи сверх предела остаются
/// `running` и обрабатываются следующими открытиями; константа, не ключ
/// конфигурации (`AGENTS.md` §13).
const recoveryMaxRecords = 64;

/// Сколько РАЗНЫХ `ownerPid` проверяется `isAlive` за одно открытие сессии
/// (D13.8, D13.9, мера 8; решение Q18): подделанный журнал с тысячей разных
/// владельцев иначе запускал бы тысячу вызовов пробы. Законные владельцы —
/// процессы агента, одновременно открывавшие сессию (app, CLI, `serve`), на
/// практике единицы; 16 с запасом и равно верхней границе `jobs.max_running`.
/// Бюджет общий для [recoverOrphans] и [pendingJobNotices] (общий
/// [OwnerLiveness]); записи живого владельца в [recoveryMaxRecords] не
/// входят. Константа, не ключ конфигурации (`AGENTS.md` §13).
const recoveryMaxOwners = 16;

/// Внешний срок завершения одной сироты (D13.5, D13.6): пауза пробы между
/// SIGTERM и SIGKILL — 5 с (ENV-5, `terminatePids`) плюс 2 с запаса на снимок
/// таблицы процессов и сам SIGKILL. Срок, равный паузе, истекал бы раньше
/// SIGKILL и давал ложные `left` и `job.kill_failed` у процесса, игнорирующего
/// SIGTERM.
const recoveryKillTimeout = Duration(seconds: 7);

/// Итог [recoverOrphans]: исходы обработанных записей по порядку журнала и
/// число записей `running`, не тронутых вовсе: сверх [recoveryMaxRecords]
/// среди записей с неживым владельцем и с владельцем за бюджетом
/// [recoveryMaxOwners] (обе причины — один счётчик, D13.9, мера 8).
typedef RecoveryResult = ({List<RecoveredJob> jobs, int skipped});

/// Проверяет и, если можно, завершает процессы задач, оставшихся `running`
/// (D13.6); возвращает исходы в порядке записей `running`.
///
/// Почему так: запись журнала недоверенна (D13.9) — её могла подделать
/// модель или другой процесс, поэтому каждый шаг ограничен по времени и
/// идёт на безопасную сторону.
///
/// Как использовать: вызывается из `loadSession` после лечения хода. Две
/// фазы (D13.8, Q18), обе пулом из [recoveryConcurrency] задач: (1) проверка
/// владельцев всех записей `running` через [owner] — не больше
/// [recoveryMaxOwners] разных `ownerPid`; (2) первые [recoveryMaxRecords]
/// записей с неживым владельцем: проверка и завершение процесса. Записи с
/// живым владельцем исход `null` и в предел не входят; записи с владельцем
/// за бюджетом и сверх предела не получают ни пробы, ни исхода, считаются в
/// `skipped` и остаются `running` до следующего открытия. Порядок результатов
/// от пула не зависит. Каждое ожидание — по `Clock` хоста (PKG-6). Без
/// [probe] процесс не трогается и исход `unknown` (D13.1). Логи
/// `job.kill_failed` — `session_id` не пишется, только `job_id` (D9, D13.9,
/// мера 6).
///
/// Перебор времени старта (D13.9, мера 8): по каждому `pid` попытку
/// опознания и завершения получает только первая обрабатываемая запись, у
/// остальных с тем же `pid` исход `unknown` без вызовов пробы.
Future<RecoveryResult> recoverOrphans({
  required SessionSnapshot snapshot,
  required ProcessProbe? probe,
  required OwnerLiveness owner,
  required Clock clock,
  required Logger logger,
  Duration killTimeout = recoveryKillTimeout,
}) async {
  final all = [
    for (final record in latestJobRecords(snapshot))
      if (record.status == JobState.running.wire) record,
  ];
  // Фаза 1: владельцы. Бюджет занимается в порядке записей (см.
  // `OwnerLiveness.stateOf`).
  final owners = List<OwnerState>.filled(all.length, OwnerState.dead);
  await _pool(all.length, (i) async => owners[i] = await owner.stateOf(all[i]));
  // Фаза 2: первые [recoveryMaxRecords] записей с неживым владельцем.
  final candidates = <int>[
    for (var i = 0; i < all.length; i++)
      if (owners[i] == OwnerState.dead) i,
  ];
  final processed = candidates.take(recoveryMaxRecords).toList();
  // Первая запись с `pid` — единственная, получающая попытку (мера 8).
  final firstWithPid = <int, int>{};
  for (final i in processed) {
    final pid = all[i].pid;
    if (pid != null) firstWithPid.putIfAbsent(pid, () => i);
  }
  final decided = <int, _Decision>{};
  await _pool(processed.length, (n) async {
    final i = processed[n];
    decided[i] = await _decide(
      all[i],
      probe,
      clock,
      logger,
      killTimeout,
      repeatedPid: all[i].pid != null && firstWithPid[all[i].pid] != i,
    );
  });
  return (
    jobs: [
      for (var i = 0; i < all.length; i++)
        if (owners[i] == OwnerState.alive)
          (running: all[i], outcome: null, pidConfirmed: false)
        else if (decided[i] case final decision?)
          (
            running: all[i],
            outcome: decision.outcome,
            pidConfirmed: decision.pidConfirmed,
          ),
    ],
    skipped: all.length - processed.length - _count(owners, OwnerState.alive),
  );
}

int _count(List<OwnerState> states, OwnerState state) =>
    states.where((s) => s == state).length;

/// Запускает [body] для индексов `0..count-1` пулом из [recoveryConcurrency]
/// рабочих: каждый берёт следующий индекс, пока они есть (D13.9, мера 5).
Future<void> _pool(int count, Future<void> Function(int index) body) async {
  var next = 0;
  Future<void> worker() async {
    while (next < count) {
      await body(next++);
    }
  }

  await Future.wait([
    for (var i = 0; i < recoveryConcurrency && i < count; i++) worker(),
  ]);
}

/// Исход одной записи и подтверждение `pid` (D13.4, Q17).
typedef _Decision = ({JobRecovery outcome, bool pidConfirmed});

_Decision _plain(JobRecovery outcome) =>
    (outcome: outcome, pidConfirmed: false);

/// Исход одной записи `running` с неживым владельцем (D13.6, D13.9).
///
/// Порядок: `kind`/проба/`host`/`pid` → `pid <= 1` или свой `pid` (`unknown`
/// до любого вызова пробы по процессу, решение Q13) → `isAlive` → время
/// старта → `terminateTree` → перепроверка. Время старта не получено или не
/// совпало — `left` БЕЗ подтверждения `pid` и без `terminateTree` и
/// `job.kill_failed` (Q17; так же без `ps` и на Windows): уведомление не
/// называет модели pid, который мог достаться чужому процессу. Время
/// совпало — `pid` подтверждён, и любой `left` ниже его несёт.
/// Перепроверка идёт при любом исходе `terminateTree` (успех, ошибка, срок):
/// `killed` — только если процесса с тем же `pid` и временем старта больше
/// нет; жив и время то же или не получено — `left` и `job.kill_failed`.
/// Исключение — ответ [TreeTermination.protectedTarget] (цель — агент или
/// его предок, D13.9, мера 2): `unknown` без перепроверки и без
/// `job.kill_failed`, чтобы уведомление не назвало модели pid предка.
/// [repeatedPid] — запись не первая с этим `pid` в открытии: `unknown` без
/// вызовов пробы по процессу (мера 8). Владелец проверен фазой 1
/// [recoverOrphans].
Future<_Decision> _decide(
  JobRecord job,
  ProcessProbe? probe,
  Clock clock,
  Logger logger,
  Duration killTimeout, {
  required bool repeatedPid,
}) async {
  final pid = job.pid;
  if (repeatedPid) return _plain(JobRecovery.unknown);
  if (job.kind != BackgroundEnvKind.local.name ||
      probe == null ||
      job.host == null ||
      job.host != probe.host ||
      pid == null) {
    return _plain(JobRecovery.unknown);
  }
  // D13.9, мера 1: init и сам агент законным процессом задачи быть не могут;
  // запись подделана, а фраза `left` назвала бы модели их pid.
  if (pid <= 1 || pid == probe.pid) return _plain(JobRecovery.unknown);
  final alive = await boundedProbeCall(
    clock,
    () => probe.isAlive(pid),
    orElse: true,
  );
  if (!alive) return _plain(JobRecovery.gone);
  final recorded = job.procStart;
  if (recorded == null) return _plain(JobRecovery.left);
  final started = await boundedProbeCall<DateTime?>(
    clock,
    () => probe.startTime(pid),
    orElse: null,
  );
  if (started == null || !sameWholeSecond(started, recorded)) {
    return _plain(JobRecovery.left);
  }
  final termination = await _terminateBounded(probe, pid, clock, killTimeout);
  if (termination == TreeTermination.protectedTarget) {
    return _plain(JobRecovery.unknown);
  }
  if (await _gone(probe, pid, recorded, clock)) {
    return _plain(JobRecovery.killed);
  }
  logger.log(
    LogLevel.warning,
    'job.kill_failed',
    fields: {'job_id': job.jobId},
  );
  return (outcome: JobRecovery.left, pidConfirmed: true);
}

/// Перепроверка после `terminateTree` (D13.6): `true`, если процесса с тем же
/// `pid` и временем старта [recorded] больше нет. Жив, а время старта не
/// получено (`null`, ошибка, срок) — `false`: отсутствие ответа не считается
/// отсутствием процесса.
Future<bool> _gone(
  ProcessProbe probe,
  int pid,
  DateTime recorded,
  Clock clock,
) async {
  final alive = await boundedProbeCall(
    clock,
    () => probe.isAlive(pid),
    orElse: true,
  );
  if (!alive) return true;
  final again = await boundedProbeCall<DateTime?>(
    clock,
    () => probe.startTime(pid),
    orElse: null,
  );
  // Другое время старта — на `pid` уже другой процесс.
  return again != null && !sameWholeSecond(again, recorded);
}

/// `terminateTree` не дольше [timeout] по `Clock`. `null` — ошибка или срок:
/// это повод для перепроверки (D13.6), а не исход; ответ пробы возвращается
/// как есть, чтобы отличить [TreeTermination.protectedTarget].
Future<TreeTermination?> _terminateBounded(
  ProcessProbe probe,
  int pid,
  Clock clock,
  Duration timeout,
) => boundedCallOr<TreeTermination>(
  clock,
  timeout,
  () => probe.terminateTree(pid),
);

/// Запись `interrupted` по записи [last] со `status: running` (D13.4, D13.6):
/// неизменяемые поля повторяются, чтобы последняя запись была самодостаточной.
/// [ownerPid] — pid процесса, чья сессия передаст уведомление своему
/// менеджеру (D13.8); `null` у сессии без фонового режима. [pidConfirmed] —
/// время старта процесса подтверждено пробой (Q17).
JobRecord interruptedRecord(
  JobRecord last,
  JobRecovery outcome, {
  required String id,
  required String? parentId,
  required DateTime timestamp,
  int? ownerPid,
  bool pidConfirmed = false,
}) => JobRecord(
  id: id,
  parentId: parentId,
  timestamp: timestamp,
  jobId: last.jobId,
  toolCallId: last.toolCallId,
  command: last.command,
  cwd: last.cwd,
  kind: last.kind,
  status: JobState.interrupted.wire,
  recovery: outcome.wire,
  // Пишется только `true` и только у `left` (D13.4).
  pidConfirmed: pidConfirmed && outcome == JobRecovery.left ? true : null,
  pid: last.pid,
  procStart: last.procStart,
  host: last.host,
  // Владелец `interrupted` — процесс, восстановивший задачу, а не владелец
  // записи `running` (D13.8): поэтому поле не переносится из [last].
  ownerPid: ownerPid,
  terminalId: last.terminalId,
  startedAt: last.startedAt,
  endedAt: timestamp,
  maxDurationMs: last.maxDurationMs,
  extra: last.extra,
);

/// Уведомления, которые журнал ещё должен модели (D13.7): итоговые записи
/// `job` с `notice != false`, для которых ни в одной ветке нет сообщения
/// `origin: "job_notice"` с тем же `jobId`. Порядок — порядок итоговых записей
/// в журнале.
///
/// Вызывается после записи `interrupted`, поэтому сюда попадают и задачи
/// этого открытия, и итоговые записи прошлого процесса, чьё уведомление не
/// дошло. Запись с неизвестным состоянием (не из `JobState`) пропускается:
/// текст для неё ядру неизвестен; `lost` (итерация 3, D15.4) известно и
/// уведомление получает. Уведомление записи с живым
/// владельцем ([owner], D13.8) лежит в очереди владельца и здесь не ставится.
///
/// [recoveredJobIds] — `jobId` записей `interrupted`, дописанных ЭТИМ
/// открытием (D13.7): проверку владельца они не проходят, потому что их
/// `ownerPid` — pid этого процесса, а владелец уведомления — открываемая
/// сессия, которой ещё нет в списке открытых; иначе ветка D13.8 отфильтровала
/// бы собственное уведомление как чужое.
Future<List<JobNotice>> pendingJobNotices(
  SessionSnapshot snapshot, {
  required OwnerLiveness owner,
  Set<String> recoveredJobIds = const {},
}) async {
  final delivered = {
    for (final record in snapshot.records)
      if (record is MessageRecord &&
          record.origin == 'job_notice' &&
          record.jobId != null)
        record.jobId!,
  };
  final notices = <JobNotice>[];
  for (final record in latestJobRecords(snapshot)) {
    final state = JobStateWire.fromWire(record.status);
    if (state == null ||
        state == JobState.running ||
        record.notice == false ||
        delivered.contains(record.jobId)) {
      continue;
    }
    // Владелец жив или не проверен (бюджет Q18): уведомление ждёт
    // следующего открытия.
    if (!recoveredJobIds.contains(record.jobId) &&
        await owner.stateOf(record) != OwnerState.dead) {
      continue;
    }
    notices.add(_noticeOf(record, state));
  }
  return notices;
}

JobNotice _noticeOf(JobRecord record, JobState state) {
  final settledAt = record.endedAt ?? record.timestamp;
  return JobNotice(
    id: record.jobId,
    job: JobSnapshot(
      id: record.jobId,
      toolCallId: record.toolCallId,
      command: record.command,
      cwd: record.cwd,
      // `pid` — только у подтверждённого `left` (Q17, D13.7).
      pid:
          record.recovery == JobRecovery.left.wire &&
              record.pidConfirmed == true
          ? record.pid
          : null,
      // Хвоста вывода нет, доверие не используется (D13.7).
      trust: ContentTrust.untrusted,
      state: state,
      exitCode: record.exitCode,
      signal: record.signal,
      killedBy: JobKillReasonWire.fromWire(record.killedBy),
      startedAt: record.startedAt,
      endedAt: record.endedAt,
      outputBytes: 0,
      terminalId: record.terminalId,
      kind:
          BackgroundEnvKind.values.asNameMap()[record.kind] ??
          BackgroundEnvKind.local,
      recovery: JobRecovery.fromWire(record.recovery),
    ),
    tail: '',
    settledAt: settledAt,
    restored: true,
  );
}
