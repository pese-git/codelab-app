import 'dart:async';

import '../env/process_probe.dart';
import '../session/records.dart';
import '../session/session_store.dart';
import '../tools/agent_tool.dart' show ContentTrust;
import '../util/clock.dart';
import '../util/logger.dart';
import '../env/background_shell.dart' show BackgroundEnvKind;
import 'job_time.dart';
import 'job_types.dart';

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
typedef RecoveredJob = ({JobRecord running, JobRecovery outcome});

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

/// Проверяет и, если можно, завершает процессы задач, оставшихся `running`
/// (D13.6); возвращает исходы в порядке записей `running`.
///
/// Как использовать: вызывается из `loadSession` после лечения хода. Ожидания
/// завершения идут параллельно, каждое не дольше [killTimeout] (ENV-5, по
/// `Clock` хоста — PKG-6). Без [probe] процесс не трогается и исход `unknown`
/// (D13.1). Ошибки пробы — на безопасную сторону: `isAlive` → «жив», время
/// старта → `null`; сбой или истечение срока завершения — `left` и лог
/// `job.kill_failed` (warning, `job_id`, без текста ошибки, D9).
Future<List<RecoveredJob>> recoverOrphans({
  required SessionSnapshot snapshot,
  required ProcessProbe? probe,
  required Clock clock,
  required Logger logger,
  required String sessionId,
  Duration killTimeout = const Duration(seconds: 5),
}) async {
  final running = [
    for (final record in latestJobRecords(snapshot))
      if (record.status == JobState.running.wire) record,
  ];
  final outcomes = await Future.wait([
    for (final job in running) _decide(job, probe, clock, logger, killTimeout),
  ]);
  return [
    for (var i = 0; i < running.length; i++)
      (running: running[i], outcome: outcomes[i]),
  ];
}

Future<JobRecovery> _decide(
  JobRecord job,
  ProcessProbe? probe,
  Clock clock,
  Logger logger,
  Duration killTimeout,
) async {
  final pid = job.pid;
  if (job.kind != BackgroundEnvKind.local.name ||
      probe == null ||
      job.host == null ||
      job.host != probe.host ||
      pid == null) {
    return JobRecovery.unknown;
  }
  final alive = await _guarded(() => probe.isAlive(pid), orElse: true);
  if (!alive) return JobRecovery.gone;
  final recorded = job.procStart;
  if (recorded == null) return JobRecovery.left;
  final started = await _guarded<DateTime?>(
    () => probe.startTime(pid),
    orElse: null,
  );
  if (started == null || !sameWholeSecond(started, recorded)) {
    return JobRecovery.left;
  }
  if (await _terminateBounded(probe, pid, clock, killTimeout)) {
    return JobRecovery.killed;
  }
  logger.log(
    LogLevel.warning,
    'job.kill_failed',
    fields: {'job_id': job.jobId},
  );
  return JobRecovery.left;
}

Future<T> _guarded<T>(Future<T> Function() call, {required T orElse}) async {
  try {
    return await call();
  } on Object {
    return orElse;
  }
}

/// `terminateTree` не дольше [timeout] по `Clock`; `false` — сбой или срок
/// истёк (процесс мог остаться жить).
Future<bool> _terminateBounded(
  ProcessProbe probe,
  int pid,
  Clock clock,
  Duration timeout,
) async {
  final expired = Completer<void>();
  final timer = clock.timer(timeout, () {
    if (!expired.isCompleted) expired.complete();
  });
  var failed = false;
  final stopped = probe
      .terminateTree(pid)
      .then(
        (_) {},
        onError: (Object _) {
          failed = true;
        },
      );
  var timedOut = false;
  await Future.any([stopped, expired.future.then((_) => timedOut = true)]);
  timer.cancel();
  return !failed && !timedOut;
}

/// Запись `interrupted` по записи [last] со `status: running` (D13.4, D13.6):
/// неизменяемые поля повторяются, чтобы последняя запись была самодостаточной.
JobRecord interruptedRecord(
  JobRecord last,
  JobRecovery outcome, {
  required String id,
  required String? parentId,
  required DateTime timestamp,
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
  pid: last.pid,
  procStart: last.procStart,
  host: last.host,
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
/// дошло. Запись с неизвестным состоянием (например `lost` будущей итерации)
/// пропускается: текст для неё ядру неизвестен.
List<JobNotice> pendingJobNotices(SessionSnapshot snapshot) {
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
      pid: record.pid,
      // Хвоста вывода нет, доверие не используется (D13.7).
      trust: ContentTrust.untrusted,
      state: state,
      exitCode: record.exitCode,
      signal: record.signal,
      killedBy: JobKillReasonWire.fromWire(record.killedBy),
      startedAt: record.startedAt,
      endedAt: record.endedAt,
      outputBytes: 0,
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
