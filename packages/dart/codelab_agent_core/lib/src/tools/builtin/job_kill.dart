import '../../jobs/job_types.dart';
import '../../prompts/prompts.g.dart';
import '../agent_tool.dart';
import '../truncate.dart';
import 'common.dart';
import '../../jobs/job_duration.dart';
import 'job_format.dart';

/// `job_kill` — остановка фоновой команды своей сессии (design.md change
/// `add-background-jobs`, D4, D6, D8; `17-9-background-commands.md` §17.9.5).
///
/// Почему уровень `read` и вид `other`: инструмент адресует только задачи своей
/// сессии по id из менеджера, остановка процесса, уже одобренного человеком,
/// не расширяет действие, а отказ ничего не защитил бы — процесс всё равно
/// умрёт с сессией (D6). Вид `think` из §17.9.2.3 был бы неправдой для
/// клиента: остановка процесса — не рассуждение (D1).
///
/// Для чего: останавливает задачу через `JobManager.killAndReadTail` и
/// возвращает последние строки вывода; после модельной остановки уведомления
/// о завершении не будет (D8). Уже завершённая задача не трогается.
///
/// Почему ограда внутри инструмента: хвост вывода — данные процесса, а доверие
/// к ним хранит менеджер (`JobSnapshot.trust`); `outputTrust(args)` точки
/// исполнения его не видит. Поэтому инструмент объявляет `trusted` и сам
/// огораживает результат `untrusted`-задачи (D6, §6.3.6; образец
/// `session_history`).
final class JobKillTool extends AgentTool {
  static const _tailLines = 20;

  @override
  String get name => 'job_kill';

  @override
  String get description => Prompts.toolDescriptionsJobKill.render(const {});

  @override
  Map<String, Object?> get parameters => const {
    'type': 'object',
    'properties': {
      'id': {'type': 'string', 'description': 'Job id to stop.'},
    },
    'required': ['id'],
  };

  @override
  ToolTier get tier => ToolTier.read;

  @override
  ToolKind get kind => ToolKind.other;

  @override
  ToolExecutionMode get executionMode => ToolExecutionMode.sequential;

  @override
  ContentTrust outputTrust(Map<String, Object?> args) => ContentTrust.trusted;

  /// Хвост ограничен самим инструментом.
  @override
  bool get truncatesOutput => true;

  /// Заголовок вызова для клиента (сырые аргументы не валидированы, §6.2).
  @override
  Future<ToolPresentation> present(
    Map<String, Object?> args,
    ToolContext ctx,
  ) async {
    final id = args['id'];
    return ToolPresentation(
      title: id is String ? 'Stop background job $id' : name,
    );
  }

  @override
  Future<ToolExecutionResult> execute(
    Map<String, Object?> args,
    ToolContext ctx,
  ) async {
    final jobs = ctx.services.jobs;
    if (jobs == null) return errorResult(jobsUnavailableText);
    final id = args['id']! as String;
    final before = jobs.lookup(id) ?? jobs.restoredResult(id);
    if (before == null) return errorResult(unknownJobText(id));
    final now = ctx.services.clock.now();
    if (before.state != JobState.running) return _notRunning(before);

    // Отмена хода обрывает только ожидание внеочередного опроса терминала;
    // остановка идёт всё равно (design.md `add-background-jobs`, D15.3,
    // «Ожидание внеочередного опроса»).
    //
    // Хвост берётся вместе с остановкой: отдельное чтение после неё могло бы
    // не застать задачу — менеджер вправе сразу её забыть.
    final stopped = await jobs.killAndReadTail(
      id,
      tailLines: _tailLines,
      cancel: ctx.cancel,
    );
    final after = stopped.job;
    // Процесс мог выйти сам или истечь по сроку раньше нашего вызова (D4,
    // гонки): тогда остановили не мы, и текст «Stopped» был бы неправдой.
    if (after.killedBy != JobKillReason.model) return _notRunning(after);

    final tail = truncateTail(
      withoutTrailingNewline(stopped.text),
      maxLines: _tailLines,
    ).text;
    final text = [
      'Stopped background job $id (${after.command}) after '
          '${formatJobDuration(jobElapsed(after, now))}.',
      if (tail.isNotEmpty) 'Last output:\n$tail',
    ].join('\n');
    return jobResult(after, text);
  }

  ToolExecutionResult _notRunning(JobSnapshot job) => jobResult(
    job,
    'Background job ${job.id} is not running (state: ${jobStateWord(job)}).',
  );
}
