import '../../jobs/job_types.dart';
// Временный реэкспорт: `jobs/job_notice_text.dart` (файл ждёт решения
// пользователя по ограде хвоста и пока не правится) всё ещё импортирует
// длительность отсюда. После правки его импорта на `jobs/job_duration.dart`
// строку удалить.
export '../../jobs/job_duration.dart' show formatJobDuration, jobElapsed;
import '../../jobs/job_duration.dart';
import '../../llm/messages.dart';
import '../agent_tool.dart';
import '../fence.dart';

/// Общие тексты инструментов `job_output` и `job_kill` (design.md change
/// `add-background-jobs`, D6; `17-9-background-commands.md` §17.9.2.3).
///
/// Почему отдельный файл: состояние, длительность и текст «неизвестный id»
/// должны быть одинаковыми у обоих инструментов, а правило ограды (D6) — одно
/// на оба, чтобы его нельзя было забыть в одном из них.

/// Текст для модели, когда у сессии нет фонового режима (прямой вызов мимо
/// схемы; обычно инструмента в реестре нет).
const jobsUnavailableText =
    'Background commands are not available in this environment.';

/// Неизвестный id задачи (общий для `job_output` и `job_kill`).
String unknownJobText(String id) =>
    'Unknown background job: $id. Call job_output without id to list jobs.';

/// Слово состояния для списка и для «not running»: `running`,
/// `exited <code>`, `killed`, `timed_out`.
String jobStateWord(JobSnapshot job) => switch (job.state) {
  JobState.running => 'running',
  JobState.exited => 'exited ${job.exitCode ?? job.signal ?? 'unknown'}',
  JobState.killed => 'killed',
  JobState.timedOut => 'timed_out',
};

/// Слова состояния в заголовке результата `job_output`.
String jobStatusPhrase(JobSnapshot job, DateTime now) {
  final d = formatJobDuration(jobElapsed(job, now));
  return switch (job.state) {
    JobState.running => 'running for $d',
    JobState.exited =>
      job.exitCode != null
          ? 'exited with code ${job.exitCode} after $d'
          : 'was killed by signal ${job.signal ?? 'unknown'} after $d',
    JobState.killed => 'was stopped after $d',
    JobState.timedOut => 'timed out after $d',
  };
}

/// Ограда по доверию задачи (JOB-6, D6).
///
/// Почему инструмент огораживает сам: `outputTrust(args)` точки исполнения
/// видит только аргументы (`{"id": …}`), а доверие вывода — состояние
/// менеджера (`JobSnapshot.trust`, зафиксировано при запуске). Поэтому оба
/// инструмента объявляют `trusted`, а результат по `untrusted`-задаче
/// оборачивают здесь — тем же `fenceUntrusted` и с тем же `source`, что дал бы
/// шаг 8d для обычного `exec` (§6.3.6; образец — `session_history`). Вызывать
/// надо после усечения §6.3.5 — порядок 8c → 8d.
ToolExecutionResult jobResult(JobSnapshot job, String text) =>
    ToolExecutionResult([
      TextContent(
        job.trust == ContentTrust.untrusted
            ? fenceUntrusted(text, source: 'exec')
            : text,
      ),
    ]);

/// Текст без завершающего перевода строки: заголовок и пометки склеиваются
/// через `\n`, лишняя пустая строка не нужна.
String withoutTrailingNewline(String text) =>
    text.endsWith('\n') ? text.substring(0, text.length - 1) : text;
