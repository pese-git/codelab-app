import 'dart:async';

import 'package:codelab_agent_core/codelab_agent_core.dart';

/// Фейковый фоновый процесс с управляемыми чанками и выходом.
///
/// Почему: тесты `BoundedEnv`, `ListingOverlayEnv`, `JobManager` и инструментов
/// `job_*` не должны запускать настоящие процессы и ждать времени (PKG-6);
/// порядок чанков и момент выхода задаёт тест.
///
/// Как использовать: [emit] отдаёт чанк в [chunks], [exit] завершает [exited];
/// [killCalls] и [releaseCalls] считают обращения (идемпотентность `kill`
/// проверяется по счётчику). Design.md change `add-background-jobs`, D3.
final class FakeBackgroundProcess implements BackgroundProcess {
  FakeBackgroundProcess({
    int? pid = 4242,
    this.killHangs = false,
    this.killThrows = false,
    this.killThrowsSync = false,
    this.releaseThrows = false,
  }) : _pid = pid;

  /// `true` — `kill()` бросает ошибку: проверяются лог `job.kill_failed` и
  /// освобождение слота (§12, ошибки не теряются).
  final bool killThrows;

  /// Ошибка адаптера до возврата Future.
  final bool killThrowsSync;

  /// `true` — `release()` бросает ошибку (лог `job.release_failed`).
  final bool releaseThrows;

  /// `true` — `kill()` только считает вызовы и не завершает процесс, пока тест
  /// не вызовет [finishKill]: так проверяются «упрямый» процесс, срок
  /// остановки при закрытии сессии и выход посреди `kill`.
  final bool killHangs;
  final _killDone = Completer<void>();

  final int? _pid;

  /// Снимок задачи читает pid, проверка наличия не должна (D1).
  int pidReads = 0;

  @override
  int? get pid {
    pidReads++;
    return _pid;
  }

  @override
  BackgroundEnvKind get kind => BackgroundEnvKind.local;

  @override
  BackgroundOutputSource get outputSource => BackgroundOutputSource.stream;

  @override
  String? get terminalId => null;

  /// Локальный вид: менеджер `snapshot()` не зовёт (D15.2).
  @override
  Future<Result<TerminalSnapshot, ExecError>> snapshot() async =>
      const Err(ExecError(ExecErrorCode.unknown));

  final _chunks = StreamController<String>();
  final _exited = Completer<ExecExit>();

  /// Сколько раз вызван `kill()`.
  int killCalls = 0;

  /// Сколько раз вызван `release()`.
  int releaseCalls = 0;

  @override
  Stream<String> get chunks => _chunks.stream;

  @override
  Future<ExecExit> get exited => _exited.future;

  /// Отдаёт чанк вывода подписчикам.
  void emit(String chunk) => _chunks.add(chunk);

  /// Завершает процесс: закрывает поток чанков и выполняет [exited].
  Future<void> exit({int? exitCode = 0, String? signal}) async {
    if (_exited.isCompleted) return;
    _exited.complete(ExecExit(exitCode: exitCode, signal: signal));
    // Не `await`: `close()` без слушателя не завершается.
    unawaited(_chunks.close());
  }

  /// Завершает [exited] ошибкой (лог `job.exit_unknown`).
  void failExited(Object error) {
    if (!_exited.isCompleted) _exited.completeError(error);
  }

  /// Отдаёт ошибку в поток [chunks] (лог `job.output_error`).
  void emitError(Object error) => _chunks.addError(error);

  /// Завершает зависший `kill()` (режим [killHangs]) сигналом `SIGTERM`.
  Future<void> finishKill() async {
    await exit(exitCode: null, signal: 'SIGTERM');
    if (!_killDone.isCompleted) _killDone.complete();
  }

  @override
  Future<void> kill() {
    killCalls++;
    if (killThrowsSync) throw StateError('synchronous kill failure');
    return _kill();
  }

  Future<void> _kill() async {
    if (killThrows) throw StateError('kill failed');
    if (killHangs) {
      return _killDone.future;
    }
    await finishKill();
  }

  @override
  Future<void> release() async {
    releaseCalls++;
    if (releaseThrows) throw StateError('release failed');
  }
}

/// Env с портом [BackgroundShell]: запоминает вызовы `spawn` и отдаёт
/// заранее созданный [process].
///
/// Как использовать: передать в `BoundedEnv.wrap` или как `primary` в
/// `ListingOverlayEnv`; [spawnCalls] — абсолютные `cwd` дошедших вызовов.
final class FakeBackgroundShellEnv implements ExecutionEnv, BackgroundShell {
  FakeBackgroundShellEnv(this.inner, {FakeBackgroundProcess? process})
    : process = process ?? FakeBackgroundProcess();

  final MemoryExecutionEnv inner;
  final FakeBackgroundProcess process;

  /// `command @ cwd` каждого дошедшего до этого env `spawn`.
  final spawnCalls = <String>[];

  /// Параметры последнего `spawn`.
  BackgroundExecOptions? lastOptions;

  @override
  String get cwd => inner.cwd;

  @override
  Future<Result<BackgroundProcess, ExecError>> spawn(
    String command,
    BackgroundExecOptions options,
  ) async {
    spawnCalls.add('$command @ ${options.cwd}');
    lastOptions = options;
    return Ok(process);
  }

  @override
  Future<Result<String, FileError>> readText(
    String path, {
    int? line,
    int? limit,
  }) => inner.readText(path, line: line, limit: limit);

  @override
  Future<Result<void, FileError>> writeText(String path, String content) =>
      inner.writeText(path, content);

  @override
  Future<Result<FileStat, FileError>> stat(String path) => inner.stat(path);

  @override
  Future<Result<ExecResult, ExecError>> exec(
    String command,
    ExecOptions options,
  ) => inner.exec(command, options);
}
