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
final class ExecExit {
  const ExecExit({this.exitCode, this.signal});

  /// Код выхода; `null`, если процесс убит сигналом.
  final int? exitCode;

  /// Имя сигнала (`SIGTERM`); `null`, если процесс вышел сам.
  final String? signal;

  @override
  String toString() => 'ExecExit(code: $exitCode, signal: $signal)';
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
  /// Pid процесса хоста; `null` у терминала клиента.
  int? get pid;

  /// Id терминала клиента ACP (итерация 3); у локального процесса `null`.
  String? get terminalId;

  /// Декодированный вывод stdout и stderr в порядке поступления.
  Stream<String> get chunks;

  /// Выход процесса: код или сигнал.
  Future<ExecExit> get exited;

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
