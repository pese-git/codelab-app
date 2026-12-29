import 'dart:async';

import '../cancel/cancel_token.dart';
import '../env/background_shell.dart';
import '../env/execution_env.dart' show ExecError, ExecErrorCode;
import '../util/clock.dart';
import '../util/logger.dart';
import '../util/result.dart';
import 'job_deadline.dart';
import 'job_types.dart';
import 'managed_job.dart';
import 'terminal_mirror.dart';

/// Опрос вывода терминальных задач (`outputSource: poll`).
///
/// Почему: клиент без `terminalEvents` сам о выводе не сообщает, его надо
/// спрашивать `terminal/output` (design.md change `add-background-jobs`,
/// D15.3). У опроса свои правила — таймер, очередь, поздние ответы, потеря
/// якоря, — и от машины состояний задачи они не зависят.
///
/// Для чего: единственный, кто меняет поля опроса [ManagedJob] (`mirror`,
/// `pollTimer`, `pollTail`, `pollClosed`, `gapCauses`) и передаёт вывод
/// терминала в приёмник задачи. Состояние задачи сам не меняет: о выходе
/// процесса сообщает `onExit`.
///
/// Как использовать: один на `JobManager`. [start] — при запуске задачи;
/// [poll] и [pollWithin] — внеочередной опрос перед чтением и перед
/// остановкой моделью; [disarm] — при уходе задачи из `running`;
/// [finalSnapshot] и [apply] — при остановке, затем [close]. Для задач без
/// зеркала допустимы только [disarm] и [close].
final class TerminalPoller {
  TerminalPoller({
    required Clock clock,
    required Logger logger,
    required Duration interval,
    required void Function(ManagedJob job, ExecExit exit) onExit,
  }) : _clock = clock,
       _logger = logger,
       _interval = interval,
       _onExit = onExit;

  final Clock _clock;
  final Logger _logger;
  final Duration _interval;

  /// Зовётся синхронно в такте применения вывода: выход и последний вывод
  /// видны вместе (D15.3).
  final void Function(ManagedJob job, ExecExit exit) _onExit;

  /// Заводит зеркало вывода задачи [job] и таймер первого опроса.
  void start(ManagedJob job) {
    job.mirror = TerminalMirror();
    _arm(job);
  }

  /// Снимает таймер следующего опроса. Идущий опрос не прерывается: его ответ
  /// отбросит проверка состояния в [poll].
  void disarm(ManagedJob job) {
    job.pollTimer?.cancel();
    job.pollTimer = null;
  }

  /// Запрещает новые опросы задачи [job]: стоящие в очереди запроса уже не
  /// отправят (D15.3, «Поздние ответы»).
  void close(ManagedJob job) => job.pollClosed = true;

  /// Взводит таймер следующего опроса. Таймер одноразовый и перевзводится
  /// после ответа: опросы не перекрываются и не копятся за медленным клиентом.
  void _arm(ManagedJob job) {
    job.pollTimer = _clock.timer(_interval, () {
      job.pollTimer = null;
      unawaited(_pollAndRearm(job));
    });
  }

  Future<void> _pollAndRearm(ManagedJob job) async {
    await poll(job);
    if (job.state == JobState.running && job.pollTimer == null) _arm(job);
  }

  /// Один опрос `terminal/output` работающей задачи; применяет вывод и выход
  /// в одном такте. Ошибка опроса состояния не меняет (повторит следующий);
  /// ответ, пришедший после ухода из `running`, отбрасывается — вывод тогда
  /// заберёт финальный опрос остановки (stale-result protection, `AGENTS.md`
  /// §12).
  Future<void> poll(ManagedJob job) => _serial(job, () async {
    if (job.state != JobState.running || job.pollClosed) return;
    final answer = await _safeSnapshot(job.process);
    if (job.state != JobState.running) return;
    if (answer case Ok(:final value)) {
      apply(job, value);
      final exit = value.exit;
      if (exit != null) _onExit(job, exit);
    }
  });

  /// Финальный опрос остановки: последний снимок терминала, пока он жив (до
  /// `release`), или `Err`.
  ///
  /// Почему отдельно от [poll]: задача уже не `running`, и [poll] ответ бы
  /// отбросил. Ответ не применяется: ждать ли его и что делать по сроку,
  /// решает остановка; она же зовёт [apply]. После [close] запроса нет.
  Future<Result<TerminalSnapshot, ExecError>> finalSnapshot(ManagedJob job) =>
      _serial(job, () async {
        if (job.pollClosed) {
          return const Err(ExecError(ExecErrorCode.unknown));
        }
        return _safeSnapshot(job.process);
      });

  /// Опросы одной задачи идут строго по очереди: внеочередной ждёт идущий и
  /// выполняет свой, чтобы увидеть вывод, появившийся после начала идущего.
  Future<T> _serial<T>(ManagedJob job, Future<T> Function() run) async {
    final previous = job.pollTail;
    final mine = Completer<void>();
    job.pollTail = mine.future;
    try {
      await previous;
      return await run();
    } finally {
      mine.complete();
    }
  }

  /// Порт обещает `Err` без исключения; неожиданное исключение здесь считается
  /// ошибкой опроса, а не теряется в `unawaited`-цепочке (§12).
  Future<Result<TerminalSnapshot, ExecError>> _safeSnapshot(
    BackgroundProcess process,
  ) async {
    try {
      return await process.snapshot();
    } on Object {
      return const Err(ExecError(ExecErrorCode.unknown));
    }
  }

  /// Передаёт приёмнику приращение ответа [snapshot] задачи [job].
  ///
  /// Если зеркало нашло причину потери вывода ([OutputGapCause]:
  /// `anchor_missing` — якоря в окне нет, `anchor_ambiguous` — якорь
  /// встречается не один раз), перед приращением идёт заметка этой причины, а
  /// в лог уходит warning `job.output_gap` с полями `job_id` и `cause`
  /// (D9, D15.3 «Якорь»). Лог — раз на задачу для каждой причины, заметка —
  /// на каждый ответ с потерей.
  void apply(ManagedJob job, TerminalSnapshot snapshot) {
    final step = job.mirror!.advance(snapshot);
    final cause = step.cause;
    if (cause != null) {
      // Лог — не чаще раза на задачу для каждой причины: периодический вывод
      // на пределе иначе писал бы warning на каждом опросе; заметка же — на
      // каждом ответе, это правда о каждом из них (D15.3, «Якорь»).
      if (job.gapCauses.add(cause)) {
        _logger.log(
          LogLevel.warning,
          'job.output_gap',
          fields: {'job_id': job.id, 'cause': cause.wireName},
        );
      }
      job.sink.add(step.note!);
    }
    job.sink.add(step.delta);
  }

  /// Ждёт внеочередной опрос не дольше [limit] и отмены [cancel] (первое из
  /// трёх). Опрос не отменяется: он остаётся в очереди и доезжает в фоне
  /// (D15.3, «Ожидание внеочередного опроса»).
  Future<void> pollWithin(
    ManagedJob job,
    Duration limit, {
    CancelToken? cancel,
  }) async {
    final deadline = JobDeadline(_clock, limit);
    try {
      await Future.any<void>([
        poll(job),
        deadline.expired,
        if (cancel != null) cancel.onCancel.then((_) {}),
      ]);
    } finally {
      deadline.cancel();
    }
  }
}
