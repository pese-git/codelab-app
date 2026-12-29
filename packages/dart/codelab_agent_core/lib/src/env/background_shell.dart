import '../util/result.dart';
import 'execution_env.dart';

/// Где работает фоновый процесс: на машине агента или в терминале клиента.
///
/// Почему: журнал `job` (§17.9.10) и восстановление после сбоя различают
/// задачи по месту выполнения — локальный `pid` проверяется пробой ОС, а
/// терминал клиента отсюда проверить нельзя (design.md change
/// `add-background-jobs`, D13.4, D13.6). Задачи менеджера итерации 2 всегда
/// `local`; `terminal` вводит итерация 3 (D15) вместе с env клиента ACP.
///
/// Имя в журнале — `name` значения (`local`, `terminal`).
enum BackgroundEnvKind {
  /// Процесс агента на этой машине.
  local,

  /// Терминал клиента ACP (`terminal/create`).
  terminal,
}

/// Откуда `JobManager` берёт вывод и выход фонового процесса.
///
/// Почему: путь менеджера выбирается не по месту исполнения
/// ([BackgroundEnvKind]), а по способу доставки данных: терминал клиента с
/// расширением `terminalEvents` присылает вывод потоком, как локальный
/// процесс, а без него — только опросом `terminal/output` (design.md change
/// `stream-background-job-output`, D6).
///
/// Как использовать: процесс сообщает значение через
/// [BackgroundProcess.outputSource]; `JobManager` при `stream` не заводит
/// зеркало и таймер опроса, при `poll` — ведёт опрос (D5, D6). У локального
/// процесса значение всегда `stream`.
enum BackgroundOutputSource {
  /// Вывод — [BackgroundProcess.chunks], выход — [BackgroundProcess.exited];
  /// таймера опроса и внеочередного `snapshot()` нет.
  stream,

  /// Вывод и выход — опрос [BackgroundProcess.snapshot] (итерация 3).
  poll,
}

/// Выход фонового процесса: код или сигнал.
///
/// Почему: у `Shell.exec` результат приходит после выхода, а у фоновой
/// задачи выход — отдельное событие ([BackgroundProcess.exited]); процесс,
/// убитый сигналом, не имеет кода, поэтому поля взаимодополняющие.
///
/// Для чего: `JobManager` по нему выбирает состояние задачи и текст
/// уведомления. Как использовать: env создаёт значение при выходе процесса;
/// ровно одно из полей непустое, кроме случая, когда ОС не сообщила причину
/// (design.md change `add-background-jobs`, D3).
///
/// [ExecExit.lost] — единственное значение, которое `exited` процесса в
/// терминале клиента несёт вместо кода: соединение, создавшее терминал,
/// разорвано, и наблюдать процесс больше нечем (D15.2, D15.4). У значения нет
/// ни кода, ни сигнала; менеджер переводит задачу в `JobState.lost`.
final class ExecExit {
  const ExecExit({this.exitCode, this.signal}) : lost = false;

  /// Процесс потерян вместе с соединением клиента (D15.2); кода и сигнала нет.
  const ExecExit.lost() : exitCode = null, signal = null, lost = true;

  /// Код выхода; `null`, если процесс убит сигналом.
  final int? exitCode;

  /// Имя сигнала (`SIGTERM`); `null`, если процесс вышел сам.
  final String? signal;

  /// `true` — процесс потерян, а не вышел: см. [ExecExit.lost].
  final bool lost;

  @override
  String toString() =>
      lost ? 'ExecExit.lost()' : 'ExecExit(code: $exitCode, signal: $signal)';
}

/// Ответ `terminal/output` терминала клиента: весь текущий вывод и выход.
///
/// Почему: клиент хранит вывод сам и отдаёт его целиком (хвост не больше
/// `outputByteLimit`), поэтому приращение для приёмника вычисляет менеджер
/// по длине и по якорю (`17-9-background-commands.md` §17.9.8; design.md
/// change `add-background-jobs`, D15.2, D15.3).
///
/// Для чего: единственный канал, которым терминальный процесс отдаёт вывод и
/// выход менеджеру. Как использовать: реализация порта строит значение из
/// ответа клиента; [truncated] — клиент уже отбросил начало вывода; [exit] —
/// `exitStatus` ответа (`null`, пока процесс работает). Код выхода и последний
/// вывод приходят вместе, поэтому менеджер применяет их в одном такте.
final class TerminalSnapshot {
  const TerminalSnapshot({
    required this.output,
    required this.truncated,
    this.exit,
  });

  /// Весь вывод терминала на момент ответа.
  final String output;

  /// Клиент отбросил начало вывода из-за `outputByteLimit`.
  final bool truncated;

  /// Выход процесса; `null`, пока он работает. Никогда не `lost` (D15.3).
  final ExecExit? exit;
}

/// Параметры фонового запуска [BackgroundShell.spawn].
///
/// Почему: у фоновой команды нет `timeout`, `cancel` и `onOutput` — срок
/// жизни и остановку держит `JobManager`, а вывод идёт потоком
/// [BackgroundProcess.chunks]. Оставлено только то, что нужно env для запуска
/// (design.md change `add-background-jobs`, D3).
///
/// Как использовать: [cwd] и [env] строятся так же, как у `ExecOptions`
/// (ENV-6: allowlist окружения плюс явные переменные).
final class BackgroundExecOptions {
  BackgroundExecOptions({
    required this.cwd,
    this.env = const {},
    this.outputByteLimit = 1 << 20,
    this.onTerminal,
  });

  /// Абсолютный каталог или относительный к `cwd` env.
  final String cwd;

  /// Поверх минимального окружения (ENV-6).
  final Map<String, String> env;

  /// Предел вывода для env, который хранит вывод сам (терминал клиента ACP).
  final int outputByteLimit;

  /// ACP: id терминала для встраивания в `tool_call` (итерация 3 change).
  final void Function(String terminalId)? onTerminal;

  /// Копия с другим [cwd]: обёртки подставляют проверенный абсолютный путь.
  BackgroundExecOptions copyWith({String? cwd}) => BackgroundExecOptions(
    cwd: cwd ?? this.cwd,
    env: env,
    outputByteLimit: outputByteLimit,
    onTerminal: onTerminal,
  );
}

/// Живой фоновый процесс, запущенный [BackgroundShell.spawn].
///
/// Почему отдельный объект: у фона нет одного результата после выхода —
/// есть поток вывода, момент выхода и остановка по требованию (D3,
/// альтернатива (а)).
///
/// Как использовать: владелец (`JobManager`) подписывается на [chunks],
/// ждёт [exited], вызывает [kill] при остановке и [release] после
/// терминального состояния. [kill] и [release] идемпотентны.
abstract interface class BackgroundProcess {
  /// Где работает процесс: `local` или `terminal` клиента (D15.2).
  ///
  /// Менеджер по нему решает, нужно ли зеркало: у `terminal` вывод и выход
  /// берутся опросом [snapshot], а не потоком [chunks].
  BackgroundEnvKind get kind;

  /// Откуда приходят вывод и выход: поток или опрос (D6 change
  /// `stream-background-job-output`). `local` — всегда [BackgroundOutputSource.stream].
  BackgroundOutputSource get outputSource;

  /// Pid процесса хоста; `null` у терминала клиента.
  int? get pid;

  /// Id терминала клиента ACP (итерация 3); у локального процесса `null`.
  String? get terminalId;

  /// Декодированный вывод stdout и stderr в порядке поступления.
  Stream<String> get chunks;

  /// Выход процесса: код или сигнал.
  ///
  /// У терминала клиента завершается только значением [ExecExit.lost] при
  /// разрыве соединения, создавшего терминал; выход самого процесса виден
  /// в [snapshot] (D15.2). После разрыва процесс не шлёт запросов `terminal/*`.
  Future<ExecExit> get exited;

  /// Текущий вывод и выход терминала клиента (`terminal/output`, D15.2).
  ///
  /// Только для `kind: terminal`; менеджер у `local` его не вызывает, а ответ
  /// такого процесса — `Err(ExecError(unknown))`. Ожидаемые сбои (таймаут
  /// ответа, ошибка JSON-RPC, разрыв) — `Err`, не исключение.
  Future<Result<TerminalSnapshot, ExecError>> snapshot();

  /// Завершает дерево процессов (§4.6, шаг 6) не дольше чем за 5 с (ENV-5).
  /// Повторный вызов ждёт ту же остановку и сигналов не шлёт.
  Future<void> kill();

  /// Отпускает ресурсы: локально — отписка от пайпов, ACP — `terminal/release`.
  Future<void> release();
}

/// Опциональная возможность env: фоновый запуск команды (проверка `is`).
///
/// Почему: `Shell.exec` возвращается после выхода процесса, а dev-серверу
/// нужен процесс, который живёт между ходами (`agent-core-architecture`
/// §4.2, §17.9.2.1; design.md change `add-background-jobs`, D3).
///
/// Для чего: единственный способ узнать, что env умеет фон, — `env is
/// BackgroundShell`. Обёртки (`BoundedEnv`, `ListingOverlayEnv`) реализуют
/// порт, только если его реализует внутренний env (ENV-4).
///
/// Как использовать: [spawn] возвращается сразу после запуска. Ожидаемые
/// сбои — значения `Err(ExecError)` с кодами `spawnFailed`,
/// `shellUnavailable`, `outsideWorkspace` (ENV-1).
abstract interface class BackgroundShell {
  Future<Result<BackgroundProcess, ExecError>> spawn(
    String command,
    BackgroundExecOptions options,
  );
}
