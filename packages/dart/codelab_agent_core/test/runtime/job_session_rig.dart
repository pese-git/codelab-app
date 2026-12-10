import 'dart:async';

import 'package:codelab_agent_core/codelab_agent_core.dart';
// Прямая сборка рантайма с реестром из настоящего `ExecTool` и пробника:
// `buildAgentCore` реестр наружу не отдаёт, а тестам сессии нужен доступ к
// `ToolServices.jobs`. Это шов тестов, а не публичный API (PKG-5).
import 'package:codelab_agent_core/src/runtime/agent_runtime.dart'
    show AgentRuntimeImpl;
import 'package:codelab_agent_core/src/tools/builtin/exec.dart' show ExecTool;
import 'package:codelab_agent_core/src/tools/registry.dart' show ToolRegistry;
import 'package:codelab_agent_core/testing.dart';

import '../host/core_harness.dart' show inMemoryJournal;
import '../permissions/fake_gate.dart';
import '../subagents/subagent_rig.dart'
    show multiCallStep, oneCallStep, pumpUntil, replyStep;
import '../support/fake_background_shell.dart';
import '../support/models.dart';
import '../tools/fake_tools.dart';

/// Шаг модели, который строится в момент запроса: нужен там, где аргумент
/// вызова (id задачи) известен только из предыдущих результатов.
typedef StepOf = Map<String, Object?> Function(JobRig rig);

/// Env с обычным `exec` и фоновым `spawn`: процессы по порядку, у выбранных
/// `kill()` не возвращается до `finishKill()`.
///
/// Почему отдельно от `SpawningEnv`: сценарии закрытия сессии (agent-runtime
/// «Закрытие сессии останавливает задачи») требуют «упрямого» процесса, а
/// `SpawningEnv` создаёт только послушные.
///
/// Как использовать: `hangingKills` — индексы процессов (с нуля), чей `kill()`
/// висит; [holdSpawns], [untilSpawns], [releaseSpawns] держат `spawn` в полёте
/// для гонки со `close()` (design.md change `add-background-jobs`, D4).
final class JobTestEnv implements ExecutionEnv, BackgroundShell {
  JobTestEnv({this.hangingKills = const {}})
    : memory = MemoryExecutionEnv(cwd: '/proj');

  final Set<int> hangingKills;
  final MemoryExecutionEnv memory;
  final processes = <FakeBackgroundProcess>[];
  Completer<void>? _hold;
  final _arrivals = <(int, Completer<void>)>[];

  @override
  String get cwd => memory.cwd;

  void holdSpawns() => _hold = Completer<void>();

  void releaseSpawns() => _hold?.complete();

  Future<void> untilSpawns(int count) {
    if (processes.length >= count) return Future.value();
    final waiter = Completer<void>();
    _arrivals.add((count, waiter));
    return waiter.future;
  }

  @override
  Future<Result<BackgroundProcess, ExecError>> spawn(
    String command,
    BackgroundExecOptions options,
  ) async {
    final process = FakeBackgroundProcess(
      pid: 1000 + processes.length,
      killHangs: hangingKills.contains(processes.length),
    );
    processes.add(process);
    for (final (count, waiter) in List.of(_arrivals)) {
      if (processes.length >= count && !waiter.isCompleted) waiter.complete();
    }
    await _hold?.future;
    return Ok(process);
  }

  @override
  Future<Result<ExecResult, ExecError>> exec(
    String command,
    ExecOptions options,
  ) async => const Ok(
    ExecResult(
      exitCode: 0,
      output: 'ok',
      truncated: false,
      duration: Duration(milliseconds: 1),
    ),
  );

  @override
  Future<Result<String, FileError>> readText(
    String path, {
    int? line,
    int? limit,
  }) => memory.readText(path, line: line, limit: limit);

  @override
  Future<Result<void, FileError>> writeText(String path, String content) =>
      memory.writeText(path, content);

  @override
  Future<Result<FileStat, FileError>> stat(String path) => memory.stat(path);
}

/// Корневая сессия над настоящим `ExecTool` и `JobManager`, модель — по
/// шагам: `n`-й запрос получает `n`-й шаг (в одной сессии скрипт один).
///
/// Почему не `SubagentRig`: его скрипт выбирается по первому сообщению, а тут
/// один скрипт на все ходы сессии, и часть шагов зависит от id задачи, который
/// виден только в результате `exec` (поэтому [StepOf]). Менеджер задач
/// сессии достаётся через вызов пробника `probe` ([jobs]): публичного
/// доступа к нему у рантайма нет, а очередь уведомлений проверяется по нему.
///
/// Как использовать: шаги — `Map` (как в `ScriptedStreamFunction`) или
/// [StepOf]; [bgStep] — вызов фонового `exec` вместе с пробником; время —
/// `FakeClock`: шаг с `delayMs` ждёт `clock.elapse`.
final class JobRig {
  JobRig({required this.steps, JobTestEnv? env}) : env = env ?? JobTestEnv() {
    probe = FakeTool(
      'probe',
      onExecute: (args, ctx) {
        jobs = ctx.services.jobs;
        return const ToolExecutionResult([TextContent('probe')]);
      },
    );
    runtime = AgentRuntimeImpl(
      profile: HostProfile.of('embedded-app-desktop').narrowed({
        ...inMemoryJournal,
        HostCapability.fileListing: const CapabilityOff('тест без листинга'),
      }),
      services: AgentCoreServices(
        baseEnv: this.env,
        gate: FakeGate(),
        logger: logger,
        clock: clock,
        ids: SequentialIdGenerator(),
        sessions: store,
      ),
      config: CoreConfig(defaultModel: subagentTestModel),
      registry: ToolRegistry()
        ..register(ExecTool())
        ..register(probe),
      stream: _stream,
    );
  }

  final List<Object> steps;
  final JobTestEnv env;
  final clock = FakeClock();
  final logger = RecordingLogger();
  final store = MemorySessionStore();
  final contexts = <LlmContext>[];
  final events = <AgentEvent>[];
  late final FakeTool probe;
  late final AgentRuntimeImpl runtime;
  late AgentSession session;

  /// Менеджер задач сессии: известен после первого вызова пробника.
  JobManager? jobs;

  AssistantMessageEventStream _stream(
    ModelRef ref,
    LlmContext context, {
    CancelToken? cancel,
  }) {
    contexts.add(context);
    final entry = steps[contexts.length - 1];
    final step = entry is StepOf
        ? entry(this)
        : (entry as Map<String, Object?>);
    return ScriptedStreamFunction.fromJson({
      'steps': [step],
    }, clock: clock).call(ref, context, cancel: cancel);
  }

  Future<AgentSession> open() async {
    session = await runtime.createSession(SessionSpec(cwd: '/proj'));
    session.events.listen(events.add);
    return session;
  }

  Future<TurnResult> run(String text) => session.prompt([TextContent(text)]);

  /// Журнал корневой сессии текстом JSONL.
  String get journal => store.textOf(session.id)!;

  /// Сколько записей журнала с `origin: "job_notice"`.
  int get noticeRecords =>
      RegExp(r'"origin":"job_notice"').allMatches(journal).length;

  /// Ждёт, пока модель получит [count]-й запрос.
  Future<void> untilRequests(int count) => pumpUntil(
    () => contexts.length >= count,
    reason: 'the model did not get request $count',
  );

  /// id последней запущенной задачи из результата `exec` в запросе.
  String get jobId {
    final text = contexts.last.messages
        .whereType<ToolResultMessage>()
        .expand((m) => m.content.whereType<TextContent>())
        .map((b) => b.text)
        .join('\n');
    return RegExp(r'Started background job (\S+):').allMatches(text).last[1]!;
  }
}

/// Шаг: фоновый `exec` [command] и пробник в одном ответе.
Map<String, Object?> bgStep(String command, {String callId = 'bg'}) =>
    multiCallStep([
      (callId, 'exec', {'command': command, 'run_in_background': true}),
      ('pr-$callId', 'probe', const {}),
    ]);

/// Шаг: пробник; [delayMs] держит ответ модели на часах теста.
Map<String, Object?> probeStep({int? delayMs, String callId = 'pr'}) =>
    oneCallStep(callId, 'probe', const {}, delayMs: delayMs);

/// Шаг: текстовый ответ, возможно с задержкой на часах теста.
Map<String, Object?> textStep(String text, {int? delayMs}) =>
    replyStep(text, delayMs: delayMs);

/// Текст всех блоков пользовательского сообщения.
String userText(UserMessage m) =>
    m.content.whereType<TextContent>().map((b) => b.text).join('\n');

/// Тексты сообщений `user` запроса по порядку.
List<String> userTexts(LlmContext context) => [
  for (final m in context.messages.whereType<UserMessage>()) userText(m),
];

/// Тексты уведомлений о задачах в запросе.
List<String> noticesIn(LlmContext context) => [
  for (final t in userTexts(context))
    if (t.startsWith('<job-notice')) t,
];

/// Шаг: два фоновых `exec` и пробник в одном ответе.
Map<String, Object?> twoBgStep() => multiCallStep([
  ('a', 'exec', {'command': 'npm run a', 'run_in_background': true}),
  ('b', 'exec', {'command': 'npm run b', 'run_in_background': true}),
  ('pr', 'probe', const {}),
]);
