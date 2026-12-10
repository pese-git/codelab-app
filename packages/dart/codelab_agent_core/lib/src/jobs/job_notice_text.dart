import '../tools/fence.dart';
import 'job_duration.dart';
import 'job_types.dart';

/// Собирает текст сообщения `user` с уведомлением о завершении задачи
/// (`agent-core/17-9-background-commands.md` §17.9.6, шаг 3; design.md change
/// `add-background-jobs`, D6, D8).
///
/// Почему отдельная функция в `jobs/`: текст уведомления — контракт с моделью
/// (фиксированные фразы статуса), его проверяют тесты, а `_Session` только
/// доставляет готовое сообщение; логики формата в рантайме быть не должно.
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
/// Как использовать: `_Session` вызывает для каждого [JobNotice] из
/// `JobManager.pendingNotices` и кладёт результат в `UserMessage`. Фраз про
/// журнал вывода в итерации 1 нет (D8, «Текст уведомления»).
String formatJobNotice(JobNotice notice) {
  final job = notice.job;
  final exit = job.exitCode?.toString() ?? 'none';
  final duration = formatJobDuration(jobElapsed(job, notice.settledAt));
  final tail = notice.tail.replaceFirst(RegExp(r'\n+$'), '');
  final output = tail.isEmpty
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
};

/// Фразы статуса фиксированы §17.9.6; ветки `killed` итерации 1 в очередь не
/// попадают (D8), но `switch` исчерпывающий, чтобы новое состояние не прошло.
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
    _ => 'The background command was stopped.',
  },
  JobState.running => 'The background command is still running.',
};

/// Кавычки → `'`, переводы строк → пробел, не длиннее 200 символов с `…`
/// (§17.9.6, шаг 3): атрибут не должен ломать разметку и раздувать сообщение.
String _commandAttribute(String command) {
  final flat = command
      .replaceAll('"', "'")
      .replaceAll(RegExp(r'\s*[\r\n]+\s*'), ' ');
  return flat.length <= 200 ? flat : '${flat.substring(0, 199)}…';
}
