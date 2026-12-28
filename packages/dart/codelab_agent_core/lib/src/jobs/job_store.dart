import '../util/ids.dart';
import '../util/logger.dart';
import 'job_notice_queue.dart';
import 'job_types.dart';
import 'managed_job.dart';

/// Фоновые задачи сессии в памяти и правила, сколько их держать.
///
/// Почему: завершённые задачи нужны модели (`job_output` после уведомления),
/// но их вывод не должен расти вместе с сессией (design.md change
/// `bound-background-job-memory`, D3). Эти правила зависят только от
/// состояния записей и очереди уведомлений, а не от процессов.
///
/// Для чего: единственный владелец списка задач, выданных id и итогов,
/// восстановленных из журнала. Процессы не запускает и не останавливает.
///
/// Как использовать: создаёт и держит `JobManager`. Перед [add] —
/// [compactForNewJob]; [retain] — после каждого события, которое могло
/// завершить задачу или снять её закрепление; [clear] — при закрытии сессии.
final class JobStore {
  JobStore({
    required IdGenerator ids,
    required Logger logger,
    required JobNoticeQueue notices,
  }) : _ids = ids,
       _logger = logger,
       _notices = notices;

  /// Сколько байт хвоста сохраняет сжатое кольцо завершённой задачи: больше
  /// хвоста уведомления (2 КиБ) и `tail` в 20-40 строк, меньше одного кадра
  /// `output` хоста (64 КиБ), чтобы догон уходил одним кадром (D3).
  static const finishedTailBytes = 16384;

  /// Сколько завершённых задач держит память. Совпадает с пределом
  /// представлений завершённых задач клиента
  /// (`AcpClientApplication.maxReleasedTerminalOutputs`, D17 change
  /// `stream-background-job-output`): ядро от клиента не зависит, поэтому
  /// константа своя; больше клиент всё равно не показал бы (D3).
  static const maxFinishedJobs = 32;

  static const _idAlphabet = '0123456789abcdefghijklmnopqrstuvwxyz';

  final IdGenerator _ids;
  final Logger _logger;
  final JobNoticeQueue _notices;

  final _jobs = <JobId, ManagedJob>{};
  final _order = <ManagedJob>[];

  /// Итоги восстановленных уведомлений: уже показанное модели уведомление
  /// может вызвать повторный `job_kill`. Только итог, без процесса, таймеров и
  /// буфера вывода.
  final _restoredResults = <JobId, JobSnapshot>{};

  /// `jobId` журнала, которых новый id не должен повторить (D13.7).
  ///
  /// Не ограничен намеренно: это строки `job_xxxxxxxx` (~50 байт на запись), за
  /// сессию их сотни или тысячи — десятки КиБ; ограничение вернуло бы повтор
  /// забытого id. Известный предел, не дефект (change
  /// `bound-background-job-memory`, D3).
  final _knownIds = <JobId>{};

  /// Задачи в порядке запуска, включая завершённые; живое представление.
  Iterable<ManagedJob> get all => _order;

  /// Сколько задач занимает слот `jobs.max_running`.
  int get busySlots => _order.where((j) => j.occupiesSlot).length;

  /// Задача [id] или `null`, если её нет или она забыта.
  ManagedJob? operator [](JobId id) => _jobs[id];

  /// Держится ли задача [id]. Забытые остаются только среди известных id.
  bool contains(JobId id) => _jobs.containsKey(id);

  /// Добавляет запущенную задачу [job]; id берётся из [newId].
  void add(ManagedJob job) {
    _jobs[job.id] = job;
    _order.add(job);
  }

  /// Новый id, не совпадающий с живыми, забытыми и журнальными.
  JobId newId() {
    while (true) {
      final id = 'job_${_ids.nextChars(8, _idAlphabet)}';
      if (!_jobs.containsKey(id) && !_knownIds.contains(id)) return id;
    }
  }

  /// Запоминает прочитанное из журнала (D13.7): все [knownIds], чтобы новая
  /// задача их не повторила, и итоги [notices], не больше [maxFinishedJobs].
  ///
  /// Чужие, незавершённые и не восстановленные уведомления итога не дают.
  void restore({
    required Set<JobId> knownIds,
    required List<JobNotice> notices,
  }) {
    _knownIds.addAll(knownIds);
    for (final notice in notices) {
      if (notice.restored &&
          notice.job.state != JobState.running &&
          knownIds.contains(notice.id) &&
          notice.id == notice.job.id) {
        _restoredResults[notice.id] = notice.job;
        if (_restoredResults.length > maxFinishedJobs) {
          _restoredResults.remove(_restoredResults.keys.first);
        }
      }
    }
  }

  /// Итог восстановленного уведомления. При вытеснении старого итога id снова
  /// считается неизвестным.
  JobSnapshot? restoredResult(JobId id) => _restoredResults[id];

  /// Забывает все задачи и итоги; известные id остаются.
  void clear() {
    _restoredResults.clear();
    _jobs.clear();
    _order.clear();
  }

  /// Задачу нельзя забывать: её уведомление ждёт в очереди (модели ещё
  /// обещано `Use job_output to read more.`) или она держит слот (JOB-7).
  bool _isPinned(ManagedJob job) =>
      job.occupiesSlot || _notices.contains(job.id);

  /// Самая ранняя по `endedAt` задача из [candidates] (при равенстве — ранняя
  /// по порядку запуска, как порядок уведомлений D8).
  ManagedJob? _earliestEnded(Iterable<ManagedJob> candidates) {
    ManagedJob? best;
    for (final job in candidates) {
      if (best == null || job.endedAt!.isBefore(best.endedAt!)) best = job;
    }
    return best;
  }

  /// Правило 1 (D3): колец полной ёмкости с новой задачей не больше
  /// [maxRunning]. Вызывается из `JobManager.start` синхронно после проверки
  /// лимита. Ужимается кольцо завершённой задачи; работающие и останавливаемые
  /// не трогаются.
  ///
  /// Жертва находится не всегда: задача в `exited`/`lost`, чей `done` ещё не
  /// завершён (`JobManager._completeExit` ждёт `release()`, не дольше
  /// `killTimeout`), не занимает слот, но и не считается завершённой. Если
  /// таких задач много (все [maxRunning] вышли одновременно, а клиент молчит),
  /// полных колец временно больше [maxRunning] — не больше `2 * maxRunning`.
  /// Это допустимо: срок ограничен `killTimeout`, а следующий `JobManager.start` после `done`
  /// досожмёт кольца (цикл ниже уже обрабатывает несколько жертв) (D3, п. 1).
  void compactForNewJob(int maxRunning) {
    var full = 1 + _order.where((j) => !j.compacted).length;
    while (full > maxRunning) {
      final victim = _earliestEnded(
        _order.where((j) => !j.compacted && j.isFinished),
      );
      if (victim == null) return;
      victim.compacted = true;
      victim.sink.compact(finishedTailBytes);
      full--;
      _logger.log(
        LogLevel.info,
        'job.output_compacted',
        fields: {
          'job_id': victim.id,
          'kept_bytes': victim.sink.total - victim.sink.availableFrom,
          'output_bytes': victim.sink.total,
        },
      );
    }
  }

  /// Правила 2-3 (D3): завершённых задач не больше [maxFinishedJobs]. Одна
  /// идемпотентная функция: зовётся при завершении остановки, подтверждении
  /// уведомления, выходе процесса задачи со сбоем остановки и после чтения
  /// хвоста в `JobManager.killAndReadTail`. В `JobManager.start` она не
  /// зовётся: число завершённых задач растёт только при завершении.
  ///
  /// Если на очереди задача, чей хвост ещё читают, забывание откладывается, а
  /// не переходит к более поздней: порядок «самая ранняя первой» сохраняется.
  void retain() {
    final finished = _order.where((j) => j.isFinished).length;
    while (_restoredResults.isNotEmpty &&
        _restoredResults.length + finished > maxFinishedJobs) {
      _restoredResults.remove(_restoredResults.keys.first);
    }
    while (_order.where((j) => j.isFinished).length > maxFinishedJobs) {
      final victim = _earliestEnded(
        _order.where((j) => j.isFinished && !_isPinned(j)),
      );
      if (victim == null || victim.tailReaders > 0) return;
      _forget(victim);
    }
  }

  /// Забывает завершённую задачу: из `_jobs` и `_order`, `id` остаётся в
  /// `_knownIds`, кольцо отпускается. Таймеры и подписка уже сняты
  /// (`JobManager._settle`, `JobOutputSink.finish`).
  void _forget(ManagedJob job) {
    _jobs.remove(job.id);
    _order.remove(job);
    _knownIds.add(job.id);
    job.sink.release();
    _logger.log(LogLevel.info, 'job.forgotten', fields: {'job_id': job.id});
  }
}
