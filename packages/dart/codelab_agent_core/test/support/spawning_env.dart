import 'dart:async';

import 'package:codelab_agent_core/codelab_agent_core.dart';

import 'fake_background_shell.dart';

/// Env с обычным `exec` и фоновым `spawn`, который выдаёт по новому
/// [FakeBackgroundProcess] на каждый вызов.
///
/// Почему отдельно от `FakeBackgroundShellEnv`: тот отдаёт один общий процесс и
/// возвращается мгновенно, а тесты инструментов фона (`exec`, `job_output`,
/// `job_kill`, «Гонка за последний слот») должны различать процессы и держать
/// два `spawn` в полёте одновременно (design.md change `add-background-jobs`,
/// D4, фаза 1 и 2).
///
/// Как использовать: передать в `ExecutorHarness.create(base: …)`.
/// [spawnCalls] — `command @ cwd` (cwd уже абсолютный: его даёт `BoundedEnv`),
/// [commands] — команды обычного `exec`, [processes] — выданные процессы по
/// порядку. Для гонки: [holdSpawns] включает ожидание, [untilSpawns] ждёт
/// прихода `n` вызовов, [releaseSpawns] отпускает все.
final class SpawningEnv implements ExecutionEnv, BackgroundShell {
  SpawningEnv({String cwd = '/proj', this.hangingKills = const {}})
    : memory = MemoryExecutionEnv(cwd: cwd);

  /// Индексы процессов (с нуля), чей `kill()` не возвращается до
  /// `finishKill()`: сценарии закрытия сессии требуют «упрямого» процесса.
  final Set<int> hangingKills;

  /// Файлы env: рабочая папка из памяти, нужна `BoundedEnv.wrap`.
  final MemoryExecutionEnv memory;

  @override
  String get cwd => memory.cwd;

  final spawnCalls = <String>[];
  final commands = <String>[];
  final processes = <FakeBackgroundProcess>[];

  /// Если задан, `spawn` возвращает эту ошибку вместо процесса.
  ExecError? spawnError;

  /// Если задан, следующий `spawn` отдаёт этот процесс (например, терминал
  /// клиента, `kind: terminal`) вместо `FakeBackgroundProcess`; в
  /// [processes] он не попадает.
  BackgroundProcess? nextProcess;

  Completer<void>? _hold;
  final _arrivals = <(int, Completer<void>)>[];

  /// Следующие `spawn` ждут [releaseSpawns].
  void holdSpawns() => _hold = Completer<void>();

  /// Отпускает ждущие `spawn` в порядке их прихода.
  void releaseSpawns() => _hold?.complete();

  /// Завершается, когда в `spawn` пришло не меньше [count] вызовов.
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
    spawnCalls.add('$command @ ${options.cwd}');
    final error = spawnError;
    if (error != null) return Err(error);
    final custom = nextProcess;
    if (custom != null) {
      nextProcess = null;
      return Ok(custom);
    }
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
  ) async {
    commands.add(command);
    return const Ok(
      ExecResult(
        exitCode: 0,
        output: 'ok',
        truncated: false,
        duration: Duration(milliseconds: 1),
      ),
    );
  }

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
