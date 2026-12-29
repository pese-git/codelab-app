import 'dart:async';

import '../env/background_shell.dart';
import '../env/execution_env.dart' show ExecError;
import '../util/clock.dart';
import '../util/logger.dart';
import '../util/result.dart';
import 'job_deadline.dart';
import 'managed_job.dart';
import 'terminal_poller.dart';

/// Шаги остановки процесса задачи: `kill()`, дочитывание вывода, `release()`.
///
/// Почему: процесс или клиент терминала может не ответить, ответить поздно
/// или бросить ошибку, а остановка не должна из-за этого зависнуть. `kill()` и
/// дочитывание вывода ограничены [killTimeout] (ENV-5), у терминала тот же срок
/// покрывает и `release()` (design.md change `add-background-jobs`, D4, D15.3;
/// change `stream-background-job-output`, D6). Эти правила касаются только
/// процесса, а не журнала и уведомлений.
///
/// Для чего: ждёт процесс в пределах срока, пишет `job.kill_failed`,
/// `job.kill_timeout`, `job.release_failed` и отмечает исход в [ManagedJob]
/// (`signalsMaybeUnsent`, `killTimedOut`, код и сигнал финального опроса).
/// Состояние задачи, порядок записи итога и освобождение слота — за
/// `JobManager`.
///
/// Как использовать: один на `JobManager`. Менеджер переводит задачу из
/// `running`, зовёт [kill] или [killTerminal], пишет итог и последним зовёт
/// [release]. После самостоятельного выхода — [drain], затем [release].
/// Процесс, не ставший задачей, — [discard].
final class JobStopper {
  JobStopper({
    required Clock clock,
    required Logger logger,
    required TerminalPoller poller,
    required this.killTimeout,
  }) : _clock = clock,
       _logger = logger,
       _poller = poller;

  /// Предел ожидания остановки одного процесса (ENV-5).
  final Duration killTimeout;

  final Clock _clock;
  final Logger _logger;
  final TerminalPoller _poller;

  /// Останавливает и отпускает [process], которому отказано в регистрации:
  /// задачи нет, в логах только вызов [toolCallId], который его запустил.
  Future<void> discard(
    BackgroundProcess process, {
    required String toolCallId,
  }) async {
    await _killBounded(process, {'tool_call_id': toolCallId});
    await _release(process, {'tool_call_id': toolCallId});
  }

  /// Останавливает локальный процесс задачи [job] не дольше [killTimeout] и
  /// отмечает в ней, что сигнал мог не уйти или срок истёк.
  Future<void> kill(ManagedJob job) async {
    job.signalsMaybeUnsent = await _killBounded(job.process, {
      'job_id': job.id,
    }, onTimeout: () => job.killTimedOut = true);
  }

  /// Останавливает терминал задачи [job] и забирает последний вывод в пределах
  /// общего срока [deadline]: с зеркалом — финальным опросом, со `stream` —
  /// ожиданием `exited` и закрытия `chunks` (D6).
  Future<void> killTerminal(ManagedJob job, JobDeadline deadline) =>
      job.mirror != null
      ? _killAndFinalPoll(job, deadline)
      : _killAndAwaitExit(job, deadline);

  /// Отпускает процесс задачи [job]: ровно один вызов `process.release()`.
  ///
  /// С [deadline] ответ ждётся не дольше него — для терминала, чей клиент
  /// может молчать (D15.3); без него — до конца. Ошибок не бросает.
  Future<void> release(ManagedJob job, {Future<void>? deadline}) =>
      deadline == null
      ? _release(job.process, {'job_id': job.id})
      : _releaseWithin(job, deadline);

  /// Дочитывает `chunks` до конца, но не дольше [killTimeout] по `Clock`
  /// (design.md change `stream-background-job-output`, D6, D14).
  ///
  /// Почему: процесс закрывает `chunks` раньше, чем завершает `exited`, но
  /// закрытие потока может прийти через несколько ходов цикла событий после
  /// `exited` (процессы-обёртки, `BackgroundProcess` итерации 2). Без ожидания
  /// `finish()` приёмника и `chunks.cancel()` отбросили бы хвост вывода, а
  /// `exit` потока клиенту ушёл бы с неполным выводом. Ожидание — завершение
  /// `Completer` в `onDone` подписки, а не пауза «на удачу»; срок идёт
  /// через `Clock` (PKG-6), чтобы молчащий поток не держал `kill` и
  /// `closeAll`. Чанк, поставленный после закрытия, не приходит вовсе
  /// (`AGENTS.md` §9). У задачи с опросом чанков нет (D15.3).
  Future<void> drain(ManagedJob job) async {
    if (job.mirror != null || job.chunksDone.isCompleted) return;
    final deadline = JobDeadline(_clock, killTimeout);
    try {
      await Future.any<void>([job.chunksDone.future, deadline.expired]);
    } finally {
      deadline.cancel();
    }
  }

  /// `kill()` и финальный `snapshot()` в пределах ОДНОГО [killTimeout] (ENV-5):
  /// закрытие сессии ждёт не дольше срока на задачу (D15.3).
  ///
  /// Сбой `kill()` — `job.kill_failed`, финальный опрос всё равно идёт:
  /// терминал жив до `release`, а после него вывод недоступен. Срок истёк
  /// посреди `kill()` — финального опроса нет; посреди опроса — не ждём
  /// ответа. В обоих случаях один `job.kill_timeout`; поздний исход `kill()`
  /// и поздний ответ опроса отбрасываются. `exit` финального ответа
  /// дополняет код и сигнал, не меняя `state` и `killedBy`.
  ///
  /// [deadline] — общий срок остановки; его же ждёт `release()` (D15.3).
  Future<void> _killAndFinalPoll(ManagedJob job, JobDeadline deadline) async {
    final fields = {'job_id': job.id};
    var killFailed = false;
    final killed = Future<void>.sync(job.process.kill).then(
      (_) {},
      // Ошибку (в том числе позднюю) поглощает этот обработчик: она не должна
      // остаться необработанной.
      onError: (Object _) {
        killFailed = true;
      },
    );
    final expiry = deadline.expired.then<Result<TerminalSnapshot, ExecError>?>(
      (_) => null,
    );
    var timedOut = false;
    await Future.any<Object?>([killed, expiry]);
    // Срок мог истечь одновременно с возвратом `kill()`: он первичен.
    if (deadline.isExpired) timedOut = true;
    if (killFailed) {
      _logger.log(LogLevel.warning, 'job.kill_failed', fields: fields);
    }
    if (!timedOut) {
      final answer = await Future.any<Result<TerminalSnapshot, ExecError>?>([
        _poller.finalSnapshot(job),
        expiry,
      ]);
      if (answer == null) {
        timedOut = true;
      } else if (answer case Ok(:final value)) {
        _poller.apply(job, value);
        final exit = value.exit;
        if (exit != null) {
          job.exitCode ??= exit.exitCode;
          job.signal ??= exit.signal;
        }
      }
    }
    if (timedOut) {
      _logger.log(LogLevel.warning, 'job.kill_timeout', fields: fields);
    }
  }

  /// `kill()` и ожидание `exited` с закрытием `chunks` в пределах ОДНОГО
  /// [killTimeout] (D6, «Ответ `terminal/kill` — не выход»).
  ///
  /// Почему: ответ клиента на `terminal/kill` не означает конец вывода — хвост
  /// и `exit` (код, сигнал) приходят после него, и итог в журнал должен
  /// пойти строго после ожидания. Ожидание не начинается, если `kill()`
  /// бросил (`job.kill_failed`: процесс мог остаться жить, а после `release`
  /// уведомлений нет). Срок истёк — один `job.kill_timeout`; `release()` тогда
  /// уходит без ожидания. Код и сигнал в итог кладёт `JobManager._onExit`
  /// (`exitCode ??=`), `state` и `killedBy` не меняются.
  Future<void> _killAndAwaitExit(ManagedJob job, JobDeadline deadline) async {
    final fields = {'job_id': job.id};
    var killFailed = false;
    final killed = Future<void>.sync(job.process.kill).then(
      (_) {},
      onError: (Object _) {
        killFailed = true;
      },
    );
    await Future.any<void>([killed, deadline.expired]);
    if (deadline.isExpired) {
      _logger.log(LogLevel.warning, 'job.kill_timeout', fields: fields);
      return;
    }
    if (killFailed) {
      _logger.log(LogLevel.warning, 'job.kill_failed', fields: fields);
      return;
    }
    await Future.any<void>([
      Future.wait<void>([job.exitedDone.future, job.chunksDone.future]),
      deadline.expired,
    ]);
    if (deadline.isExpired) {
      _logger.log(LogLevel.warning, 'job.kill_timeout', fields: fields);
    }
  }

  /// `kill()` не дольше [killTimeout]: истечение срока пишет
  /// `job.kill_timeout`, сбой `kill()` — `job.kill_failed` (оба warning, поля
  /// [fields], без текста ошибки, D9). Ожидание ограничено [killTimeout],
  /// поэтому `JobManager.closeAll` не виснет.
  ///
  /// Возвращает `true`, если `kill()` бросил. Без `ps` корень задачи
  /// останавливается по handle (`SIGTERM` → пауза → `SIGKILL`), а `kill()`
  /// бросает ошибку снимка уже ПОСЛЕ остановки: потомки не обойдены, и процесс
  /// может ещё жить (D13.9, мера 3). Тогда слот остаётся за задачей до
  /// `process.exited` (D4, «Что занимает слот»). При истечении срока сигналы
  /// уже отправлены, слот освобождается.
  Future<bool> _killBounded(
    BackgroundProcess process,
    Map<String, Object?> fields, {
    void Function()? onTimeout,
  }) async {
    final deadline = JobDeadline(_clock, killTimeout);
    var failed = false;
    var timedOut = false;
    try {
      final stopped = Future<void>.sync(process.kill).then(
        (_) {},
        onError: (Object _) {
          failed = true;
        },
      );
      await Future.any([
        stopped,
        deadline.expired.then((_) => timedOut = true),
      ]);
    } finally {
      deadline.cancel();
    }
    if (failed) {
      _logger.log(LogLevel.warning, 'job.kill_failed', fields: fields);
    } else if (timedOut) {
      _logger.log(LogLevel.warning, 'job.kill_timeout', fields: fields);
      onTimeout?.call();
    }
    return failed;
  }

  /// Освобождение лучшее из возможного: задача уже терминальна, но сбой
  /// пишется в `job.release_failed` (warning, без текста ошибки).
  Future<void> _release(
    BackgroundProcess process,
    Map<String, Object?> fields,
  ) async {
    try {
      await process.release();
    } on Object {
      _logger.log(LogLevel.warning, 'job.release_failed', fields: fields);
    }
  }

  /// `release()` — ровно один вызов; ответ ждётся не дольше [deadline]
  /// (при уже истёкшем — не ждётся). Запрос остаётся в полёте, его поздняя
  /// ошибка пишется в `job.release_failed` и не теряется (D15.3,
  /// «`release()` и срок»; `AGENTS.md` §12).
  Future<void> _releaseWithin(ManagedJob job, Future<void> deadline) async {
    final released = Future<void>.sync(job.process.release).then(
      (_) {},
      onError: (Object _) {
        _logger.log(
          LogLevel.warning,
          'job.release_failed',
          fields: {'job_id': job.id},
        );
      },
    );
    await Future.any<void>([released, deadline]);
  }
}
