import 'dart:async';

import 'package:codelab_agent_core/codelab_agent_core.dart';

/// Фейковая проба процессов ОС для тестов восстановления фоновых задач
/// (`agent-sessions` «Восстановление фоновых задач после сбоя»; design.md
/// change `add-background-jobs`, D13; PKG-6).
///
/// Почему: ядро не обращается к ОС (PKG-1), а сценарии «сирота», «чужой pid»,
/// «процесс мёртв» зависят от того, что видит проба. Тест задаёт таблицу
/// живых процессов и их времени старта, и без `ps` и настоящих pid.
///
/// Как использовать: [alive] — `pid → время старта` живых процессов (`null`
/// значение — жив, но время старта проба сообщить не может). Вызовы
/// записываются в [isAliveCalls], [startTimeCalls], [terminated]. [host] —
/// имя текущего хоста, часть порта (D13.1). [startTime] отдаёт значение таблицы
/// как есть, без усечения до секунд: усечение при сравнении и записи — забота
/// ядра (D13.4), и тест «доли секунды» проверяет именно её. [terminateError]
/// заставляет `terminateTree` бросить ошибку после записи вызова (сценарий
/// `job.kill_failed`, D13.6); [isAlive] при ошибке проверки в фейке не
/// моделируется. [pid] — pid «этого» процесса агента для `ownerPid` записей
/// `job` (D13.8, задача 2.4a); по умолчанию `null`, как у пробы без проверки
/// жизни (Windows), поэтому тесты 2.3 и счётчик [calls] не меняются.
///
/// Управляемые ответы (задача 2.8, D13.5, D13.6, D13.9): [onIsAlive],
/// [onStartTime] и [onTerminate] вызываются ПОСЛЕ записи обращения в журнал
/// вызовов и подменяют ответ таблицы [alive]. Тест через них заставляет вызов
/// зависнуть (`never()`), бросить ошибку, ответить по сигналу (`Completer`) или
/// по часам теста (`clock.delay`), а также различает первое обращение и
/// перепроверку по номеру вызова (`call`, с единицы, отдельно на каждый
/// метод). Если [onTerminate] задан, состояние [alive] после него определяет
/// сам тест: «процесс игнорирует SIGTERM» — хук ничего не удаляет, «убит, но
/// завершение бросило ошибку» — хук удаляет и бросает. [inFlight] и
/// [maxInFlight] считают одновременно идущие вызовы пробы (пул из 4, D13.9,
/// мера 5).
final class FakeProcessProbe implements ProcessProbe {
  FakeProcessProbe({
    this.host = 'host-a',
    Map<int, DateTime?>? alive,
    this.terminateError,
    this.pid,
    this.onIsAlive,
    this.onStartTime,
    this.onTerminate,
    this.answer = TreeTermination.attempted,
  }) : alive = alive ?? {};

  /// Ответ `terminateTree` (D13.1): `protectedTarget` — цель агент или его
  /// предок, процесс из [alive] не удаляется; `attempted` — как обычно.
  final TreeTermination answer;

  /// Подменяет ответ `isAlive`; `call` — номер вызова (с единицы).
  Future<bool> Function(int pid, int call)? onIsAlive;

  /// Подменяет ответ `startTime`; `call` — номер вызова (с единицы).
  Future<DateTime?> Function(int pid, int call)? onStartTime;

  /// Подменяет `terminateTree`: после него [alive] меняет сам хук.
  Future<void> Function(int pid)? onTerminate;

  /// Pid процесса агента (D13.8); `null` — владелец не записывается.
  @override
  final int? pid;

  @override
  final String host;
  final Object? terminateError;
  final Map<int, DateTime?> alive;

  final isAliveCalls = <int>[];
  final startTimeCalls = <int>[];
  final terminated = <int>[];

  /// Сколько вызовов пробы идёт прямо сейчас и сколько их было одновременно
  /// не больше (вызов идёт от входа в метод до завершения его ответа).
  int inFlight = 0;
  int maxInFlight = 0;

  Future<T> _track<T>(Future<T> Function() body) async {
    inFlight++;
    if (inFlight > maxInFlight) maxInFlight = inFlight;
    try {
      return await body();
    } finally {
      inFlight--;
    }
  }

  /// Сколько обращений к пробе всего: «проба не вызывалась» (JOB-4).
  int get calls =>
      isAliveCalls.length + startTimeCalls.length + terminated.length;

  @override
  Future<bool> isAlive(int pid) => _track(() async {
    isAliveCalls.add(pid);
    final hook = onIsAlive;
    if (hook != null) return hook(pid, isAliveCalls.length);
    return alive.containsKey(pid);
  });

  @override
  Future<DateTime?> startTime(int pid) => _track(() async {
    startTimeCalls.add(pid);
    final hook = onStartTime;
    if (hook != null) return hook(pid, startTimeCalls.length);
    return alive[pid];
  });

  @override
  Future<TreeTermination> terminateTree(int pid) => _track(() async {
    terminated.add(pid);
    final hook = onTerminate;
    if (hook != null) {
      await hook(pid);
      return answer;
    }
    final error = terminateError;
    if (error != null) throw error;
    if (answer == TreeTermination.attempted) alive.remove(pid);
    return answer;
  });
}

/// Вызов пробы, который не завершится никогда: «зависшая проба» (D13.9).
/// Ядро обязано уйти по сроку `Clock`, а не ждать ответа.
Future<T> never<T>() => Completer<T>().future;
