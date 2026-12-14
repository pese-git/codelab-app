import '../env/background_shell.dart' show BackgroundEnvKind;
import '../tools/agent_tool.dart' show ContentTrust;

/// Идентификатор фоновой задачи: `job_` и 8 символов `[0-9a-z]` (D4).
///
/// Почему `String`, а не extension type: id идёт в аргументы `job_output` и
/// `job_kill` и в тексты результатов как есть; обёртка добавила бы
/// преобразования без выигрыша.
typedef JobId = String;

/// Состояние фоновой задачи (design.md change `add-background-jobs`, D4).
///
/// Почему закрытый список: машина состояний менеджера — `running →
/// exited | killed | timedOut | lost`; терминальное состояние не меняется
/// (CON-005).
/// `interrupted` появляется только у задач, восстановленных из журнала
/// (итерация 2, D13.6): живой менеджер его не выставляет. `lost` — итерация 3
/// (D15.4): терминал клиента потерян вместе с соединением, наблюдать задачу
/// нечем.
enum JobState {
  /// Процесс запущен и не остановлен.
  running,

  /// Процесс вышел сам: [JobSnapshot.exitCode] или [JobSnapshot.signal].
  exited,

  /// Агент остановил процесс; кто — в [JobSnapshot.killedBy].
  killed,

  /// Истёк срок жизни `maxDuration`; процесс остановлен агентом.
  timedOut,

  /// Агент перестал отслеживать задачу: сессия закрыта аварийно или процесс
  /// агента остановился (запись `interrupted`, D13.6). Исход — в
  /// [JobSnapshot.recovery].
  interrupted,

  /// Задача в терминале клиента ACP, соединение которого разорвано: клиент
  /// завершает терминалы при отключении, а новое соединение его `terminalId`
  /// не знает (D15.4). Слот не держит; уведомление ставится в очередь.
  lost,
}

/// Имена состояний и причин остановки в записи `job` журнала (D13.4).
///
/// Почему здесь: имя в журнале — стабильный формат на диске, и прямое и
/// обратное преобразование должны жить рядом с перечислением, а не в
/// писателе и разборщике по отдельности.
extension JobStateWire on JobState {
  /// `running`, `exited`, `killed`, `timed_out`, `interrupted`, `lost`.
  String get wire => switch (this) {
    JobState.timedOut => 'timed_out',
    _ => name,
  };

  /// Состояние по имени из журнала; `null` — имя незнакомо.
  static JobState? fromWire(Object? value) {
    for (final s in JobState.values) {
      if (s.wire == value) return s;
    }
    return null;
  }
}

/// Имя причины остановки в записи `job`: `model`, `session_close`, `timeout`, `user`.
extension JobKillReasonWire on JobKillReason {
  String get wire => switch (this) {
    JobKillReason.sessionClose => 'session_close',
    _ => name,
  };

  static JobKillReason? fromWire(Object? value) {
    for (final r in JobKillReason.values) {
      if (r.wire == value) return r;
    }
    return null;
  }
}

/// Исход восстановления задачи после сбоя (D13.6): что сделано с её процессом
/// и что знает модель.
///
/// Почему хранится в записи `interrupted`: агент мог упасть между записью и
/// доставкой уведомления, а повторная проверка дала бы другой ответ (процесс
/// убит прошлым восстановлением). Имя в журнале — [wire].
enum JobRecovery {
  /// Процесс опознан (хост, `pid`, время старта) и завершён.
  killed('killed'),

  /// Процесс этой машины жив, но не опознан или не завершился; не трогается.
  left('left'),

  /// Процесс этой машины не жив.
  gone('gone'),

  /// Отсюда проверить нельзя: терминал клиента, другой хост, нет пробы или
  /// `pid`. Фразы с `pid` в уведомлении нет.
  unknown('unknown');

  const JobRecovery(this.wire);

  /// Значение поля `recovery` записи `job`.
  final String wire;

  /// Исход по имени из журнала; `null` — поле пусто или неизвестно.
  static JobRecovery? fromWire(Object? value) {
    for (final r in values) {
      if (r.wire == value) return r;
    }
    return null;
  }
}

/// Кто остановил задачу (D4; `stream-background-job-output`, D7, D15).
///
/// `drain` приходит вместе с `codelab -p` (вне этого change).
enum JobKillReason {
  /// Модель вызвала `job_kill`: уведомления не будет.
  model,

  /// Закрытие сессии (`AgentSession.close`, D5).
  sessionClose,

  /// Истёк срок жизни `jobs.max_duration`.
  timeout,

  /// Остановил пользователь через хост (`SessionBackgroundJobs.stopByUser`).
  ///
  /// В отличие от [model] модель узнаёт об этом уведомлением (§17.9.6), а
  /// итоговая запись журнала идёт с `killedBy: "user"` и `ownerPid` без
  /// `notice: false`, как у [timeout] (design.md change
  /// `stream-background-job-output`, D7).
  user,
}

/// Параметры запуска задачи в `JobManager.start`.
///
/// Как использовать: `ExecTool` строит спецификацию после разрешения и
/// успешного `spawn`. [trust] вычисляется один раз при запуске
/// (`exec.outputTrust(args)`) и действует всю жизнь задачи: по нему
/// `job_output`, `job_kill` и уведомление огораживают вывод (JOB-6, D7).
final class JobSpec {
  const JobSpec({
    required this.toolCallId,
    required this.command,
    required this.cwd,
    required this.maxDuration,
    this.trust = ContentTrust.untrusted,
  });

  final String toolCallId;
  final String command;
  final String cwd;

  /// Срок жизни: по истечении задача получает `timedOut` (`jobs.max_duration`).
  final Duration maxDuration;
  final ContentTrust trust;
}

/// Неизменяемый снимок задачи на момент запроса.
///
/// Почему снимок: менеджер меняет состояние синхронно, а читатели (инструменты,
/// сессия) не должны видеть полупереход. Для логов он не используется:
/// команда и `cwd` в логи не попадают (D9).
final class JobSnapshot {
  const JobSnapshot({
    required this.id,
    required this.toolCallId,
    required this.command,
    required this.cwd,
    required this.pid,
    required this.trust,
    required this.state,
    required this.startedAt,
    required this.outputBytes,
    this.exitCode,
    this.signal,
    this.killedBy,
    this.endedAt,
    this.kind = BackgroundEnvKind.local,
    this.recovery,
    this.terminalId,
  });

  final JobId id;
  final String toolCallId;
  final String command;
  final String cwd;

  /// Pid процесса хоста; `null`, если процесс его не сообщает.
  final int? pid;
  final ContentTrust trust;
  final JobState state;
  final int? exitCode;
  final String? signal;
  final JobKillReason? killedBy;
  final DateTime startedAt;

  /// Момент терминального перехода; `null`, пока задача `running`.
  final DateTime? endedAt;

  /// Байты исходного потока, уже сброшенные в кольцо.
  final int outputBytes;

  /// Где работает процесс: берётся у `BackgroundProcess.kind` (итерация 3,
  /// D15.2); у восстановленных из журнала — поле записи `job` (D13.4).
  final BackgroundEnvKind kind;

  /// Исход восстановления; только у `interrupted` (D13.6).
  final JobRecovery? recovery;

  /// Id терминала клиента ACP; только у `kind: terminal` (D13.4, D15.2).
  /// Идёт в итоговую запись `job`, чтобы восстановление знало терминал.
  final String? terminalId;
}

/// Результат `JobManager.read`: срез вывода и снимок задачи.
///
/// [from], [to], [total] и [gaps] — как у `JobOutputSlice`; усечение §6.3.5 и
/// заметки делает инструмент, а не менеджер (D7).
final class JobRead {
  const JobRead({
    required this.job,
    required this.text,
    required this.from,
    required this.to,
    required this.total,
    this.gaps = const [],
  });

  final JobSnapshot job;
  final String text;
  final int from;
  final int to;
  final int total;
  final List<(int, int)> gaps;
}

/// Уведомление о завершении задачи, ждущее доставки модели (D8).
///
/// Для чего: очередь живёт в `JobManager` и отдаётся просмотром
/// (`pendingNotices`); удаляет её только `acknowledgeNotice` после записи
/// сообщения в журнал, поэтому недоставленное уведомление не теряется.
final class JobNotice {
  const JobNotice({
    required this.id,
    required this.job,
    required this.tail,
    required this.settledAt,
    this.restored = false,
  });

  final JobId id;

  /// Снимок задачи в момент завершения.
  final JobSnapshot job;

  /// Последние ≤ 20 строк и ≤ 2048 байт вывода; пусто, если вывода не было.
  final String tail;
  final DateTime settledAt;

  /// Уведомление собрано из журнала после сбоя или закрытия (D13.7): хвоста
  /// вывода нет, текст получает фразу `Its output is no longer available.`.
  final bool restored;
}
