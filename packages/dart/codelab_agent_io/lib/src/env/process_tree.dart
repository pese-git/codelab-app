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

/// Завершение дерева процессов (`agent-core-architecture` §4.6, шаг 6).
///
/// Почему так: Dart не умеет запустить процесс в новой группе процессов,
/// поэтому потомки находятся по снимку таблицы процессов и получают сигнал за
/// один проход — иначе убитый родитель отдаст детей init, и они выпадут из
/// следующего снимка.
///
/// Для чего: останавливает процесс `exec` по таймауту и `job_kill`
/// (`LocalExecutionEnv`). Без `ps` из [psSearchPaths] снимок не строится, и
/// ошибка выходит до первого сигнала (D13.9, мера 3).
Future<void> terminateTree(
  Process process, {
  Duration grace = const Duration(seconds: 2),
}) async {
  if (Platform.isWindows) {
    await Process.run('taskkill', ['/T', '/F', '/PID', '${process.pid}']);
    return;
  }
  final family = await _descendants(process.pid);
  for (final pid in family) {
    Process.killPid(pid, ProcessSignal.sigterm);
  }
  final exited = await process.exitCode
      .then((_) => true)
      .timeout(grace, onTimeout: () => false);
  final survivors = {...family, ...await _descendantsOfAny(family)};
  if (exited) {
    survivors.remove(process.pid);
  }
  for (final pid in survivors) {
    Process.killPid(pid, ProcessSignal.sigkill);
  }
}

/// [root] и все его потомки, в ширину.
Future<List<int>> _descendants(int root) async {
  final children = childrenOf(await processParents());
  final out = <int>[root];
  for (var i = 0; i < out.length; i++) {
    out.addAll(children[out[i]] ?? const []);
  }
  return out;
}

Future<Set<int>> _descendantsOfAny(List<int> roots) async {
  final children = childrenOf(await processParents());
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
/// Без `ps` — [ProcessException]: снимка нет, и вызывающий не должен слать
/// сигналы «вслепую».
Future<Map<int, int>> processParents({String? ps}) async {
  final result = await Process.run(_requirePs(ps), ['-A', '-o', 'pid=,ppid=']);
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
/// уже не связаны с ним (stdio-транспорт MCP, D9). [ps] — см. [processParents].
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
Future<void> terminatePids(
  List<int> pids, {
  Duration grace = const Duration(seconds: 5),
  String? ps,
}) async {
  var alive = await _alive(pids, ps);
  if (alive.isEmpty) {
    return;
  }
  for (final pid in alive) {
    Process.killPid(pid, ProcessSignal.sigterm);
  }
  final deadline = DateTime.now().add(grace);
  while (DateTime.now().isBefore(deadline)) {
    alive = await _alive(alive, ps);
    if (alive.isEmpty) {
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  for (final pid in await _alive(alive, ps)) {
    Process.killPid(pid, ProcessSignal.sigkill);
  }
}

/// Из [pids] — те, что есть в таблице процессов.
Future<List<int>> _alive(List<int> pids, String? ps) async {
  if (pids.isEmpty) {
    return const [];
  }
  final result = await Process.run(_requirePs(ps), ['-A', '-o', 'pid=']);
  final present = {
    for (final line in '${result.stdout}'.split('\n'))
      ?int.tryParse(line.trim()),
  };
  return [
    for (final pid in pids)
      if (present.contains(pid)) pid,
  ];
}
