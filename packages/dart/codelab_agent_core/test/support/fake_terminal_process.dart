import 'dart:async';

import 'package:codelab_agent_core/codelab_agent_core.dart';

/// Ответ `terminal/output` для сценариев ручного режима.
Result<TerminalSnapshot, ExecError> terminalSnap(
  String output, {
  bool truncated = false,
  ExecExit? exit,
}) => Ok(TerminalSnapshot(output: output, truncated: truncated, exit: exit));

/// Фейковый терминальный процесс (`kind: terminal`, D15.2).
///
/// Почему не `FakeBackgroundProcess` из `test/support`: ему в 3.4 добавят
/// `kind: local` и `snapshot()`, а терминальному виду нужна своя модель —
/// `chunks` пуст, `exited` завершается только разрывом, выход приходит в
/// `snapshot()`.
///
/// Для чего: общий фейк тестов `JobManager` (`jobs/job_manager_terminal_test`,
/// задача 3.2a) и инструмента `job_kill` (`tools/job_kill_test`, 3.2b); общий
/// порядок обращений [calls] закрепляет кадры `terminal/*` (D15.3).
///
/// Как использовать: поля [output], [truncated], [exitStatus] — «клиентский»
/// терминал; `snapshot()` отдаёт их по текущему значению в момент ответа.
/// [manual] — ответы задаёт тест через [answer]; [calls] — порядок обращений
/// к процессу (кадры `terminal/*`).
final class FakeTerminalProcess implements BackgroundProcess {
  FakeTerminalProcess({this.terminalId = 'term-1'});

  @override
  final String? terminalId;

  @override
  BackgroundEnvKind get kind => BackgroundEnvKind.terminal;

  @override
  BackgroundOutputSource get outputSource => BackgroundOutputSource.poll;

  @override
  int? get pid => null;

  /// Вывод терминала клиента целиком (то, что вернёт `terminal/output`).
  String output = '';

  /// Клиент уже отбросил начало вывода (`truncated` ответа).
  bool truncated = false;

  /// Выход процесса, видимый в ответе `terminal/output`.
  ExecExit? exitStatus;

  /// Опрос отвечает `Err(ExecError)` (таймаут, ошибка JSON-RPC).
  bool snapshotFails = false;

  /// Ответы на `snapshot()` задаёт тест через [answer].
  bool manual = false;

  /// `kill()` бросает ошибку.
  bool killThrows = false;

  /// `kill()` не возвращается, пока тест не вызовет [finishKill].
  bool killHangs = false;

  /// `release()` не возвращается, пока тест не вызовет [finishRelease]
  /// (клиент не отвечает на `terminal/release`, D15.3).
  bool releaseHangs = false;

  /// Обращения к процессу по порядку: `snapshot`, `kill`, `release`.
  final calls = <String>[];

  int snapshotCalls = 0;
  int killCalls = 0;
  int releaseCalls = 0;
  int maxInFlight = 0;
  int _inFlight = 0;

  final _pending = <Completer<Result<TerminalSnapshot, ExecError>>>[];
  final _killDone = Completer<void>();
  final _releaseDone = Completer<void>();
  final _exited = Completer<ExecExit>();
  var _disconnected = false;

  @override
  Stream<String> get chunks => const Stream<String>.empty();

  @override
  Future<ExecExit> get exited => _exited.future;

  /// Разрыв соединения, создавшего терминал: `exited` ← `ExecExit.lost()`.
  void disconnect() {
    _disconnected = true;
    if (!_exited.isCompleted) _exited.complete(const ExecExit.lost());
  }

  /// Отвечает на самый ранний неотвеченный `snapshot()` ([manual]).
  void answer(Result<TerminalSnapshot, ExecError> result) =>
      _pending.removeAt(0).complete(result);

  /// Завершает зависший `kill()` ([killHangs]).
  void finishKill() {
    if (!_killDone.isCompleted) _killDone.complete();
  }

  @override
  Future<Result<TerminalSnapshot, ExecError>> snapshot() async {
    calls.add('snapshot');
    snapshotCalls++;
    _inFlight++;
    if (_inFlight > maxInFlight) maxInFlight = _inFlight;
    try {
      if (manual) {
        final pending = Completer<Result<TerminalSnapshot, ExecError>>();
        _pending.add(pending);
        return await pending.future;
      }
      if (_disconnected || snapshotFails) {
        return const Err(ExecError(ExecErrorCode.unknown));
      }
      return terminalSnap(output, truncated: truncated, exit: exitStatus);
    } finally {
      _inFlight--;
    }
  }

  @override
  Future<void> kill() async {
    calls.add('kill');
    killCalls++;
    if (killThrows) throw StateError('terminal/kill failed');
    if (killHangs) await _killDone.future;
  }

  /// Завершает зависший `release()` ([releaseHangs]); [fail] — поздней
  /// ошибкой (ответ `ClientTimedOut` и подобные).
  void finishRelease({bool fail = false}) {
    if (_releaseDone.isCompleted) return;
    if (fail) {
      _releaseDone.completeError(StateError('terminal/release failed'));
    } else {
      _releaseDone.complete();
    }
  }

  @override
  Future<void> release() async {
    calls.add('release');
    releaseCalls++;
    if (releaseHangs) await _releaseDone.future;
  }
}
