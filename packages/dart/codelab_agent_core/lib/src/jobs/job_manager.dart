import 'dart:async';

import 'package:meta/meta.dart' show internal;

import '../cancel/cancel_token.dart';
import '../env/background_shell.dart';
import '../env/execution_env.dart' show ExecError, ExecErrorCode;
import '../env/process_probe.dart';
import '../loop/agent_events.dart'
    show AgentEvent, JobSettled, JobStarted, SessionId;
import '../util/clock.dart';
import '../util/ids.dart';
import '../util/logger.dart';
import '../util/result.dart';
import 'job_notice_queue.dart';
import 'job_output_sink.dart';
import 'job_store.dart';
import 'job_time.dart';
import 'job_types.dart';
import 'managed_job.dart';
import 'probe_call.dart';
import 'terminal_mirror.dart';

/// Владелец фоновых задач одной корневой сессии.
///
/// Почему: фоновый процесс должен жить между ходами (dev-сервер), но не
/// дольше сессии, и у него должен быть один владелец, а не набор таймеров в
/// инструментах (JOB-3; design.md change `add-background-jobs`, D4, D5;
/// `17-9-background-commands.md` §17.9.2.2). Конкретный класс: реализация
/// одна, тесты используют фейковые `BackgroundProcess`, `Clock` и
/// `IdGenerator` (`AGENTS.md` §13).
///
/// Для чего: регистрирует уже запущенные процессы ([start]), ведёт машину
/// состояний `running → exited | killed | timedOut | lost`, держит кольцо вывода и
/// курсор модели ([read], [advanceCursor]), срок жизни, остановку ([kill],
/// [closeAll]), очередь уведомлений о завершении ([pendingNotices],
/// [acknowledgeNotice]) и пишет логи `job.start`, `job.end`,
/// `job.kill_timeout`, `job.kill_failed`, `job.exit_unknown`,
/// `job.output_error`, `job.release_failed`, `job.output_gap` (без команды,
/// `cwd`, вывода и текста ошибок — D9).
///
/// Терминал клиента (итерация 3, D15.2–D15.4): для задачи `kind: terminal`
/// менеджер сам ведёт зеркало вывода — опрашивает `process.snapshot()` по
/// таймеру [pollInterval] от `Clock` (опросы одной задачи не перекрываются),
/// а также внеочередно перед [read] и перед [kill] модели. Выход процесса
/// приходит в ответе опроса вместе с последним выводом и применяется в одном
/// такте; `process.exited` у терминала завершается только `ExecExit.lost()`
/// — тогда задача сразу `lost`. Остановка терминала — `kill → финальный
/// опрос → release` в пределах одного [killTimeout] (D15.3).
///
/// Терминал с потоком (`outputSource: stream`, change
/// `stream-background-job-output`, D6): зеркала и опроса нет — вывод приходит
/// в `process.chunks`, выход — в `process.exited` (уведомления клиента
/// `terminalEvents`). Остановка: `kill → ожидание exited и закрытия chunks →
/// release` в том же сроке [killTimeout]; без `exit` клиента по сроку
/// остановка завершается как `kill_timeout`.
///
/// Журнал (итерация 2, D13.3): менеджер ждёт вызова [emit] с `JobStarted`
/// (до результата `exec`, JOB-2) и `JobSettled` (до постановки уведомления) —
/// по образцу `SubagentManager`. Без [emit] событий нет (тесты менеджера без
/// журнала). Время старта процесса и имя машины для записи `running` менеджер
/// берёт у [probe] (D13.2). Восстановленные из журнала уведомления встают в
/// очередь через [restoreFromJournal] (D13.7).
///
/// Части (внутренние, баррель их не экспортирует): [JobStore] — список задач и
/// правила удержания, [JobNoticeQueue] — уведомления, [ManagedJob] — состояние
/// одной задачи. Переходы, остановку и опрос терминала ведёт сам менеджер.
///
/// Память вывода ([JobStore], change `bound-background-job-memory`, D3, D6): кольцо
/// полной ёмкости держат работающие, останавливаемые и недавно завершённые
/// задачи — всего не больше [maxRunning]. Когда [start] превысил бы это число,
/// кольцо самой ранней по `endedAt` завершённой задачи сжимается до хвоста
/// [finishedTailBytes] (`job.output_compacted`). Завершённых задач в памяти не
/// больше [maxFinishedJobs]: сверх этого самая ранняя забывается (`job.forgotten`,
/// её `id` остаётся в известных, а `lookup` даёт `null`). Не забываются задача
/// с уведомлением в очереди и задача, держащая слот (JOB-7): иначе лимит
/// [maxRunning] обходился бы. [closeAll] отпускает все кольца и очищает
/// список.
///
/// Как использовать: `_Session` создаёт менеджер при открытии сессии с
/// включённым фоновым режимом, кладёт в `ToolServices.jobs` и зовёт
/// [closeAll] в `close()`. `ExecTool` до `spawn` спрашивает [startRefusal],
/// после `spawn` отдаёт процесс в [start]. Переход состояния — синхронная
/// проверка «ещё `running`?» и смена состояния до первого `await`: первый
/// переход выигрывает любую гонку (D4, CON-005). Логгер приходит уже связанным
/// с `session_id` (`BoundLogger`, D4, «Логи пишет менеджер»).
final class JobManager {
  JobManager({
    required Clock clock,
    required IdGenerator ids,
    required Logger logger,
    this.maxRunning = 4,
    this.bufferBytes = 1 << 20,
    this.killTimeout = const Duration(seconds: 5),
    this.pollInterval = const Duration(seconds: 5),
    SessionId? sessionId,
    ProcessProbe? probe,
    Future<void> Function(AgentEvent event)? emit,
  }) : assert(
         emit == null || sessionId != null,
         'emit requires sessionId for the journal events',
       ),
       _clock = clock,
       _ids = ids,
       _logger = logger,
       _sessionId = sessionId,
       _probe = probe,
       _emit = emit;

  /// Лимит одновременно работающих задач (`jobs.max_running`).
  final int maxRunning;

  /// Размер кольца вывода каждой задачи (`jobs.buffer_bytes`).
  final int bufferBytes;

  /// Предел ожидания остановки одного процесса (ENV-5).
  final Duration killTimeout;

  /// Период опроса терминальных задач (`jobs.poll_interval`, D15.3); для
  /// локальных задач не используется.
  final Duration pollInterval;

  final Clock _clock;
  final IdGenerator _ids;
  final Logger _logger;
  final SessionId? _sessionId;
  final ProcessProbe? _probe;
  final Future<void> Function(AgentEvent event)? _emit;

  /// Сколько байт хвоста сохраняет сжатое кольцо завершённой задачи; почему
  /// столько — [JobStore.finishedTailBytes].
  static const finishedTailBytes = JobStore.finishedTailBytes;

  /// Сколько завершённых задач держит память; почему столько —
  /// [JobStore.maxFinishedJobs].
  static const maxFinishedJobs = JobStore.maxFinishedJobs;

  static const _closingText =
      'Background commands are not available: the session is closing.';

  /// Уведомления о завершении, ждущие записи в журнал.
  final _notices = JobNoticeQueue();

  /// Задачи сессии и правила их удержания; закрепление задачи с уведомлением
  /// хранилище проверяет по той же очереди [_notices].
  late final JobStore _store = JobStore(
    ids: _ids,
    logger: _logger,
    notices: _notices,
  );
  final _outputChanged = StreamController<JobId>.broadcast();
  var _closing = false;

  /// Текст отказа в запуске до `spawn` или `null` (D4, фаза 1): закрытие
  /// сессии или лимит [maxRunning]. Синхронно, процесс не создаётся.
  String? startRefusal() {
    if (_closing) return _closingText;
    final busy = _store.busySlots;
    if (busy >= maxRunning) {
      return 'Background job limit reached: at most $maxRunning run at once. '
          'Stop one with job_kill or wait for a notice.';
    }
    return null;
  }

  /// Регистрирует уже запущенный [process] (D4, фаза 2).
  ///
  /// Повторяет проверку [startRefusal] синхронно: между фазами был `await
  /// spawn`. При отказе останавливает и отпускает процесс, id не выдаёт,
  /// задачу не регистрирует и возвращает `Err(текст)` — процесс не остаётся
  /// без владельца ни на одном пути.
  ///
  /// С пробой процессов время старта читается ДО проверки (D13.2): между
  /// проверкой и регистрацией `await` по-прежнему нет, а закрытие сессии,
  /// начавшееся во время чтения, проверка увидит. Затем, с журналом, `await
  /// emit(JobStarted)` — результат `exec` не уйдёт модели раньше записи
  /// `running` (JOB-2, D13.3).
  Future<Result<JobSnapshot, String>> start(
    JobSpec spec,
    BackgroundProcess process,
  ) async {
    final probe = _probe;
    final pid = process.pid;
    DateTime? processStart;
    if (probe != null && pid != null) {
      // Ошибка или ожидание дольше 5 с по `Clock`: времени старта нет,
      // восстановление не опознает процесс и не тронет его (безопасная
      // сторона, D13.2, D13.9 мера 4); зависшая проба `start` не держит.
      final started = await boundedProbeCall<DateTime?>(
        _clock,
        () => probe.startTime(pid),
        orElse: null,
      );
      processStart = started == null ? null : wholeSecondsUtc(started);
    }
    final refusal = startRefusal();
    if (refusal != null) {
      // Задачи ещё нет: в логах только вызов, который запустил процесс.
      await _killBounded(process, {'tool_call_id': spec.toolCallId});
      await _release(process, {'tool_call_id': spec.toolCallId});
      return Err(refusal);
    }
    // Синхронно с проверкой лимита и до регистрации: колец полной ёмкости не
    // больше `maxRunning` (D3, п. 1).
    _store.compactForNewJob(maxRunning);
    final job = ManagedJob(
      id: _store.newId(),
      spec: spec,
      process: process,
      startedAt: _clock.now(),
    );
    job.sink = JobOutputSink(
      clock: _clock,
      bufferBytes: bufferBytes,
      onFlush: () {
        job.wake();
        if (!_outputChanged.isClosed) _outputChanged.add(job.id);
      },
    );
    _store.add(job);
    job.chunks = process.chunks.listen(
      job.sink.add,
      // Ошибка потока вывода не должна терять диагностику (§12); текст
      // ошибки в лог не идёт: он может нести вывод процесса (D9).
      onError: (Object _) => _logger.log(
        LogLevel.warning,
        'job.output_error',
        fields: {'job_id': job.id},
      ),
      onDone: () {
        if (!job.chunksDone.isCompleted) job.chunksDone.complete();
      },
    );
    job.lifetime = _clock.timer(spec.maxDuration, () {
      if (job.state == JobState.running) _terminate(job, JobKillReason.timeout);
    });
    // Путь выбирается по способу доставки вывода, а не по месту исполнения:
    // терминал клиента с `terminalEvents` идёт путём локальной задачи — без
    // зеркала и опроса (design.md `stream-background-job-output`, D6).
    if (process.outputSource == BackgroundOutputSource.poll) {
      job.mirror = TerminalMirror();
      _armPoll(job);
    }
    unawaited(
      process.exited.then(
        (exit) => _onExit(job, exit),
        onError: (Object _) {
          // Код выхода неизвестен: задача всё равно завершена (D4).
          _logger.log(
            LogLevel.warning,
            'job.exit_unknown',
            fields: {'job_id': job.id},
          );
          _onExit(job, const ExecExit());
        },
      ),
    );
    _logger.log(
      LogLevel.info,
      'job.start',
      fields: {
        'job_id': job.id,
        'tool_call_id': spec.toolCallId,
        'pid': process.pid,
        'kind': process.kind.name,
        'max_duration_s': spec.maxDuration.inSeconds,
      },
    );
    final snapshot = job.snapshot();
    final emit = _emit;
    if (emit != null) {
      // Вызов эмита синхронен с регистрацией: `JobSettled` быстро вышедшего
      // процесса встанет в очередь писателя после `JobStarted` (D13.3).
      await _emitSafely(
        job,
        JobStarted(
          _sessionId!,
          job: snapshot,
          maxDuration: spec.maxDuration,
          processStart: processStart,
          host: probe?.host,
          ownerPid: probe?.pid,
        ),
        emit,
      );
    }
    return Ok(snapshot);
  }

  /// Ставит в очередь уведомления, восстановленные из журнала при открытии
  /// сессии (D13.7), и запоминает [knownIds] — все `jobId` журнала: id новой
  /// задачи с ними не совпадёт (иначе «последняя запись выигрывает» смешала
  /// бы старую и новую задачу). Порядок [notices] сохраняется; доставка — как у
  /// обычных уведомлений (D8). Вызывается один раз, до первого хода.
  void restoreFromJournal({
    required Set<JobId> knownIds,
    required List<JobNotice> notices,
  }) {
    _store.restore(knownIds: knownIds, notices: notices);
    if (notices.isEmpty) return;
    _notices.restore(notices);
  }

  /// Итог восстановленного уведомления этой сессии. Не даёт доступа к
  /// процессу. При вытеснении старого итога id снова считается неизвестным.
  JobSnapshot? restoredResult(JobId id) => _store.restoredResult(id);

  /// Держит ли менеджер задачу [id], без создания снимка (D1).
  /// Забытая задача не считается.
  bool contains(JobId id) => _store.contains(id);

  /// Снимок задачи или `null`, если такого id нет в сессии.
  JobSnapshot? lookup(JobId id) => _store[id]?.snapshot();

  /// Все задачи сессии в порядке запуска, включая завершённые.
  List<JobSnapshot> list() => [for (final job in _store.all) job.snapshot()];

  /// Читает вывод задачи [id].
  ///
  /// Без [offset] и [tailLines] начинает с курсора модели (D7); сам курсор
  /// `read` не меняет никогда — его сдвигает инструмент после усечения
  /// ([advanceCursor]). [tailLines] — последние строки, курсор не читает.
  /// [wait] ждёт нового вывода после начальной позиции, терминального
  /// состояния, срока `Clock` или [cancel]; отмена не ошибка (D4).
  /// Неизвестный [id] — `StateError`: инструмент проверяет [lookup] раньше.
  Future<JobRead> read(
    JobId id, {
    int? offset,
    int? tailLines,
    Duration wait = Duration.zero,
    CancelToken? cancel,
  }) async {
    final job = _require(id);
    // Внеочередной опрос терминала: свежий вывод без ожидания таймера
    // (D15.3). Ошибка опроса чтению не мешает: оно идёт по тому, что есть.
    // Ожидание опроса обрывает отмена хода (`raceCancel`): отмена не ошибка,
    // чтение идёт по тому, что уже есть; опрос не отменяется и доезжает в
    // фоне обычным путём (D15.3, «Ожидание внеочередного опроса»).
    if (job.mirror != null && job.state == JobState.running) {
      try {
        await (cancel == null ? _poll(job) : raceCancel(_poll(job), cancel));
      } on CancelledException {
        // Чтение продолжается без свежего опроса.
      }
    }
    if (wait > Duration.zero && tailLines == null) {
      await _waitForOutput(job, offset ?? job.cursor, wait, cancel);
    }
    final slice = tailLines != null
        ? job.sink.tail(tailLines)
        : job.sink.read(offset ?? job.cursor);
    return JobRead(
      job: job.snapshot(),
      text: slice.text,
      from: slice.from,
      to: slice.to,
      total: slice.total,
      gaps: slice.gaps,
    );
  }

  /// Срез вывода задачи [id] для хоста: не больше [maxBytes] байт целыми
  /// символами UTF-8, начиная с позиции [from] (байты исходного потока).
  ///
  /// Почему отдельно от [read]: хост (адаптер ACP) читает вывод по своему
  /// курсору, а курсор модели ([advanceCursor]) и ожидание `job_output` не
  /// должны сдвигаться (design.md change `stream-background-job-output`,
  /// D15). Метод синхронный и без опроса терминала: вывод уже в кольце.
  ///
  /// Если [from] вытеснен из кольца, срез начинается с его начала —
  /// [JobOutputSlice.from] больше запрошенного; заметки о потере нет, пропуск
  /// виден по `from` (D15, D17). Неизвестный [id] — `StateError`.
  JobOutputSlice slice(JobId id, {required int from, required int maxBytes}) =>
      _require(id).sink.slice(from, maxBytes: maxBytes);

  /// Сигнал «в задачу пришёл вывод»: выдаёт её [JobId], без данных.
  ///
  /// Почему сигнал, а не поток данных: медленный потребитель не копит память
  /// в ядре, кольцо уже ограничено `jobs.buffer_bytes`; хост по сигналу берёт
  /// [slice] с своей позиции (тот же приём, что [noticesChanged] +
  /// [pendingNotices], D15). Сигналов может быть меньше, чем кусков вывода.
  Stream<JobId> get outputChanged => _outputChanged.stream;

  /// Сдвигает курсор модели вперёд до [to] (D7). Только растёт: меньшее
  /// значение игнорируется, поэтому параллельные `job_output` и явный
  /// `offset` назад не теряют вывод. Неизвестный id игнорируется.
  void advanceCursor(JobId id, int to) {
    final job = _store[id];
    if (job != null && to > job.cursor) job.cursor = to;
  }

  /// Останавливает задачу [id] по причине [reason] и ждёт остановки.
  ///
  /// Состояние меняется синхронно. Если задача уже не `running`, процесс не
  /// трогается: возвращается снимок после той же остановки (D4, гонки).
  /// Неизвестный [id] — `StateError`.
  ///
  /// Для терминальной задачи и [JobKillReason.model] перед остановкой идёт
  /// внеочередной опрос; его ожидание ограничено первым из трёх событий:
  /// ответ, [killTimeout], отмена [cancel]. По сроку или отмене остановка идёт
  /// по известному состоянию — отмена хода остановку не отменяет, а брошенный
  /// опрос доезжает в фоне, и его поздний ответ отбрасывается (D15.3,
  /// «Ожидание внеочередного опроса»).
  Future<JobSnapshot> kill(
    JobId id,
    JobKillReason reason, {
    CancelToken? cancel,
  }) async {
    final job = _require(id);
    // Внеочередной опрос перед остановкой модели: процесс, вышедший сам,
    // получает `exited` до решения об остановке, и `job_kill` отвечает
    // `is not running` без `terminal/kill` (D15.3). Перед остановкой по сроку
    // и при закрытии сессии опроса нет: там ограничивает ENV-5, а итог
    // модели не показывается как «вышел или остановлен».
    if (reason == JobKillReason.model &&
        job.mirror != null &&
        job.state == JobState.running) {
      await _pollWithin(job, cancel);
    }
    if (job.state == JobState.running) _terminate(job, reason);
    await job.done.future;
    return job.snapshot();
  }

  /// Останавливает задачу [id] как [kill] с [JobKillReason.model] и отдаёт её
  /// последние [tailLines] строк вместе со снимком после остановки.
  ///
  /// Почему отдельно от пары [kill] и [read]: остановка моделью уведомления не
  /// даёт, поэтому при 32 завершённых задачах с неподтверждёнными уведомлениями
  /// забывается сразу именно она (design.md change
  /// `bound-background-job-memory`, D3), и [read] после [kill] бросил бы
  /// `StateError`. Здесь задача удерживается до чтения хвоста, затем предел
  /// применяется снова.
  ///
  /// Как использовать: вызывает только `job_kill`; `@internal` — не часть
  /// публичного API. Неизвестный [id] — `StateError`. Если сессию закрыли во
  /// время остановки, вывод уже отпущен и хвост может быть пустым.
  @internal
  Future<JobRead> killAndReadTail(
    JobId id, {
    required int tailLines,
    CancelToken? cancel,
  }) async {
    final job = _require(id);
    job.tailReaders++;
    try {
      final snapshot = await kill(id, JobKillReason.model, cancel: cancel);
      final tail = job.sink.tail(tailLines);
      return JobRead(
        job: snapshot,
        text: tail.text,
        from: tail.from,
        to: tail.to,
        total: tail.total,
        gaps: tail.gaps,
      );
    } finally {
      job.tailReaders--;
      _store.retain();
    }
  }

  /// Закрывает менеджер: останавливает все `running`-задачи параллельно
  /// (`sessionClose`), не дольше [killTimeout] на задачу (D5). Повторный
  /// вызов безвреден; новые запуски после начала закрытия отклоняются.
  ///
  /// После остановок кольца всех задач отпускаются, а [list] и [lookup]
  /// становятся пустыми: закрытый менеджер не держит вывода, даже если на него
  /// ещё кто-то ссылается (D6). Известные id и очередь уведомлений остаются.
  Future<void> closeAll() async {
    _closing = true;
    for (final job in List.of(_store.all)) {
      if (job.state == JobState.running) {
        _terminate(job, JobKillReason.sessionClose);
      }
    }
    await Future.wait([for (final job in _store.all) job.done.future]);
    for (final job in _store.all) {
      job.sink.release();
    }
    _store.clear();
    // Больше ни постановок, ни подтверждений: подписчики получают `done`.
    await _notices.close();
    await _outputChanged.close();
  }

  /// Уведомления о завершении, ждущие записи в журнал: FIFO по `settledAt`,
  /// копия, без удаления (D8).
  List<JobNotice> get pendingNotices => _notices.pending;

  /// Сколько уведомлений ждёт подтверждения.
  int get pendingNoticeCount => _notices.length;

  /// Удаляет уведомление задачи [id], когда сообщение `job_notice` попало в
  /// транскрипт хода (`MessageEnded`). Сбой записи журнала подтверждение не
  /// отменяет — он отдельно доходит как `AgentError(storage)`. Повтор и
  /// неизвестный id безвредны (D8).
  void acknowledgeNotice(JobId id) {
    // Снято закрепление задачи (D3, п. 2а): она могла остаться только из-за
    // уведомления.
    if (_notices.acknowledge(id)) _store.retain();
  }

  /// Срабатывает на постановку и на подтверждение уведомления.
  Stream<void> get noticesChanged => _notices.changed;

  // --- внутреннее ---

  ManagedJob _require(JobId id) =>
      _store[id] ?? (throw StateError('Unknown background job: $id'));

  /// Синхронный переход `running → [state]`; `false`, если уже терминальное.
  bool _settle(
    ManagedJob job,
    JobState state, {
    ExecExit? exit,
    JobKillReason? by,
  }) {
    if (job.state != JobState.running) return false;
    job.state = state;
    job.killedBy = by;
    job.exitCode = exit?.exitCode;
    job.signal = exit?.signal;
    job.endedAt = _clock.now();
    job.lifetime?.cancel();
    job.lifetime = null;
    job.pollTimer?.cancel();
    job.pollTimer = null;
    job.wake();
    return true;
  }

  void _onExit(ManagedJob job, ExecExit exit) {
    job.processExited = true;
    if (!job.exitedDone.isCompleted) job.exitedDone.complete();
    if (job.state != JobState.running) {
      // Процесс вышел посреди остановки: состояние уже решено, но код выхода
      // нужен логу `job.end`.
      job.exitCode ??= exit.exitCode;
      job.signal ??= exit.signal;
      // Вышел процесс задачи со сбоем остановки: слот свободен, закрепление
      // снято (D3, п. 2б; JOB-7).
      _store.retain();
      return;
    }
    // `ExecExit.lost()` — разрыв соединения терминальной задачи: переход
    // сразу, без ожидания опроса (D15.4); дальше путь тот же, что у `exited`:
    // уведомление, `job.end`, `release()` (у процесса без запроса).
    _settle(
      job,
      exit.lost ? JobState.lost : JobState.exited,
      exit: exit.lost ? null : exit,
    );
    unawaited(_completeExit(job));
  }

  /// Завершает задачу после выхода процесса или `lost` (D15.3).
  ///
  /// Почему у терминала свой срок: `release()` уходит клиенту ACP, а молчащий
  /// клиент не должен держать `kill(model)` и `closeAll` бесконечно; поэтому
  /// ожидание `release()` ограничено `killTimeout` («`release()` на пути
  /// выхода и `lost`»). У не-терминального процесса `release()` ждётся как раньше.
  ///
  /// Порядок: закрыть приёмник, записать итог в журнал, поставить
  /// уведомление, `job.end`, затем `release()`; `job.done` завершается всегда.
  Future<void> _completeExit(ManagedJob job) async {
    try {
      await _drainChunks(job);
      job.sink.finish();
      unawaited(job.chunks?.cancel());
      // Итог — в журнал раньше уведомления: сбой между ними восстанавливается
      // по записи (D13.3, D13.7).
      await _settledEvent(job, notice: true, queued: true);
      _notices.enqueue(job);
      _logEnd(job);
      if (job.process.kind == BackgroundEnvKind.terminal) {
        // Выход и `lost` терминала (в том числе со `stream`, D6): молчащий
        // клиент не должен держать `kill(model)` и `closeAll` дольше
        // `killTimeout` (D15.3).
        final deadline = _Deadline(_clock, killTimeout);
        try {
          await _releaseWithin(job, deadline.expired);
        } finally {
          deadline.cancel();
        }
      } else {
        await _release(job.process, {'job_id': job.id});
      }
    } finally {
      job.done.complete();
      _store.retain();
    }
  }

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
  Future<void> _drainChunks(ManagedJob job) async {
    if (job.mirror != null || job.chunksDone.isCompleted) return;
    final deadline = _Deadline(_clock, killTimeout);
    try {
      await Future.any<void>([job.chunksDone.future, deadline.expired]);
    } finally {
      deadline.cancel();
    }
  }

  void _terminate(ManagedJob job, JobKillReason reason) {
    _settle(
      job,
      reason == JobKillReason.timeout ? JobState.timedOut : JobState.killed,
      by: reason,
    );
    // Путь остановки выбирает `kind`, а не зеркало: терминальная задача со
    // `stream` тоже идёт одним сроком `killTimeout` (design.md
    // `stream-background-job-output`, D6, «Остановка»).
    unawaited(
      job.process.kind == BackgroundEnvKind.terminal
          ? _stopTerminal(job)
          : _stop(job),
    );
  }

  Future<void> _stop(ManagedJob job) async {
    try {
      job.signalsMaybeUnsent = await _killBounded(job.process, {
        'job_id': job.id,
      }, onTimeout: () => job.killTimedOut = true);
      await _finishStop(job);
    } finally {
      // Любой сбой выше не должен подвесить `kill` и `closeAll` (D4).
      job.done.complete();
      _store.retain();
    }
  }

  /// Остановка терминальной задачи: `kill() → финальный snapshot() →
  /// release()` (D15.3); при `stream` вместо `snapshot()` — ожидание
  /// `exited` и закрытия `chunks` (D6, «Ответ `terminal/kill` — не выход»).
  /// Слот освобождается после `release()` на любом исходе `kill()`: по ACP
  /// `terminal/release` сам завершает ещё работающую команду, поэтому
  /// [ManagedJob.signalsMaybeUnsent] у терминала не ставится.
  ///
  /// Один срок [killTimeout] (D15.3, «Срок») покрывает `kill()`, финальный
  /// опрос и ожидание ответа `release()`.
  Future<void> _stopTerminal(ManagedJob job) async {
    final deadline = _Deadline(_clock, killTimeout);
    try {
      if (job.mirror != null) {
        await _killAndFinalPoll(job, deadline);
      } else {
        await _killAndAwaitExit(job, deadline);
      }
      await _finishStop(job, deadline: deadline.expired);
    } finally {
      deadline.cancel();
      job.done.complete();
      _store.retain();
    }
  }

  /// Остановка ставит уведомление в очередь менеджера: по сроку и по просьбе
  /// пользователя (D8, D7 `stream-background-job-output`). По `job_kill`
  /// модели итог ей уже показан, по закрытию сессии доставлять некому.
  bool _queuesNotice(ManagedJob job) =>
      job.killedBy == JobKillReason.timeout ||
      job.killedBy == JobKillReason.user;

  /// Общий хвост остановки: сброс приёмника, итог в журнал, уведомление
  /// `timedOut`, `job.end`, `release()`.
  ///
  /// [deadline] — общий срок терминальной остановки: `release()` вызывается
  /// всегда, а ждётся не дольше остатка срока (D15.3, «`release()` и срок»).
  Future<void> _finishStop(ManagedJob job, {Future<void>? deadline}) async {
    // Закрыто для финальных опросов: поздний ответ уже ничего не меняет.
    job.pollClosed = true;
    // Сигнал мог не уйти (`kill()` бросил) или `kill()` не уложился в срок:
    // процесс жив, поток не закроется — ждать хвост нечего, срок не сжигаем.
    // Терминал со `stream` дочитал хвост в общем сроке ещё в
    // `_killAndAwaitExit`: второй `killTimeout` срок бы продлил (D6).
    if (!job.signalsMaybeUnsent &&
        !job.killTimedOut &&
        job.process.kind != BackgroundEnvKind.terminal) {
      await _drainChunks(job);
    }
    job.sink.finish();
    unawaited(job.chunks?.cancel());
    // Уведомления по `job_kill` модели нет: итог ей уже сообщил `job_kill`
    // (D8); в журнал это уходит как `notice: false`. По закрытию сессии
    // уведомление не ставится в очередь (её некому доставить), но запись
    // идёт без `notice: false` — его доставит восстановление (D13.7).
    // `ownerPid` итога — только если уведомление встанет в очередь (D13.8);
    // остановка пользователем — как по сроку (D7 `stream-background-job-output`).
    await _settledEvent(
      job,
      notice: job.killedBy != JobKillReason.model,
      queued: _queuesNotice(job),
    );
    if (_queuesNotice(job)) _notices.enqueue(job);
    _logEnd(job);
    if (deadline != null) {
      await _releaseWithin(job, deadline);
    } else {
      await _release(job.process, {'job_id': job.id});
    }
  }

  // --- зеркало терминала (D15.3) ---

  /// Взводит таймер следующего опроса. Таймер одноразовый и перевзводится
  /// после ответа: опросы не перекрываются и не копятся за медленным клиентом.
  void _armPoll(ManagedJob job) {
    job.pollTimer = _clock.timer(pollInterval, () {
      job.pollTimer = null;
      unawaited(_pollAndRearm(job));
    });
  }

  Future<void> _pollAndRearm(ManagedJob job) async {
    await _poll(job);
    if (job.state == JobState.running && job.pollTimer == null) _armPoll(job);
  }

  /// Один опрос `terminal/output` работающей задачи; применяет вывод и выход
  /// в одном такте. Ошибка опроса состояния не меняет (повторит следующий);
  /// ответ, пришедший после ухода из `running`, отбрасывается — вывод тогда
  /// заберёт финальный опрос остановки (stale-result protection, `AGENTS.md`
  /// §12).
  Future<void> _poll(ManagedJob job) => _serialPoll(job, () async {
    if (job.state != JobState.running || job.pollClosed) return;
    final answer = await _safeSnapshot(job.process);
    if (job.state != JobState.running) return;
    if (answer case Ok(:final value)) {
      _applyOutput(job, value);
      final exit = value.exit;
      if (exit != null) _onExit(job, exit);
    }
  });

  /// Опросы одной задачи идут строго по очереди: внеочередной ждёт идущий и
  /// выполняет свой, чтобы увидеть вывод, появившийся после начала идущего.
  Future<T> _serialPoll<T>(ManagedJob job, Future<T> Function() run) async {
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
  void _applyOutput(ManagedJob job, TerminalSnapshot snapshot) {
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

  /// Ждёт внеочередной опрос не дольше [killTimeout] и отмены [cancel]
  /// (первое из трёх). Опрос не отменяется: он остаётся в очереди и доезжает
  /// в фоне (D15.3, «Ожидание внеочередного опроса»).
  Future<void> _pollWithin(ManagedJob job, CancelToken? cancel) async {
    final deadline = _Deadline(_clock, killTimeout);
    try {
      await Future.any<void>([
        _poll(job),
        deadline.expired,
        if (cancel != null) cancel.onCancel.then((_) {}),
      ]);
    } finally {
      deadline.cancel();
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
  Future<void> _killAndFinalPoll(ManagedJob job, _Deadline deadline) async {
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
        _serialPoll(job, () async {
          if (job.pollClosed) {
            return const Err(ExecError(ExecErrorCode.unknown));
          }
          return _safeSnapshot(job.process);
        }),
        expiry,
      ]);
      if (answer == null) {
        timedOut = true;
      } else if (answer case Ok(:final value)) {
        _applyOutput(job, value);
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
  /// уходит без ожидания. Код и сигнал в итог кладёт `_onExit`
  /// (`exitCode ??=`), `state` и `killedBy` не меняются.
  Future<void> _killAndAwaitExit(ManagedJob job, _Deadline deadline) async {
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

  /// [queued] — уведомление встанет в очередь этого менеджера: итоговая запись
  /// тогда несёт `ownerPid` пробы (D13.8).
  Future<void> _settledEvent(
    ManagedJob job, {
    required bool notice,
    required bool queued,
  }) async {
    final emit = _emit;
    if (emit == null) return;
    await _emitSafely(
      job,
      JobSettled(
        _sessionId!,
        job: job.snapshot(),
        notice: notice,
        ownerPid: queued ? _probe?.pid : null,
      ),
      emit,
    );
  }

  /// Эмит события журнала не отменяет запуск и остановку (D13.3).
  ///
  /// `job.emit_failed` (warning, `job_id`, без текста ошибки, D9) означает сбой
  /// подписчика `Agent.emit`, отличного от писателя (проекция ACP, хост), а НЕ
  /// сбой журнала и не то, что запись не легла: запись делает писатель, и её
  /// сбой — это `session.append.failed` и `AgentError(storage)`. Пропуск записи
  /// писателем после сбоя — `job.record_skipped` (D13.3, предел).
  Future<void> _emitSafely(
    ManagedJob job,
    AgentEvent event,
    Future<void> Function(AgentEvent event) emit,
  ) async {
    try {
      await emit(event);
    } on Object {
      _logger.log(
        LogLevel.warning,
        'job.emit_failed',
        fields: {'job_id': job.id},
      );
    }
  }

  /// `kill()` не дольше [killTimeout]: истечение срока пишет
  /// `job.kill_timeout`, сбой `kill()` — `job.kill_failed` (оба warning, поля
  /// [fields], без текста ошибки, D9). Ожидание ограничено [killTimeout], поэтому
  /// `closeAll` не виснет.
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
    final expired = Completer<void>();
    final timer = _clock.timer(killTimeout, () {
      if (!expired.isCompleted) expired.complete();
    });
    var failed = false;
    final stopped = process.kill().then(
      (_) {},
      onError: (Object _) {
        failed = true;
      },
    );
    var timedOut = false;
    await Future.any([stopped, expired.future.then((_) => timedOut = true)]);
    timer.cancel();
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

  void _logEnd(ManagedJob job) {
    _logger.log(
      LogLevel.info,
      'job.end',
      fields: {
        'job_id': job.id,
        'state': job.state.name,
        if (job.exitCode != null) 'exit_code': job.exitCode,
        if (job.signal != null) 'signal': job.signal,
        if (job.killedBy != null) 'killed_by': job.killedBy!.name,
        'duration_ms': job.endedAt!.difference(job.startedAt).inMilliseconds,
        'output_bytes': job.sink.total,
      },
    );
  }

  Future<void> _waitForOutput(
    ManagedJob job,
    int from,
    Duration wait,
    CancelToken? cancel,
  ) async {
    var expired = false;
    final timer = _clock.timer(wait, () {
      expired = true;
      job.wake();
    });
    var cancelled = cancel?.isCancelled ?? false;
    // `Future.then` снять нельзя, поэтому по окончании ожидания обработчик
    // обнуляется: токен хода живёт дольше `job_output`, и каждое ожидание
    // иначе удерживало бы задачу через своё замыкание.
    void Function()? onCancelled = () {
      cancelled = true;
      job.wake();
    };
    cancel?.onCancel.then((_) => onCancelled?.call());
    try {
      while (job.sink.total <= from &&
          job.state == JobState.running &&
          !expired &&
          !cancelled) {
        final waiter = Completer<void>();
        job.waiters.add(waiter);
        try {
          await waiter.future;
        } finally {
          job.waiters.remove(waiter);
        }
      }
    } finally {
      timer.cancel();
      onCancelled = null;
    }
  }
}

/// Срок на `Clock`: одноразовый таймер и future его истечения.
final class _Deadline {
  _Deadline(Clock clock, Duration duration) {
    _timer = clock.timer(duration, () {
      if (!_expired.isCompleted) _expired.complete();
    });
  }

  final _expired = Completer<void>();
  late final ClockTimer _timer;

  Future<void> get expired => _expired.future;

  bool get isExpired => _expired.isCompleted;

  void cancel() => _timer.cancel();
}
