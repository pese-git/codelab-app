import '../cancel/cancel_token.dart';
import '../env/execution_env.dart';
import '../jobs/job_manager.dart';
import '../llm/messages.dart';
import '../llm/stream_function.dart';
import '../loop/agent_events.dart';
import '../subagents/subagent_model.dart';
import '../util/canonical_json.dart';
import '../util/clock.dart';
import '../util/logger.dart';
import 'misuse.dart';
import 'tasks/task_list.dart';

/// Contract of a tool (`agent-core-architecture` §6.2): an object that
/// describes itself to the model and runs over [ExecutionEnv]. Built-in,
/// MCP and plugin tools share one registry and one execution point
/// (TOOL-1).

/// `exec` by default (TOOL-5); `network` — a model-chosen address (after
/// MVP).
enum ToolTier { read, write, network, exec }

enum ToolExecutionMode { parallel, sequential }

/// = ACP `ToolKind`.
enum ToolKind { read, edit, delete, move, search, execute, think, fetch, other }

enum ContentTrust { trusted, untrusted }

/// Контракт инструмента (`agent-core-architecture` §6.2).
///
/// Почему: встроенные, MCP- и плагинные инструменты должны проходить одну
/// точку исполнения — с валидацией, разрешениями, блокировкой пути,
/// усечением и оградой (TOOL-1). Поэтому инструмент только описывает себя и
/// исполняет действие, а всё общее делает `ToolExecutor`.
///
/// Как использовать: подкласс задаёт [name], [description], [parameters] и
/// [execute]; остальные члены имеют значения по умолчанию. Экземпляр
/// регистрируется в `ToolRegistry`; вызывать [execute] напрямую нельзя.
abstract base class AgentTool {
  String get name;
  String get description;

  /// JSON Schema объекта (подмножество §6.3.2).
  Map<String, Object?> get parameters;

  /// По умолчанию `exec` (TOOL-5): неизвестный инструмент считается самым
  /// опасным.
  ToolTier get tier => ToolTier.exec;
  ToolExecutionMode? get executionMode => null;
  ToolKind get kind => ToolKind.other;

  ContentTrust outputTrust(Map<String, Object?> args) => ContentTrust.untrusted;

  /// Заголовок, места и diff вызова для клиента и для запроса разрешения;
  /// может читать env из [ctx]. [args] бывают сырыми (до валидации), поэтому
  /// исключение здесь не ошибка: заголовком станет имя инструмента.
  Future<ToolPresentation> present(
    Map<String, Object?> args,
    ToolContext ctx,
  ) async => ToolPresentation(title: name);

  /// Шаблон «разрешить всегда» (§7.5); по умолчанию — канонический JSON
  /// аргументов. [cwd] — корень сессии: пути шаблона относительны ему.
  String permissionPattern(Map<String, Object?> args, String cwd) =>
      canonicalJson(args);

  /// Проверка аргументов до разрешений: английский текст ошибки для модели
  /// или `null`. Без побочных эффектов (PERM-1).
  String? preflight(Map<String, Object?> args) => null;

  /// Путь, который точка исполнения держит под `PathLock` сессии на время
  /// [execute] (§6.3.4, TOOL-7); `null` — блокировка не нужна.
  ///
  /// Почему член контракта: блокировку берёт точка исполнения, а какой путь
  /// меняет вызов, знает только инструмент. [args] — сырые аргументы
  /// модели: место в очереди занимается ещё до валидации, в порядке ответа.
  /// Переопределяют `write` и `edit`.
  String? lockPath(Map<String, Object?> args) => null;

  /// Инструмент усекает вывод сам, со своим уведомлением (§6.3.5); иначе
  /// точка исполнения усекает голову с общим уведомлением (TOOL-9).
  bool get truncatesOutput => false;

  ToolTier tierOf(Map<String, Object?> args) => tier;
  ToolKind kindOf(Map<String, Object?> args) => kind;
  ToolExecutionMode? executionModeOf(Map<String, Object?> args) =>
      executionMode;
  bool offersAllowAlways(Map<String, Object?> args) => true;

  /// Исполняет вызов с провалидированными и приведёнными [args] (TOOL-2);
  /// вызывается только единой точкой исполнения (TOOL-1).
  Future<ToolExecutionResult> execute(
    Map<String, Object?> args,
    ToolContext ctx,
  );

  ToolSchema toSchema() =>
      ToolSchema(name: name, description: description, parameters: parameters);
}

/// Всё, что инструмент получает на один вызов, кроме аргументов.
///
/// Почему отдельный объект: сигнатура [AgentTool.execute] не должна
/// меняться, когда следующие этапы добавляют сервисы (§6.2).
///
/// Как использовать: создаёт только точка исполнения при объявлении вызова;
/// инструмент читает поля и не хранит контекст после вызова.
final class ToolContext {
  ToolContext({
    required this.env,
    required this.cancel,
    required this.onUpdate,
    required this.toolCallId,
    required this.services,
    List<String> stepTools = const [],
    this.misuse,
    this.supportsImages = false,
    this.onTerminal,
  }) : stepTools = List.unmodifiable(stepTools);

  /// Всегда ограниченный env сессии (ENV-2).
  final ExecutionEnv env;
  final CancelToken cancel;

  /// Частичный результат для клиента (`ToolCallProgress`).
  final void Function(ToolExecutionResult partial) onUpdate;

  /// Терминал клиента, в котором идёт команда: точка исполнения отдаёт его
  /// клиенту `ToolCallProgress` с `ToolCallTerminal`, а ACP-проекция — блоком
  /// `{"type":"terminal"}` вызова (§13.7). `exec` передаёт его в
  /// `ExecOptions.onTerminal`; `null` — терминал никому не нужен.
  final void Function(String terminalId)? onTerminal;

  /// Заголовок, места и diff вызова, уже построенные `present()` для
  /// `ToolCallStarted`; ставит точка исполнения. Политика разрешений берёт
  /// их для запроса, а не зовёт `present()` второй раз: через ACP-клиента
  /// каждый вызов — лишний кадр `fs/read_text_file` (design.md change
  /// `add-dart-agent-acp-server`, D15). `null` — ещё не построены.
  ToolPresentation? presentation;
  final String toolCallId;
  final ToolServices services;

  /// Имена схем текущего шага: текст для модели упоминает только те
  /// инструменты, которые она может вызвать (§6.4).
  final List<String> stepTools;

  /// Предохранитель неверных вызовов хода (§6.3.7); один на ход, его
  /// создаёт цикл. `null` — выключен.
  final MisuseBreaker? misuse;

  /// Модель текущего шага принимает картинки (`ModelRef.supportsImages`):
  /// без этого `read` не отдаёт `ImageContent` (§6.4, шаг 2).
  final bool supportsImages;
}

/// Сервисы сессии для инструментов; следующие этапы добавляют поля
/// (`spill`, `jobs` — этап 3; после MVP — §17).
///
/// Как использовать: сессия создаёт один экземпляр и передаёт его точке
/// исполнения; все вызовы сессии видят одни и те же сервисы.
final class ToolServices {
  ToolServices({
    required this.clock,
    required this.logger,
    ApprovalWaitMeter? approvalWait,
    TaskList? tasks,
    this.jobs,
  }) : approvalWait = approvalWait ?? ApprovalWaitMeter(),
       tasks = tasks ?? SessionTaskList();

  final Clock clock;
  final Logger logger;

  /// Время ожидания человека: не входит во время хода (§5.2, design.md D6).
  final ApprovalWaitMeter approvalWait;

  /// Список задач дерева для `task_*` (`agent-core/17-16-task-list.md`
  /// §17.16.2; change `add-subagents-and-tasks`, D13). Сессия кладёт сюда
  /// `SessionTaskList` с публикацией `TaskListChanged`.
  final TaskList tasks;

  /// Фоновые задачи сессии (`agent-core/17-9-background-commands.md`
  /// §17.9.2.2; change `add-background-jobs`, D4). `null` — фонового режима у
  /// сессии нет (capability выключена, дочерняя сессия, env без
  /// `BackgroundShell`): тогда нет ни параметра `run_in_background`, ни
  /// инструментов `job_*` (HOST-4).
  final JobManager? jobs;
}

/// Счётчик времени ожидания человека в текущем ходе корня.
///
/// Почему: параллельная группа инструментов запрашивает одобрения одновременно,
/// а сумма длительностей вычитала из времени хода больше настенного времени;
/// кроме того, открытое ожидание должно останавливать время хода сразу, а не
/// после ответа (`agent-loop` «Бюджет хода», `fix-usage-pane-live-cards` D6,
/// Q3 (а), Q4 (а); `05-agent-loop.md` §5.2).
///
/// Для чего: итог — длина объединения интервалов ожидания, поэтому
/// пересекающиеся ожидания считаются один раз.
///
/// Как использовать: `PermissionPolicy` вызывает [begin] перед запросом и
/// [end] в `finally` (отмена тоже закрывает ожидание); цикл читает
/// [totalAt] с текущим временем; в начале хода вызывается [reset]. Счётчик
/// потомка свой, ожидание потомка время корня не останавливает.
///
/// Инвариант без дескриптора: у пары [begin]/[end] нет токена, поэтому
/// «отставший» [end] прошлого хода после [reset] закрыл бы чужое ожидание.
/// Это недостижимо: ход дожидается всех вызовов инструментов, а `finally`
/// политики выполняется до `TurnEnded`, то есть до следующего [reset]. Если
/// бы такое случилось, ошибка уходит в сторону более строгого лимита
/// (ожидание считается короче, активное время — больше), а не мягкого.
final class ApprovalWaitMeter {
  var _closed = Duration.zero;
  var _open = 0;
  DateTime? _busySince;

  /// Начало ожидания в момент [at]; вложенные и параллельные допустимы.
  void begin(DateTime at) {
    if (_open == 0) _busySince = at;
    _open++;
  }

  /// Конец одного ранее начатого ожидания в момент [at]; лишний вызов
  /// без пары игнорируется.
  void end(DateTime at) {
    if (_open == 0) return;
    _open--;
    if (_open == 0) {
      _closed += at.difference(_busySince!);
      _busySince = null;
    }
  }

  /// Суммарное ожидание на момент [now]: закрытые отрезки плюс открытый.
  Duration totalAt(DateTime now) {
    final since = _busySince;
    return since == null ? _closed : _closed + now.difference(since);
  }

  /// Вызывается циклом в начале хода.
  void reset() {
    _closed = Duration.zero;
    _open = 0;
    _busySince = null;
  }
}

final class ToolExecutionResult {
  const ToolExecutionResult(
    this.content, {
    this.diffs = const [],
    this.isError = false,
  });

  /// [TextContent] and [ImageContent].
  final List<ContentBlock> content;

  /// One per changed file.
  final List<FileDiff> diffs;

  /// The tool reports an error without an exception.
  final bool isError;
}

final class ToolPresentation {
  const ToolPresentation({
    required this.title,
    this.locations = const [],
    this.diffs = const [],
    this.subagent,
  });

  /// Признак вызова `agent`: id и тип, зарезервированные до
  /// `ToolCallStarted` (design.md change `add-subagents-and-tasks`, D28).
  final SubagentCallRef? subagent;

  final String title;
  final List<Location> locations;
  final List<FileDiff> diffs;
}

final class Location {
  const Location(this.path, {this.line});

  /// Absolute path.
  final String path;
  final int? line;

  @override
  bool operator ==(Object other) =>
      other is Location && other.path == path && other.line == line;

  @override
  int get hashCode => Object.hash(path, line);

  @override
  String toString() => 'Location($path${line == null ? '' : ':$line'})';
}

final class FileDiff {
  const FileDiff({
    required this.path,
    required this.oldText,
    required this.newText,
  });

  /// Absolute path.
  final String path;

  /// `null` — a new file.
  final String? oldText;
  final String newText;

  @override
  bool operator ==(Object other) =>
      other is FileDiff &&
      other.path == path &&
      other.oldText == oldText &&
      other.newText == newText;

  @override
  int get hashCode => Object.hash(path, oldText, newText);

  @override
  String toString() => 'FileDiff($path)';
}

/// Content of a call update for the client (= ACP `ToolCallContent`).
sealed class ToolCallContent {
  const ToolCallContent();
}

final class ToolCallBlock extends ToolCallContent {
  const ToolCallBlock(this.block);

  final ContentBlock block;
}

final class ToolCallDiff extends ToolCallContent {
  const ToolCallDiff(this.diff);

  final FileDiff diff;
}

final class ToolCallTerminal extends ToolCallContent {
  const ToolCallTerminal(this.terminalId);

  final String terminalId;
}

/// Thrown by a tool that stopped on cancel and has its own text for the
/// model (`exec`: `[Command was cancelled after <t> s]`): outcome
/// `cancelled` with [content].
final class ToolCancelled implements Exception {
  const ToolCancelled(this.content);

  final List<ContentBlock> content;
}

final class ToolExecutionOutcome {
  ToolExecutionOutcome({
    required this.message,
    required this.outcome,
    List<FileDiff> diffs = const [],
  }) : diffs = List.unmodifiable(diffs);

  final ToolResultMessage message;
  final ToolOutcome outcome;
  final List<FileDiff> diffs;
}
