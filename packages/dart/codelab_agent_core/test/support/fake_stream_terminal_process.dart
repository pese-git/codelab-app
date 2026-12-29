import 'dart:async';

import 'package:codelab_agent_core/codelab_agent_core.dart';

/// Фейковый терминальный процесс с потоком вывода (`kind: terminal`,
/// `outputSource: stream`, модель A).
///
/// Почему отдельный фейк: [FakeTerminalProcess] моделирует запасной путь с
/// опросом (`chunks` пуст, выход виден в `snapshot()`), а процесс с
/// расширением `terminalEvents` отдаёт вывод и выход потоком, как локальный
/// (design.md change `stream-background-job-output`, D4, D6).
///
/// Как использовать: [emit] — принятый `_codelab/terminal/output`; [exit] —
/// принятый `_codelab/terminal/exit` (поток закрывается раньше `exited`, как
/// требует D6); [disconnect] — разрыв соединения (`ExecExit.lost()`).
/// [calls] — порядок обращений (`snapshot`, `kill`, `release`): `snapshot`
/// в нём — нарушение пути потока. [exitsOnKill] — клиент отвечает на
/// `terminal/kill` выходом процесса; `false` — выход не приходит, и менеджер
/// обязан остановиться по сроку `killTimeout`.
final class FakeStreamTerminalProcess implements BackgroundProcess {
  FakeStreamTerminalProcess({
    this.terminalId = 'term-1',
    this.exitsOnKill = true,
    this.killThrows = false,
    this.releaseHangs = false,
  });

  @override
  final String? terminalId;

  /// Клиент завершает процесс в ответ на `kill()`.
  final bool exitsOnKill;

  /// `kill()` бросает: сигнал мог не уйти, `exit` ждать нечего (D6).
  final bool killThrows;

  /// `release()` не отвечает: срок остановки не должен продлеваться (D6).
  final bool releaseHangs;

  @override
  BackgroundEnvKind get kind => BackgroundEnvKind.terminal;

  @override
  BackgroundOutputSource get outputSource => BackgroundOutputSource.stream;

  @override
  int? get pid => null;

  /// Обращения к процессу по порядку: `snapshot`, `kill`, `release`.
  final calls = <String>[];

  int get snapshotCalls => calls.where((c) => c == 'snapshot').length;
  int get releaseCalls => calls.where((c) => c == 'release').length;
  int get killCalls => calls.where((c) => c == 'kill').length;

  final _chunks = StreamController<String>();
  final _exited = Completer<ExecExit>();

  @override
  Stream<String> get chunks => _chunks.stream;

  @override
  Future<ExecExit> get exited => _exited.future;

  /// Принятый кусок вывода.
  void emit(String text) => _chunks.add(text);

  /// Принятый выход процесса: сначала закрывается `chunks`, затем `exited`.
  void exit({int? exitCode = 0, String? signal}) {
    if (_exited.isCompleted) return;
    unawaited(_chunks.close());
    _exited.complete(ExecExit(exitCode: exitCode, signal: signal));
  }

  /// Разрыв соединения, создавшего терминал.
  void disconnect() {
    if (_exited.isCompleted) return;
    unawaited(_chunks.close());
    _exited.complete(const ExecExit.lost());
  }

  @override
  Future<Result<TerminalSnapshot, ExecError>> snapshot() async {
    calls.add('snapshot');
    return const Err(ExecError(ExecErrorCode.unknown));
  }

  @override
  Future<void> kill() async {
    calls.add('kill');
    if (killThrows) throw StateError('kill failed');
    if (exitsOnKill) exit(exitCode: null, signal: 'SIGTERM');
  }

  @override
  Future<void> release() async {
    calls.add('release');
    if (releaseHangs) await Completer<void>().future;
  }
}
