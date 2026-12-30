import '../env/background_shell.dart' show BackgroundEnvKind;
import '../tools/fence.dart';
import 'job_duration.dart';
import 'job_types.dart';

/// Собирает текст сообщения `user` с уведомлением о завершении задачи
/// (`agent-core/17-9-background-commands.md` §17.9.6, шаг 3; design.md change
/// `add-background-jobs`, D6, D8).
///
/// Почему отдельная функция в `jobs/`: текст уведомления — контракт с моделью
/// (фиксированные фразы статуса), его проверяют тесты, а
/// `SessionJobNotices` только доставляет готовое сообщение; логики формата в рантайме быть не должно.
///
/// Для чего: блок `<job-notice …>` составляет ядро, поэтому он не
/// огораживается; хвост вывода пришёл от команды и идёт отдельным блоком
/// внутри `<untrusted-content source="exec">` после закрывающего тега
/// уведомления (D6, JOB-6) ВСЕГДА, независимо от доверия задачи. Почему: в
/// отличие от результата `job_output`/`job_kill` (ограда по доверию задачи)
/// уведомление приходит в роли `user`, чей авторитет выше результата
/// инструмента, и вывод даже доверенной команды не должен сойти за слова
/// пользователя.
///
/// Как использовать: `SessionJobNotices` вызывает для каждого [JobNotice]
/// из `JobManager.pendingNotices` и кладёт результат в `UserMessage`. Фраз про
/// журнал вывода нет (D8, «Текст уведомления»). Уведомление, собранное из
/// журнала ([JobNotice.restored], итерация 2, D13.7), вместо хвоста вывода
/// говорит `Its output is no longer available.` и ограды не имеет: кольца
/// вывода уже нет; для `interrupted` фраза зависит от исхода восстановления
/// ([JobSnapshot.recovery]).
String formatJobNotice(JobNotice notice) {
  final job = notice.job;
  final exit = job.exitCode?.toString() ?? 'none';
  final duration = formatJobDuration(jobElapsed(job, notice.settledAt));
  final tail = notice.tail.replaceFirst(RegExp(r'\n+$'), '');
  final output = notice.restored
      ? 'Its output is no longer available.'
      : tail.isEmpty
      ? 'It produced no output.'
      : 'The last lines of its output follow. Use job_output to read more.';
  final head =
      '<job-notice id="${job.id}" status="${_status(job.state)}" '
      'exit_code="$exit" duration="$duration" '
      'command="${_commandAttribute(job.command)}">\n'
      '${_statusPhrase(job, duration)} $output\n'
      '</job-notice>';
  if (tail.isEmpty) {
    return head;
  }
  return '$head\n\n${fenceUntrusted(tail, source: 'exec')}';
}

String _status(JobState state) => switch (state) {
  JobState.running => 'running',
  JobState.exited => 'exited',
  JobState.killed => 'killed',
  JobState.timedOut => 'timed_out',
  JobState.interrupted => 'interrupted',
  JobState.lost => 'lost',
};

/// Фразы статуса фиксированы §17.9.6; `killed` по `job_kill` модели в очередь
/// не попадает (D8), `killed/user` — попадает; `switch` исчерпывающий, чтобы
/// новое состояние не прошло.
String _statusPhrase(JobSnapshot job, String duration) => switch (job.state) {
  JobState.exited when job.signal != null =>
    'The background command was terminated by signal ${job.signal}.',
  JobState.exited =>
    'The background command exited with code ${job.exitCode ?? 'unknown'}.',
  JobState.timedOut =>
    'The background command was stopped after reaching its time limit of '
        '$duration.',
  JobState.killed => switch (job.killedBy) {
    JobKillReason.sessionClose =>
      'The background command was stopped because the session was closed.',
    // Остановка пользователем: фраза строго по §17.9.6 (D7 change
    // `stream-background-job-output`).
    JobKillReason.user => 'The background command was stopped by the user.',
    _ => 'The background command was stopped.',
  },
  JobState.interrupted => _interruptedPhrase(job),
  // Текст строго по §17.9.6 и spec `agent-runtime` (D15.4).
  JobState.lost =>
    'The background command was lost: the client terminal that ran it is '
        'no longer available.',
  JobState.running => 'The background command is still running.',
};

/// Базовая фраза `interrupted` и добавка по исходу восстановления (D13.7):
/// `gone` и `unknown` у локальной задачи добавки не имеют; `left` даёт модели
/// `pid` только когда время старта процесса подтверждено пробой
/// (`pidConfirmed`, Q17, D13.6): иначе снимок строится с `pid: null`, и фраза
/// не называет pid, который мог достаться чужому процессу.
String _interruptedPhrase(JobSnapshot job) {
  const base =
      'The background command stopped being tracked: the session was closed '
      'or the agent process stopped while it was running.';
  final extra = switch (job.recovery) {
    JobRecovery.killed => ' It was terminated during recovery.',
    JobRecovery.left when job.pid != null =>
      ' It may still be running (pid ${job.pid}).',
    JobRecovery.left => ' It may still be running.',
    JobRecovery.unknown when job.kind == BackgroundEnvKind.terminal =>
      ' It ran in the client terminal; its state is unknown.',
    _ => '',
  };
  return '$base$extra';
}

/// Кавычки → `'`, переводы строк → пробел, не длиннее 200 символов с `…`
/// (§17.9.6, шаг 3): атрибут не должен ломать разметку и раздувать сообщение.
String _commandAttribute(String command) {
  final flat = command
      .replaceAll('"', "'")
      .replaceAll(RegExp(r'\s*[\r\n]+\s*'), ' ');
  return flat.length <= 200 ? flat : '${flat.substring(0, 199)}…';
}
