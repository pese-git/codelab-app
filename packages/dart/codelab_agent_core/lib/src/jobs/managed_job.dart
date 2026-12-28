import 'dart:async';

import '../env/background_shell.dart';
import '../util/clock.dart';
import 'job_output_sink.dart';
import 'job_types.dart';
import 'terminal_mirror.dart';

/// Изменяемое состояние одной фоновой задачи.
///
/// Почему: состояние нужно и `JobManager` (переходы), и `JobStopper`
/// (остановка), и `TerminalPoller` (опрос), и `JobStore` (что сжать и что
/// забыть), поэтому запись не может быть приватной для одного файла.
///
/// Для чего: держит процесс, приёмник вывода, таймеры и отметки остановки.
/// Правил переходов здесь нет: решения принимает менеджер, запись отвечает
/// только на вопросы о себе ([occupiesSlot], [isFinished], [snapshot]).
///
/// Как использовать: создаёт `JobManager.start`. Поля меняет менеджер,
/// [compacted] — `JobStore`, поля опроса — `TerminalPoller`, [killTimedOut] и
/// [signalsMaybeUnsent] — `JobStopper`; он же дополняет код и сигнал финального
/// опроса. Наружу уходит только [snapshot]; баррель пакета класс не
/// экспортирует.
final class ManagedJob {
  ManagedJob({
    required this.id,
    required this.spec,
    required this.process,
    required this.startedAt,
  });

  final JobId id;
  final JobSpec spec;
  final BackgroundProcess process;
  final DateTime startedAt;

  /// Приёмник вывода. Менеджер ставит его сразу после создания записи:
  /// обработчику сброса нужна сама запись.
  late final JobOutputSink sink;

  /// Кольцо сжато до хвоста (D3): полной ёмкости у задачи больше нет.
  var compacted = false;
  StreamSubscription<String>? chunks;

  /// Завершается, когда поток `chunks` закрыт (`onDone`): хвост доставлен.
  final chunksDone = Completer<void>();
  ClockTimer? lifetime;
  var state = JobState.running;
  int? exitCode;
  String? signal;
  JobKillReason? killedBy;
  DateTime? endedAt;
  var cursor = 0;

  /// Сколько вызовов `killAndReadTail` ждут хвост; счётчик, а не флаг:
  /// параллельные `job_kill` одной задачи не снимают удержание друг друга.
  var tailReaders = 0;
  final waiters = <Completer<void>>[];

  /// Завершается, когда остановка закончена и процесс отпущен.
  final done = Completer<void>();

  /// Процесс вышел (`exited` завершился, в том числе ошибкой).
  var processExited = false;

  /// Завершается вместе с [processExited]: на нём ждёт остановка (D6).
  final exitedDone = Completer<void>();

  /// Зеркало вывода терминала; `null` у локальной задачи (D15.3).
  TerminalMirror? mirror;

  /// Таймер следующего опроса терминала; `null` между опросами и у
  /// локальной задачи.
  ClockTimer? pollTimer;

  /// Хвост очереди опросов: следующий опрос ждёт его завершения.
  Future<void> pollTail = Future<void>.value();

  /// Остановка закончена: опросов больше не будет, поздние ответы не
  /// применяются (D15.3, «Поздние ответы»).
  var pollClosed = false;

  /// `kill()` не вернулся за `killTimeout`: процесс может быть жив, поток
  /// `chunks` не дожидаемся.
  var killTimedOut = false;

  /// `kill()` бросил: сигнал мог не уйти, процесс мог остаться жить.
  var signalsMaybeUnsent = false;

  /// Причины `job.output_gap`, уже попавшие в лог (раз на причину, D15.3).
  final gapCauses = <OutputGapCause>{};

  /// Слот занят, пока процесс работает или ещё останавливается: вышедший сам
  /// процесс слот освобождает сразу. После сбоя `kill()` задача `killed`, но
  /// слот держится до фактического выхода процесса. Закрытый менеджер новых
  /// запусков не принимает (`startRefusal`), поэтому там слоты не важны.
  bool get occupiesSlot =>
      state == JobState.running ||
      (state != JobState.exited &&
          state != JobState.lost &&
          (!done.isCompleted || (signalsMaybeUnsent && !processExited)));

  /// Остановка закончена и задача больше не `running`: кольцо можно ужимать, а
  /// задачу считать завершённой в памяти.
  bool get isFinished => state != JobState.running && done.isCompleted;

  /// Неизменяемый снимок текущего состояния для модели, журнала и хоста.
  JobSnapshot snapshot() => JobSnapshot(
    id: id,
    toolCallId: spec.toolCallId,
    command: spec.command,
    cwd: spec.cwd,
    pid: process.pid,
    kind: process.kind,
    terminalId: process.terminalId,
    trust: spec.trust,
    state: state,
    startedAt: startedAt,
    endedAt: endedAt,
    exitCode: exitCode,
    signal: signal,
    killedBy: killedBy,
    outputBytes: sink.total,
  );

  /// Будит всех, кто ждёт вывода или смены состояния.
  void wake() {
    for (final waiter in List.of(waiters)) {
      if (!waiter.isCompleted) waiter.complete();
    }
  }
}
