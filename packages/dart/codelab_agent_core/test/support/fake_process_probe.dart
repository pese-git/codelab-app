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
/// жизни (Windows), поэтому тесты 2.3 и счётчик [calls] не меняются. Геттер
/// пока без `@override`: в порту `ProcessProbe` его добавит реализация 2.4a.
final class FakeProcessProbe implements ProcessProbe {
  FakeProcessProbe({
    this.host = 'host-a',
    Map<int, DateTime?>? alive,
    this.terminateError,
    this.pid,
  }) : alive = alive ?? {};

  /// Pid процесса агента (D13.8); `null` — владелец не записывается.
  final int? pid;

  @override
  final String host;
  final Object? terminateError;
  final Map<int, DateTime?> alive;

  final isAliveCalls = <int>[];
  final startTimeCalls = <int>[];
  final terminated = <int>[];

  /// Сколько обращений к пробе всего: «проба не вызывалась» (JOB-4).
  int get calls =>
      isAliveCalls.length + startTimeCalls.length + terminated.length;

  @override
  Future<bool> isAlive(int pid) async {
    isAliveCalls.add(pid);
    return alive.containsKey(pid);
  }

  @override
  Future<DateTime?> startTime(int pid) async {
    startTimeCalls.add(pid);
    return alive[pid];
  }

  @override
  Future<void> terminateTree(int pid) async {
    terminated.add(pid);
    final error = terminateError;
    if (error != null) throw error;
    alive.remove(pid);
  }
}
