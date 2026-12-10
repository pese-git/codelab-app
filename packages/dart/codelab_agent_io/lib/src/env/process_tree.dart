import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Абсолютные пути `ps`, из которых берётся первый существующий файл
/// (design.md change `add-background-jobs`, D13.9, мера 3).
///
/// Почему не `PATH`: каталоги `PATH` процесса агента могут вести в рабочую
/// папку проекта (`./bin`, `node_modules/.bin`, `direnv`), и `ps`, положенный
/// туда моделью, запускался бы с правами агента. Системы, где `ps` лежит только
/// вне списка (NixOS, Guix), теряют обход дерева: решение Q12, предел описан в
/// `doc/` пакета.
const psSearchPaths = ['/bin/ps', '/usr/bin/ps'];

/// Абсолютные пути `kill` (проба `kill -0`), см. [psSearchPaths].
const killSearchPaths = ['/bin/kill', '/usr/bin/kill'];

/// Первый существующий файл из [paths] или `null`.
///
/// Как использовать: результат запоминается вызывающим — для списков по
/// умолчанию это [psExecutable] и [killExecutable].
String? firstExistingTool(List<String> paths) {
  for (final path in paths) {
    if (File(path).existsSync()) return path;
  }
  return null;
}

/// `ps` для обхода дерева: первый существующий из [psSearchPaths]; поиск идёт
/// один раз и общий для пробы процессов, остановки `exec` и stdio-серверов
/// MCP (D13.9). `null` — `ps` нет в списке.
final String? psExecutable = firstExistingTool(psSearchPaths);

/// `kill` для `kill -0` пробы: первый существующий из [killSearchPaths].
final String? killExecutable = firstExistingTool(killSearchPaths);

/// Срок одного запуска `ps` или `kill` (design.md change
/// `add-background-jobs`, D13.9, мера 9; решение Q15).
///
/// Почему: зависший `ps` (подложенный или просто залипший) иначе держал бы
/// остановку `exec`, MCP-сервера и восстановление сирот, а его процессы
/// копились бы. Как использовать: все запуски внешних программ пакета идут
/// через [runTool]; по истечении срока процесс получает `SIGKILL` (это наш
/// ребёнок), и вызов завершается [ProcessException].
const toolRunTimeout = Duration(seconds: 2);

/// Запускает [executable] со сроком [toolRunTimeout] и возвращает код и
/// вывод.
///
/// Почему не `Process.run`: у `Process.run` нет срока, и зависший процесс
/// остался бы жить (D13.9, мера 9). После срока процесс убивается `SIGKILL`,
/// его каналы не ждутся (потомок мог унаследовать их и держать открытыми), и
/// вызов завершается [ProcessException]: для снимка таблицы это ошибка
/// (мера 7), для `isAlive` — `true`, для `startTime` — `null` (решают
/// вызывающие).
Future<ProcessResult> runTool(
  String executable,
  List<String> arguments, {
  Map<String, String>? environment,
}) async {
  final process = await Process.start(
    executable,
    arguments,
    environment: environment,
  );
  final stdout = process.stdout.transform(utf8.decoder).join();
  final stderr = process.stderr.transform(utf8.decoder).join();
  final int code;
  try {
    code = await process.exitCode.timeout(toolRunTimeout);
  } on TimeoutException {
    process.kill(ProcessSignal.sigkill);
    // Ошибки чтения каналов убитого процесса не должны стать необработанными.
    unawaited(stdout.then<void>((_) {}, onError: (Object _) {}));
    unawaited(stderr.then<void>((_) {}, onError: (Object _) {}));
    throw ProcessException(
      executable,
      arguments,
      'timed out after ${toolRunTimeout.inSeconds} s',
    );
  }
  return ProcessResult(process.pid, code, await stdout, await stderr);
}

/// Завершение дерева процессов, запущенного самим агентом
/// (`agent-core-architecture` §4.6, шаг 6).
///
/// Почему так: Dart не умеет запустить процесс в новой группе процессов,
/// поэтому потомки находятся по снимку таблицы процессов и получают сигнал за
/// один проход — иначе убитый родитель отдаст детей init, и они выпадут из
/// следующего снимка.
///
/// Для чего: останавливает процесс `exec` по таймауту, `job_kill`
/// (`LocalExecutionEnv`) и корень stdio-сервера MCP (`StdioProcessTransport`).
///
/// Без снимка (мягкая деградация, D13.9, мера 3): корень — наш ребёнок, и его
/// останавливает handle `Process`, а не pid из таблицы. Если снимок не
/// получен (`ps` нет в [psSearchPaths], ненулевой код, срок), корень получает
/// `SIGTERM`, ждёт до [grace] и `SIGKILL`, после чего вызов завершается
/// исходной ошибкой: не обойдены только потомки, и вызывающий узнаёт об этом.
/// Ошибка второго снимка (после паузы) — `SIGKILL` по первому снимку и та же
/// ошибка. [ps] — путь к `ps` вместо [psExecutable] (шов тестов, как у
/// [processParents]).
Future<void> terminateTree(
  Process process, {
  Duration grace = const Duration(seconds: 2),
  String? ps,
}) async {
  if (Platform.isWindows) {
    await Process.run('taskkill', ['/T', '/F', '/PID', '${process.pid}']);
    return;
  }
  final List<int> family;
  try {
    family = [process.pid, ...await descendantsOf(process.pid, ps: ps)];
  } on Object {
    // Снимка нет: корень останавливается по handle, потомки не обходятся.
    process.kill(ProcessSignal.sigterm);
    final exited = await process.exitCode
        .then((_) => true)
        .timeout(grace, onTimeout: () => false);
    if (!exited) process.kill(ProcessSignal.sigkill);
    rethrow;
  }
  for (final pid in family) {
    Process.killPid(pid, ProcessSignal.sigterm);
  }
  final exited = await process.exitCode
      .then((_) => true)
      .timeout(grace, onTimeout: () => false);
  final Set<int> survivors;
  try {
    survivors = {...family, ...await _descendantsOfAny(family, ps)};
  } on Object {
    // Второй снимок не получен: добиваем то, что нашли первым. Вышедший
    // корень не трогаем: его pid мог уйти другому процессу.
    for (final pid in family) {
      if (exited && pid == process.pid) continue;
      Process.killPid(pid, ProcessSignal.sigkill);
    }
    rethrow;
  }
  if (exited) {
    survivors.remove(process.pid);
  }
  for (final pid in survivors) {
    Process.killPid(pid, ProcessSignal.sigkill);
  }
}

Future<Set<int>> _descendantsOfAny(List<int> roots, String? ps) async {
  final children = childrenOf(await processParents(ps: ps));
  final out = <int>{};
  final queue = [...roots];
  while (queue.isNotEmpty) {
    final pid = queue.removeLast();
    for (final child in children[pid] ?? const <int>[]) {
      if (out.add(child)) {
        queue.add(child);
      }
    }
  }
  return out;
}

/// Таблица `pid → ppid` из `ps -A -o pid=,ppid=`.
///
/// [ps] — путь к `ps` вместо [psExecutable] (шов пробы процессов и тестов).
/// Снимок fail-closed (D13.9, мера 7): без `ps`, при ненулевом коде выхода и
/// при сроке [toolRunTimeout] — [ProcessException]; частичная таблица не
/// отдаётся, иначе вызывающий слал бы сигналы «вслепую» или не исключил бы
/// предков агента.
Future<Map<int, int>> processParents({String? ps}) async {
  final path = _requirePs(ps);
  final result = await runTool(path, ['-A', '-o', 'pid=,ppid=']);
  if (result.exitCode != 0) {
    throw ProcessException(path, const [], 'ps exited with ${result.exitCode}');
  }
  final parents = <int, int>{};
  for (final line in '${result.stdout}'.split('\n')) {
    final parts = line.trim().split(RegExp(r'\s+'));
    if (parts.length != 2) {
      continue;
    }
    final pid = int.tryParse(parts[0]);
    final ppid = int.tryParse(parts[1]);
    if (pid != null && ppid != null) {
      parents[pid] = ppid;
    }
  }
  return parents;
}

/// Таблица `ppid → дети` по таблице [parents] (`pid → ppid`).
Map<int, List<int>> childrenOf(Map<int, int> parents) {
  final children = <int, List<int>>{};
  parents.forEach((pid, ppid) => (children[ppid] ??= []).add(pid));
  return children;
}

String _requirePs(String? ps) {
  final path = ps ?? psExecutable;
  if (path == null) {
    throw ProcessException(
      'ps',
      const [],
      'ps not found in ${psSearchPaths.join(', ')}',
    );
  }
  return path;
}

/// Потомки [root] (без него самого) на сейчас; пусто на Windows, где дерево
/// снимает `taskkill /T`.
///
/// Зачем отдельно от [terminateTree]: снимок берётся ДО того, как корень
/// выйдет, — после выхода корня потомки отдаются init и в таблице процессов
/// уже не связаны с ним (stdio-транспорт MCP, D9). Ошибка снимка
/// пробрасывается ([processParents]); вызывающий решает, что делать без
/// потомков. [ps] — см. [processParents].
Future<List<int>> descendantsOf(int root, {String? ps}) async {
  if (Platform.isWindows) {
    return const [];
  }
  final children = childrenOf(await processParents(ps: ps));
  final out = <int>[root];
  for (var i = 0; i < out.length; i++) {
    out.addAll(children[out[i]] ?? const []);
  }
  return out.skip(1).toList();
}

/// Завершает [pids], если они ещё живы: `SIGTERM`, ожидание до [grace] и
/// `SIGKILL` оставшимся. Для потомков, переживших корень: они уже не наши
/// дети, поэтому выход определяется по таблице процессов. [ps] — см.
/// [processParents].
///
/// [deadline] — крайний срок действия, отсчитываемый от входа в функцию
/// (D13.9, мера 9): после него `SIGKILL` не отправляется, а вызов завершается
/// [TimeoutException] — внешний срок ядра уже истёк, и поздний сигнал пришёл
/// бы после записанного исхода. Срок и пауза измеряются `Stopwatch`
/// (монотонные часы): перевод настенных часов не сдвигает ни срок, ни паузу
/// перед `SIGKILL`. `null` — прежнее поведение (MCP: потомки своего ребёнка,
/// внешнего срока ядра нет). Проверка присутствия по таблице fail-closed
/// ([processParents]): ошибка `ps` — исключение, а не «все мертвы».
Future<void> terminatePids(
  List<int> pids, {
  Duration grace = const Duration(seconds: 5),
  String? ps,
  Duration? deadline,
}) async {
  final watch = Stopwatch()..start();
  var alive = await _alive(pids, ps);
  if (alive.isEmpty) {
    return;
  }
  for (final pid in alive) {
    Process.killPid(pid, ProcessSignal.sigterm);
  }
  bool expired() => deadline != null && watch.elapsed >= deadline;
  final pauseStart = watch.elapsed;
  while (watch.elapsed - pauseStart < grace) {
    if (expired()) throw _deadlineExceeded();
    alive = await _alive(alive, ps);
    if (alive.isEmpty) {
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  final stillAlive = await _alive(alive, ps);
  if (expired()) throw _deadlineExceeded();
  for (final pid in stillAlive) {
    Process.killPid(pid, ProcessSignal.sigkill);
  }
}

TimeoutException _deadlineExceeded() =>
    TimeoutException('deadline passed before SIGKILL: stop is not confirmed');

/// Из [pids] — те, что есть в таблице процессов.
Future<List<int>> _alive(List<int> pids, String? ps) async {
  if (pids.isEmpty) {
    return const [];
  }
  final path = _requirePs(ps);
  final result = await runTool(path, ['-A', '-o', 'pid=']);
  if (result.exitCode != 0) {
    throw ProcessException(path, const [], 'ps exited with ${result.exitCode}');
  }
  final present = {
    for (final line in '${result.stdout}'.split('\n'))
      ?int.tryParse(line.trim()),
  };
  return [
    for (final pid in pids)
      if (present.contains(pid)) pid,
  ];
}
