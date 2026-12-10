import '../tools/agent_tool.dart' show ContentTrust;

/// Идентификатор фоновой задачи: `job_` и 8 символов `[0-9a-z]` (D4).
///
/// Почему `String`, а не extension type: id идёт в аргументы `job_output` и
/// `job_kill` и в тексты результатов как есть; обёртка добавила бы
/// преобразования без выигрыша.
typedef JobId = String;

/// Состояние фоновой задачи (design.md change `add-background-jobs`, D4).
///
/// Почему закрытый список: машина состояний итерации 1 — `running →
/// exited | killed | timedOut`; терминальное состояние не меняется (CON-005).
/// `interrupted` приходит в итерации 2, `lost` — в итерации 3, вместе со
/// своими потребителями (D4, «Состав типов по итерациям»).
enum JobState {
  /// Процесс запущен и не остановлен.
  running,

  /// Процесс вышел сам: [JobSnapshot.exitCode] или [JobSnapshot.signal].
  exited,

  /// Агент остановил процесс; кто — в [JobSnapshot.killedBy].
  killed,

  /// Истёк срок жизни `maxDuration`; процесс остановлен агентом.
  timedOut;

  /// `true`, если состояние уже не изменится.
  bool get isTerminal => this != running;
}

/// Кто остановил задачу (D4). `user` и `drain` приходят вместе с доской задач
/// и `codelab -p` (вне этого change).
enum JobKillReason {
  /// Модель вызвала `job_kill`: уведомления не будет.
  model,

  /// Закрытие сессии (`AgentSession.close`, D5).
  sessionClose,

  /// Истёк срок жизни `jobs.max_duration`.
  timeout,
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
  });

  final JobId id;

  /// Снимок задачи в момент завершения.
  final JobSnapshot job;

  /// Последние ≤ 20 строк и ≤ 2048 байт вывода; пусто, если вывода не было.
  final String tail;
  final DateTime settledAt;
}
