/// Ошибка остановки фоновой задачи: потомки не обойдены.
///
/// Почему: `ProcessTree.terminate` исключений не бросает и сообщает о том, что
/// таблицу процессов получить не удалось, статусом `failed` (design.md change
/// `add-client-process-tree-termination`, D5, D9). Менеджер задач ждёт от
/// `kill()` ошибку, чтобы записать `job.kill_failed` и держать слот до выхода
/// процесса, поэтому статус превращается в исключение здесь.
///
/// Для чего: типизированная причина вместо `ProcessException` и общего
/// `Exception` (`AGENTS.md` §15). Полей нет намеренно: текст ОС, путь `ps` и
/// pid в журнал попадать не должны (D8).
///
/// Как использовать: бросает `kill()` локальной фоновой задачи после того, как
/// корень уже остановлен; вызывающему достаточно знать, что потомки могли
/// остаться. В барель пакета тип не экспортируется.
final class TreeWalkFailed implements Exception {
  const TreeWalkFailed();

  @override
  String toString() => 'TreeWalkFailed: descendants are not confirmed stopped';
}
