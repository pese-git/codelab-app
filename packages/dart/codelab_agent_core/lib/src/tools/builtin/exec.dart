import '../../env/background_shell.dart';
import '../../env/execution_env.dart';
import '../../jobs/job_types.dart';
import '../../llm/messages.dart';
import '../../util/posix_path.dart';
import '../../util/result.dart';
import '../../prompts/prompts.g.dart';
import '../agent_tool.dart';
import '../fence.dart';
import '../truncate.dart';
import 'common.dart';

const _defaultTimeout = 120;
const _maxTimeout = 3600;

/// `exec` — команда оболочки (`agent-core-architecture` §6.4).
///
/// Почему ненулевой код выхода — ошибка с выводом: для модели это данные
/// (что упало и почему), а не сбой инструмента.
///
/// Как использовать: модель передаёт `command` и при необходимости `timeout`
/// и `cwd`; инструмент регистрируется при включённой capability `shellExec`.
///
/// Таймаут (design.md change `add-background-jobs`, D10): результат честно
/// говорит, что команда не завершилась и успехом или «работающим» процессом её
/// считать нельзя; префикс `[Command timed out after <t> s and was terminated`
/// сохранён для поиска в журналах. Если у сессии есть фоновый режим
/// ([backgroundEnabled], то есть в схеме есть `run_in_background`), последней
/// строкой идёт подсказка про фон; без него подсказки нет — инструмент не
/// называет недоступных возможностей (§6.4).
///
/// Фоновый режим (design.md change `add-background-jobs`, D2, D4, D12;
/// `17-9-background-commands.md` §17.9.3): при [backgroundEnabled] схема
/// получает `run_in_background`, а вызов с ним не ждёт выхода процесса — после
/// разрешения (единая точка исполнения, JOB-1) инструмент спрашивает
/// `jobs.startRefusal()`, запускает процесс через `BackgroundShell` ограниченного
/// env и отдаёт его `JobManager.start`. `timeout` фоновой команды берётся из
/// `jobs.max_duration` ([backgroundMaxDuration]): умолчание и предел те же, а
/// 3600 с обычного `exec` к ней не применяются (D12).
///
/// Подсказка Q23 (design.md change `add-agent-skills`, D5, D17): если env
/// сессии — клиент ACP, он отклонит `cwd` вне рабочей папки, поэтому `cwd` в
/// каталоге навыка инструмент отклоняет сам, до вызова env, и подсказывает
/// запустить скрипт по абсолютному пути. [readOnlyRoots] и
/// [execInReadOnlyRoots] рантайм передаёт на сессию (`SkillCatalog.readOnlyRoots`
/// и признак локального исполнения); без корней инструмент прежний, а
/// `BoundedEnv` остаётся последним рубежом.
final class ExecTool extends AgentTool {
  ExecTool({
    List<String> readOnlyRoots = const [],
    this.execInReadOnlyRoots = false,
    this.backgroundEnabled = false,
    this.backgroundMaxDuration = const Duration(hours: 8),
  }) : readOnlyRoots = List.unmodifiable(readOnlyRoots);

  /// Каталоги навыков вне рабочей папки сессии.
  final List<String> readOnlyRoots;

  /// Env сессии исполняет команды на машине агента: `cwd` в навыке допустим.
  final bool execInReadOnlyRoots;

  /// У сессии есть фоновый режим: к тексту таймаута добавляется подсказка
  /// `run_in_background` (D10). Рантайм выставляет флаг вместе с параметром схемы.
  final bool backgroundEnabled;

  /// `jobs.max_duration` сессии: умолчание и верхняя граница `timeout`
  /// фоновой команды и срок жизни задачи (D12). Сессия передаёт значение из
  /// снимка конфигурации, взятого при открытии, поэтому `reloadConfig` схему
  /// шага не меняет. Без фонового режима не используется.
  final Duration backgroundMaxDuration;

  @override
  String get name => 'exec';

  @override
  String get description => Prompts.toolDescriptionsExec.render(const {});

  /// Без фонового режима схема побайтово прежняя (agent-tools «Схема без
  /// фонового режима»): параметра нет, а текст `timeout` старый.
  @override
  Map<String, Object?> get parameters => {
    'type': 'object',
    'properties': {
      'command': {'type': 'string', 'description': 'Shell command to run.'},
      'timeout': {
        'type': 'integer',
        'description': backgroundEnabled
            ? 'Timeout in seconds. Default 120, maximum 3600. For a '
                  'background command the default and the maximum are '
                  '${backgroundMaxDuration.inSeconds}.'
            : 'Timeout in seconds. Default 120, maximum 3600.',
      },
      'cwd': {
        'type': 'string',
        'description':
            'Working directory, relative to the workspace root. Default: root.',
      },
      if (backgroundEnabled)
        'run_in_background': {
          'type': 'boolean',
          'default': false,
          'description':
              'Start the command in the background and return at once with a '
              'job id. Use it for dev servers, watchers and other commands '
              'that run until stopped. You will receive a notice when the '
              'command exits. Read its output with job_output and stop it '
              'with job_kill. Stop background commands you no longer need '
              'before you finish.',
        },
    },
    'required': ['command'],
  };

  @override
  ToolTier get tier => ToolTier.exec;

  @override
  ToolKind get kind => ToolKind.execute;

  @override
  bool get truncatesOutput => true;

  /// A network command brings third-party text (§6.3.6, §10.6).
  @override
  ContentTrust outputTrust(Map<String, Object?> args) =>
      isNetworkCommand('${args['command']}')
      ? ContentTrust.untrusted
      : ContentTrust.trusted;

  /// Шаблон «разрешить всегда» не зависит от `run_in_background` (JOB-1,
  /// D6): решение по команде действует и для обычного, и для фонового
  /// запуска, а критические шаблоны спрашиваются одинаково.
  @override
  String permissionPattern(Map<String, Object?> args, String cwd) =>
      '${args['command']}'.trim();

  /// Фоновый запуск отличается только заголовком вопроса — человек должен
  /// видеть, что команда останется работать (JOB-1, D6).
  @override
  Future<ToolPresentation> present(
    Map<String, Object?> args,
    ToolContext ctx,
  ) async => ToolPresentation(
    title: _wantsBackground(args)
        ? 'Run in background: ${args['command']}'
        : '${args['command']}',
  );

  /// Параметр действует только при фоновом режиме сессии: без него схемы
  /// параметра нет, а значение, пришедшее мимо схемы, игнорируется.
  bool _wantsBackground(Map<String, Object?> args) =>
      backgroundEnabled && args['run_in_background'] == true;

  @override
  Future<ToolExecutionResult> execute(
    Map<String, Object?> args,
    ToolContext ctx,
  ) async {
    final command = args['command']! as String;
    final cwd = args['cwd'] as String? ?? '.';
    final notes = <String>[];
    final background = _wantsBackground(args);
    // D12: у фоновой команды и умолчание, и предел — `jobs.max_duration`.
    final maxTimeout = background
        ? backgroundMaxDuration.inSeconds
        : _maxTimeout;
    var timeout =
        args['timeout'] as int? ?? (background ? maxTimeout : _defaultTimeout);
    if (timeout < 1 || timeout > maxTimeout) {
      timeout = timeout < 1 ? 1 : maxTimeout;
      notes.add(
        '[Note: timeout must be within 1..$maxTimeout seconds; using $timeout.]',
      );
    }
    if (!execInReadOnlyRoots && readOnlyRoots.isNotEmpty) {
      final abs = normalizePath(ctx.env.cwd, cwd);
      if (abs != null && readOnlyRoots.any((r) => isInside(r, abs))) {
        return errorResult(
          'The working directory $cwd is outside the client workspace; run '
          'the skill script by its absolute path from the skill block, with '
          'the workspace as the working directory.',
        );
      }
    }
    if (background) {
      return _startBackground(
        command,
        cwd,
        Duration(seconds: timeout),
        notes,
        args,
        ctx,
      );
    }
    final result = await ctx.env.exec(
      command,
      ExecOptions(
        cwd: cwd,
        timeout: Duration(seconds: timeout),
        cancel: ctx.cancel,
        onOutput: (chunk) =>
            ctx.onUpdate(ToolExecutionResult([TextContent(chunk)])),
        onTerminal: ctx.onTerminal,
      ),
    );
    switch (result) {
      case Ok(:final value):
        final failed = value.exitCode != 0;
        final text = _join([
          if (value.output.isEmpty && !failed)
            '(no output)'
          else
            _tail(value.output),
          if (failed)
            '[Command exited with ${value.exitCode == null ? 'signal ${value.signal}' : 'code ${value.exitCode}'}]',
          ...notes,
        ]);
        return ToolExecutionResult([TextContent(text)], isError: failed);
      case Err(:final error):
        return _failure(error, cwd, ctx, notes, backgroundEnabled);
    }
  }

  /// Ветка запуска в фоне (`17-9-background-commands.md` §17.9.3, шаги 4–9).
  ///
  /// Порядок важен: `startRefusal()` до `spawn` — чтобы не создавать процесс
  /// заведомо зря; `start` повторяет проверку, потому что между фазами был
  /// `await spawn` (D4, «Гонка за последний слот»), и при отказе сам
  /// останавливает и отпускает процесс. Доверие вывода фиксируется здесь, на
  /// всю жизнь задачи (D7).
  Future<ToolExecutionResult> _startBackground(
    String command,
    String cwd,
    Duration maxDuration,
    List<String> notes,
    Map<String, Object?> args,
    ToolContext ctx,
  ) async {
    final jobs = ctx.services.jobs;
    final env = ctx.env;
    final shell = switch (env) {
      final BackgroundShell s => s,
      _ => null,
    };
    if (jobs == null || shell == null) {
      return errorResult(
        _join([
          'Background commands are not available in this environment.',
          ...notes,
        ]),
      );
    }
    final refusal = jobs.startRefusal();
    if (refusal != null) return errorResult(_join([refusal, ...notes]));
    final spawned = await shell.spawn(
      command,
      BackgroundExecOptions(
        cwd: cwd,
        outputByteLimit: jobs.bufferBytes,
        onTerminal: ctx.onTerminal,
      ),
    );
    if (spawned case Err(:final error)) {
      return _failure(error, cwd, ctx, notes, backgroundEnabled);
    }
    final process = (spawned as Ok<BackgroundProcess, ExecError>).value;
    final started = await jobs.start(
      JobSpec(
        toolCallId: ctx.toolCallId,
        command: command,
        cwd: normalizePath(env.cwd, cwd) ?? cwd,
        maxDuration: maxDuration,
        trust: outputTrust(args),
      ),
      process,
    );
    return switch (started) {
      Ok(:final value) => ToolExecutionResult([
        TextContent(
          _join([
            'Started background job ${value.id}: $command. You will receive '
                'a notice when it exits. Use job_output to read its output and '
                'job_kill to stop it.',
            ...notes,
          ]),
        ),
      ]),
      Err(:final error) => errorResult(_join([error, ...notes])),
    };
  }

  static ToolExecutionResult _failure(
    ExecError error,
    String cwd,
    ToolContext ctx,
    List<String> notes,
    bool backgroundEnabled,
  ) {
    final seconds = ((error.duration ?? Duration.zero).inMilliseconds / 1000)
        .toStringAsFixed(1);
    final text = switch (error.code) {
      ExecErrorCode.timeout => _join([
        _tail(error.outputTail),
        '[Command timed out after $seconds s and was terminated. It did not '
            'finish: do not report it as successful or as still running.]',
        if (backgroundEnabled)
          '[Note: for a command that keeps running until stopped, such as a dev '
              'server, a file watcher or an app run command, call exec again '
              'with run_in_background: true.]',
      ]),
      ExecErrorCode.aborted => _join([
        _tail(error.outputTail),
        '[Command was cancelled after $seconds s]',
      ]),
      ExecErrorCode.shellUnavailable =>
        'Shell commands are not available in this environment.',
      ExecErrorCode.outsideWorkspace => 'Path is outside the workspace: $cwd',
      ExecErrorCode.spawnFailed =>
        'Command failed to start: ${error.message ?? error.code.name}',
      ExecErrorCode.unknown => _join([
        _tail(error.outputTail),
        '[Command outcome unknown: ${error.message ?? error.code.name}. '
            'Check for side effects before retrying.]',
      ]),
    };
    if (error.code == ExecErrorCode.aborted) {
      throw ToolCancelled([
        TextContent(_join([text, ...notes])),
      ]);
    }
    return errorResult(_join([text, ...notes]));
  }

  static String _tail(String output) {
    final cut = truncateTail(output);
    return cut.truncated
        ? '${cut.text}\n${TruncationNotices.exec(kept: cut.keptLines, total: cut.totalLines)}'
        : cut.text;
  }

  static String _join(List<String> parts) {
    final kept = [
      for (final p in parts)
        if (p.isNotEmpty) p,
    ];
    return kept.join('\n');
  }
}
