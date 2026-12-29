import 'dart:convert';

import '../../llm/messages.dart';
import '../../prompts/prompts.g.dart';
import '../agent_tool.dart';
import '../truncate.dart';
import 'common.dart';
import '../../jobs/job_duration.dart';
import 'job_format.dart';

/// `job_output` — вывод фоновой команды и список задач сессии (design.md
/// change `add-background-jobs`, D6, D7; `17-9-background-commands.md`
/// §17.9.2.3, §17.9.5; JOB-6).
///
/// Почему отдельный инструмент: вывод задачи — поток байтов с позициями, а не
/// отчёт; общая схема со статусом субагента потребовала бы взаимоисключающих
/// параметров (§17.9.2.3). Уровень `read`: инструмент видит только задачи своей
/// сессии, запуск человек уже одобрил (D6).
///
/// Для чего: без `id` — по строке на задачу; с `id` — заголовок со
/// статусом и `next_offset`, пометки о вытесненном выводе и текст. Без `offset`
/// и `tail` чтение продолжается с курсора модели; усечение §6.3.5 общей
/// [truncateHead] сдвигает `next_offset` только до реально показанного конца,
/// поэтому следующее чтение не теряет вывод (D7).
///
/// Почему ограда внутри инструмента: `outputTrust(args)` точки исполнения не
/// видит задачу, а доверие вывода — её состояние. Инструмент объявляет
/// `trusted` и сам огораживает результат `untrusted`-задачи после усечения
/// (D6, «Ограда по доверию задачи», образец `session_history`, §6.3.6).
/// Список задач и тексты ошибок вывода процесса не содержат и не
/// огораживаются.
///
/// Как использовать: сессия с фоновым режимом регистрирует инструмент рядом с
/// `ExecTool(backgroundEnabled: true)` (задача 1.18); `ToolServices.jobs`
/// берётся из контекста вызова.
final class JobOutputTool extends AgentTool {
  @override
  String get name => 'job_output';

  @override
  String get description => Prompts.toolDescriptionsJobOutput.render(const {});

  @override
  Map<String, Object?> get parameters => const {
    'type': 'object',
    'properties': {
      'id': {
        'type': 'string',
        'description':
            'Job id returned by exec with run_in_background. Omit it to list '
            'the background jobs of this session.',
      },
      'offset': {
        'type': 'integer',
        'minimum': 0,
        'description':
            'Byte offset in the job output to read from, as given by '
            'next_offset in an earlier result. Default: continue after the '
            'output you read last time.',
      },
      'tail': {
        'type': 'integer',
        'minimum': 1,
        'maximum': 2000,
        'description': 'Return only the last N lines of the output.',
      },
      'wait_seconds': {
        'type': 'integer',
        'minimum': 0,
        'maximum': 120,
        'default': 0,
        'description':
            'Wait up to this many seconds for new output or for the job to '
            'exit.',
      },
    },
  };

  @override
  ToolTier get tier => ToolTier.read;

  @override
  ToolKind get kind => ToolKind.read;

  @override
  ToolExecutionMode get executionMode => ToolExecutionMode.parallel;

  /// Текст результата формирует сам инструмент, а ограду по доверию задачи
  /// ставит он же (см. описание класса).
  @override
  ContentTrust outputTrust(Map<String, Object?> args) => ContentTrust.trusted;

  /// Усечение делает инструмент: `next_offset` обязан совпадать с показанным.
  @override
  bool get truncatesOutput => true;

  @override
  String? preflight(Map<String, Object?> args) =>
      args['offset'] != null && args['tail'] != null
      ? 'Use either offset or tail, not both.'
      : null;

  /// Заголовок вызова для клиента: без него UI показывал бы только имя
  /// инструмента. Сырые аргументы не валидированы (§6.2), поэтому `id`
  /// проверяется по типу.
  @override
  Future<ToolPresentation> present(
    Map<String, Object?> args,
    ToolContext ctx,
  ) async {
    final id = args['id'];
    return ToolPresentation(
      title: id is String ? 'Read output of $id' : 'List background jobs',
    );
  }

  @override
  Future<ToolExecutionResult> execute(
    Map<String, Object?> args,
    ToolContext ctx,
  ) async {
    final jobs = ctx.services.jobs;
    if (jobs == null) return errorResult(jobsUnavailableText);
    final now = ctx.services.clock.now();
    final id = args['id'] as String?;
    if (id == null) {
      final all = jobs.list();
      return ToolExecutionResult([
        TextContent(
          all.isEmpty
              ? 'No background jobs.'
              : all
                    .map(
                      (j) =>
                          '${j.id} ${jobStateWord(j)} '
                          '${formatJobDuration(jobElapsed(j, now))} '
                          '"${j.command}"',
                    )
                    .join('\n'),
        ),
      ]);
    }
    if (jobs.lookup(id) == null) {
      final restored = jobs.restoredResult(id);
      if (restored == null) return errorResult(unknownJobText(id));
      return jobResult(
        restored,
        '[job $id ${jobStateWord(restored)}]\n'
        'Its output is no longer available.',
      );
    }

    final tail = args['tail'] as int?;
    final read = await jobs.read(
      id,
      offset: args['offset'] as int?,
      tailLines: tail,
      wait: Duration(seconds: args['wait_seconds'] as int? ?? 0),
      cancel: ctx.cancel,
    );

    // Позиция, с которой начинается текст: вытесненная голова — недоступна.
    final gaps = read.gaps;
    final textStart = gaps.isNotEmpty && gaps.first.$1 <= read.from
        ? gaps.first.$2
        : read.from;
    final cut = truncateHead(read.text);
    final shownTo = cut.truncated
        ? textStart + _consumedBytes(read.text, cut)
        : read.to;
    // Чтение без `tail` сдвигает курсор (D7); `tail` курсор не читает и не
    // двигает. Курсор только растёт, поэтому явный `offset` назад безопасен.
    if (tail == null) jobs.advanceCursor(id, shownTo);

    final shown = withoutTrailingNewline(cut.text);
    final text = [
      '[job $id ${jobStatusPhrase(read.job, now)}; output bytes '
          '${read.from}-$shownTo of ${read.total}; next_offset=$shownTo]',
      for (final (a, b) in gaps)
        '[Note: output bytes $a-$b are no longer available.]',
      if (shown.isEmpty) '(no new output)' else shown,
      if (shownTo < read.total)
        '[More output is available: call job_output again to continue from '
            'offset $shownTo.]',
    ].join('\n');
    return jobResult(read.job, text);
  }

  /// Сколько байт исходного потока заняла показанная часть [source].
  ///
  /// Целые строки занимают байты текста плюс разделитель; единственная строка,
  /// обрезанная по байтам, — только её показанная часть без суффикса: чтение
  /// продолжится с середины строки, но ничего не потеряет (D7).
  static int _consumedBytes(String source, Truncated cut) {
    final firstLine = source.split('\n').first;
    final midLine = cut.keptLines == 1 && cut.text != firstLine;
    if (midLine) {
      final body = cut.text.substring(
        0,
        cut.text.length - lineTruncatedSuffix.length,
      );
      return utf8.encode(body).length;
    }
    return utf8.encode(cut.text).length + 1;
  }
}
