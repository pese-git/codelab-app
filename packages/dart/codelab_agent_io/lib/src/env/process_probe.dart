import 'dart:io';
import 'dart:io' as io show pid;

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:meta/meta.dart';

import 'process_tree.dart';

/// Проба процессов локальной ОС для восстановления фоновых задач
/// (design.md change `add-background-jobs`, D13.1; `agent-core-architecture`
/// §17.9.9; спецификация `agent-execution-env` «Проба процессов ОС»).
///
/// Почему: ядро web-безопасно и ОС не знает (PKG-1), а после сбоя агента нужно
/// опознать процесс записанной задачи: жив ли он и тот ли это процесс (`pid`
/// мог достаться чужому — поэтому сверяется время старта).
///
/// Для чего: единственная реализация порта [ProcessProbe] для хостов с
/// `dart:io`; дерево потомков завершается тем же кодом, что и дерево
/// фонового процесса и stdio-сервера MCP (`process_tree.dart`).
///
/// Как использовать: хост создаёт `LocalProcessProbe()` и передаёт в
/// `AgentCoreServices.processProbe`. macOS и Linux: `isAlive` — `kill -0`,
/// `startTime` — `ps -o lstart= -p` с `LC_ALL=C` (английские имена месяцев).
/// Windows (решение Q6): `startTime` всегда `null`, `isAlive` всегда `true`
/// (не проверяется — безопасная сторона), `terminateTree` — `taskkill`; без
/// времени старта сирота не опознаётся и не трогается.
///
/// Недоверенный `pid` (D13.9): запись журнала могла быть подделана, поэтому
/// `ps` и `kill` запускаются по абсолютным путям из [psSearchPaths] и
/// [killSearchPaths], а не по `PATH` (мера 3); без `kill` `isAlive` даёт
/// `true`, без `ps` `startTime` даёт `null`, а `terminateTree` не шлёт
/// сигналов и завершается ошибкой. `terminateTree` не трогает свой процесс и
/// его предков (мера 2). Поиск `ps` и `kill` — помощники `process_tree.dart`,
/// которые служат только этой пробе (остановку `exec` и MCP-серверов ведёт
/// `ProcessTree` из `codelab_process`).
final class LocalProcessProbe implements ProcessProbe {
  LocalProcessProbe()
    : _ps = psExecutable,
      _kill = killExecutable,
      _isWindows = Platform.isWindows,
      _environment = null,
      _fileExists = null,
      _runTaskkill = null;

  /// Проба с подменённой платформой и окружением: только для теста
  /// «`taskkill` по абсолютному пути» (design.md change
  /// `add-client-process-tree-termination`, D6, задача 5.4). Публичный
  /// конструктор остаётся без аргументов; `ps` и `kill` на подменённой
  /// платформе не используются.
  @visibleForTesting
  LocalProcessProbe.withPlatform({
    required bool isWindows,
    Map<String, String>? environment,
    bool Function(String path)? fileExists,
    Future<ProcessResult> Function(String executable, List<String> arguments)?
    runTaskkill,
  }) : _ps = null,
       _kill = null,
       _isWindows = isWindows,
       _environment = environment,
       _fileExists = fileExists,
       _runTaskkill = runTaskkill;

  /// Проба с подменённым списком путей `ps` и `kill`: только для тестов
  /// («нет ps и kill из списка», D13.9).
  @visibleForTesting
  LocalProcessProbe.withToolPaths({
    required List<String> psPaths,
    required List<String> killPaths,
  }) : _ps = firstExistingTool(psPaths),
       _kill = firstExistingTool(killPaths),
       _isWindows = Platform.isWindows,
       _environment = null,
       _fileExists = null,
       _runTaskkill = null;

  /// Найденные `ps` и `kill`; `null` — данные недоступны (D13.9, мера 3).
  final String? _ps;
  final String? _kill;

  /// Платформа и окружение: шов теста Windows-ветки (без Windows-среды её не
  /// проверить). `null`-значения — настоящие `Platform` и файловая система.
  final bool _isWindows;
  final Map<String, String>? _environment;
  final bool Function(String path)? _fileExists;
  final Future<ProcessResult> Function(
    String executable,
    List<String> arguments,
  )?
  _runTaskkill;

  /// Одно имя и для записи `job`, и для сравнения при восстановлении, поэтому
  /// нормализация не нужна (D13.1).
  @override
  String get host => Platform.localHostname;

  /// Pid этого процесса агента (`ownerPid`, D13.8). На Windows `null`: там
  /// `isAlive` всегда `true`, и записанный владелец считался бы живым вечно.
  @override
  int? get pid => _isWindows ? null : io.pid;

  @override
  Future<bool> isAlive(int pid) async {
    if (_isWindows) return true;
    final kill = _kill;
    if (kill == null) return true;
    try {
      final result = await runTool(kill, [
        '-0',
        '$pid',
      ], environment: _cEnvironment);
      if (result.exitCode == 0) return true;
      // `kill -0` чужого процесса даёт EPERM (процесс жив): мёртвым считается
      // только «No such process», остальное — безопасная сторона.
      return !'${result.stderr}'.contains('No such process');
    } on Object {
      return true;
    }
  }

  @override
  Future<DateTime?> startTime(int pid) async {
    if (_isWindows) return null;
    final ps = _ps;
    if (ps == null) return null;
    try {
      final result = await runTool(ps, [
        '-o',
        'lstart=',
        '-p',
        '$pid',
      ], environment: _cEnvironment);
      if (result.exitCode != 0) return null;
      return parseLstart('${result.stdout}');
    } on Object {
      return null;
    }
  }

  /// Завершает [pid] и его потомков (D13.9, меры 2, 7, 9).
  ///
  /// Порядок: снимок таблицы → проверка полноты (свой pid обязан быть в
  /// снимке, иначе цепочку предков не построить — ошибка без сигналов) →
  /// цель-агент, предок или init — [TreeTermination.protectedTarget] без
  /// сигналов → сигналы потомкам цели с крайним сроком [_signalDeadline] от
  /// начала вызова: он меньше внешнего срока ядра (7 с, D13.5), и `SIGKILL`
  /// не придёт после записанного исхода. Мёртвый pid — пустая работа.
  @override
  Future<TreeTermination> terminateTree(int pid) async {
    // Монотонные часы: срок не зависит от перевода времени (мера 9).
    final watch = Stopwatch()..start();
    if (_isWindows) {
      // Только абсолютный `%SystemRoot%\System32\taskkill.exe`: поиск по имени
      // идёт через текущий каталог и `PATH`, и подложенный `taskkill.exe` в
      // рабочей папке запустился бы с правами агента (D6; то же, от чего `ps`
      // защищён абсолютным путём, D13.9, мера 3). Недопустимый `SystemRoot` —
      // ошибка без запуска, как отсутствие `ps` на POSIX. Срок запуска —
      // `runTool` (2 с).
      final taskkill = _taskkillPath();
      if (taskkill == null) {
        throw ProcessException(
          'taskkill',
          const [],
          'SystemRoot does not point to taskkill.exe',
        );
      }
      final arguments = ['/T', '/F', '/PID', '$pid'];
      await (_runTaskkill ?? (exe, args) => runTool(exe, args))(
        taskkill,
        arguments,
      );
      return TreeTermination.attempted;
    }
    // Без `ps` снимка нет, а сигналы «вслепую» недопустимы: ошибка до первого
    // сигнала (D13.9, мера 3).
    final ps = _ps;
    if (ps == null) {
      throw ProcessException('ps', const [], 'ps not found');
    }
    // Снимок до сигналов: после выхода корня потомки отдаются init и в
    // таблице уже не связаны с ним.
    final parents = await processParents(ps: ps);
    // Снимок без своего pid неполон (пустой вывод, обрезанная таблица):
    // цепочки предков по нему нет, и защита агента молча не сработала бы.
    if (!parents.containsKey(io.pid)) {
      throw ProcessException(ps, const [], 'process table has no own pid');
    }
    // Свой процесс и предки (до init включительно) не завершаются никогда
    // (D13.9, мера 2); init добавлен явно — в контейнере цепочка может
    // оборваться раньше.
    final protected = {io.pid, 1};
    var ancestor = parents[io.pid];
    while (ancestor != null && protected.add(ancestor)) {
      ancestor = parents[ancestor];
    }
    // Цель — сам агент или его предок: сигналов нет вовсе (у предка в дереве
    // соседние программы пользователя).
    if (pid <= 1 || protected.contains(pid)) {
      return TreeTermination.protectedTarget;
    }
    final children = childrenOf(parents);
    final family = [pid];
    for (var i = 0; i < family.length; i++) {
      family.addAll(children[family[i]] ?? const []);
    }
    // Потомки агента (живые задачи, MCP) не исключаются: законная уборка
    // сироты того же процесса (D13.9, мера 2).
    await terminatePids(
      [
        for (final p in family)
          if (!protected.contains(p)) p,
      ],
      ps: ps,
      deadline: _signalDeadline - watch.elapsed,
    );
    return TreeTermination.attempted;
  }

  /// Путь `taskkill.exe` по `SystemRoot` или `null`.
  ///
  /// Правило то же, что в `ProcessTree` пакета `codelab_process` (D6):
  /// абсолютный путь с буквой диска, без `..`, файл существует. Правило
  /// повторено здесь, а не вынесено: `ProcessTree` не публикует его, а проба
  /// сирот — отдельный контракт (D9, Q4).
  String? _taskkillPath() {
    final root = (_environment ?? Platform.environment)['SystemRoot'];
    if (root == null || !RegExp(r'^[A-Za-z]:[\\/]').hasMatch(root)) {
      return null;
    }
    if (root.split(RegExp(r'[\\/]')).contains('..')) return null;
    final path =
        '${root.replaceFirst(RegExp(r'[\\/]+$'), '')}\\System32\\taskkill.exe';
    final exists = _fileExists ?? (String p) => File(p).existsSync();
    return exists(path) ? path : null;
  }

  /// Крайний срок сигналов `terminateTree`: меньше внешнего срока ядра 7 с
  /// (D13.5) на запас для `SIGKILL`; решение Q15.
  static const _signalDeadline = Duration(milliseconds: 6500);

  static const _cEnvironment = {'LC_ALL': 'C'};
}

/// Английские имена месяцев вывода `ps` при `LC_ALL=C`.
const _months = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

/// Разбор вывода `ps -o lstart=`: `Tue Oct 21 08:02:00 2026` (день может быть
/// дополнен пробелом, вокруг — пробелы и перевод строки) как местное время →
/// UTC. Незнакомый месяц, неполная строка и нечисловые поля — `null`.
///
/// Верхнеуровневая функция в `src/`, в барель пакета не экспортируется: нужна
/// тестам разбора (задача 2.8).
DateTime? parseLstart(String output) {
  final parts = output.trim().split(RegExp(r'\s+'));
  if (parts.length != 5) return null;
  final month = _months.indexOf(parts[1]) + 1;
  final day = int.tryParse(parts[2]);
  final year = int.tryParse(parts[4]);
  final time = parts[3].split(':');
  if (month == 0 || day == null || year == null || time.length != 3) {
    return null;
  }
  final h = int.tryParse(time[0]);
  final m = int.tryParse(time[1]);
  final s = int.tryParse(time[2]);
  if (h == null || m == null || s == null) return null;
  return DateTime(year, month, day, h, m, s).toUtc();
}
