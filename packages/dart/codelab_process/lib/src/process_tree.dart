import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:meta/meta.dart';

/// Абсолютные пути `ps`: берётся первый существующий файл (design.md change
/// `add-client-process-tree-termination`, D4; `add-background-jobs`, D13.9,
/// мера 3).
///
/// Почему не `PATH`: каталоги `PATH` могут вести в рабочую папку проекта
/// (`./bin`, `node_modules/.bin`, `direnv`), и подложенный туда `ps`
/// запускался бы с правами клиента или агента. Системы, где `ps` лежит только
/// вне списка (NixOS, Guix), теряют обход дерева: снимок получает статус
/// `failed`, а корень завершается по handle.
const _psSearchPaths = ['/bin/ps', '/usr/bin/ps'];

/// Предел одного вызова `ps` (D4).
const _psLimit = Duration(milliseconds: 500);

/// Шаг опроса таблицы процессов внутри срока `grace` (D2, шаг 3).
const _pollInterval = Duration(milliseconds: 100);

/// Предел одного запуска `taskkill` на Windows (D6).
const _taskkillLimit = Duration(seconds: 2);

/// Статус снимка дерева (D3–D6).
///
/// Почему отдельный тип, а не исключение: диагностическая утилита не должна
/// ронять `kill()` порта или `close()` транспорта (D5); вызывающий читает
/// статус из итога и пишет в журнал.
enum ProcessTreeStatus {
  /// Таблица процессов прочитана полностью, потомки сверены по паре (pid,
  /// время старта).
  ok,

  /// Таблицу получить не удалось (нет `ps`, ненулевой код, срок, неполное
  /// чтение): потомки сигналов не получали, корень завершён по handle.
  failed,

  /// Платформа не отдаёт состав дерева (Windows: `taskkill /T` строит дерево
  /// сам и не сообщает его в разбираемом виде, D6).
  unsupported,
}

/// Идентичность процесса — пара (pid, время старта), D7.
///
/// Почему не один pid: снимок живёт до ~8 с (у stdio-транспорта он снят до
/// `stdin.close()`), и за это время pid потомка мог перейти чужому процессу
/// пользователя. Время старта — строка `lstart` как её отдаёт `ps`
/// (точность — секунда), сравнивается как есть.
final class ProcessIdentity {
  const ProcessIdentity(this.pid, this.startTime);

  final int pid;

  /// Нормализованное время старта: пять полей `lstart` через один пробел.
  final String startTime;

  @override
  bool operator ==(Object other) =>
      other is ProcessIdentity &&
      other.pid == pid &&
      other.startTime == startTime;

  @override
  int get hashCode => Object.hash(pid, startTime);

  @override
  String toString() => 'ProcessIdentity($pid, $startTime)';
}

/// Снимок потомков корня на момент, пока корень жив (D3).
///
/// Для чего: вызывающий берёт снимок до того, как корень может выйти (до
/// `stdin.close()` транспорта), и передаёт его в [ProcessTree.terminate] — после
/// выхода корня потомки отданы init, и связь с ним в таблице потеряна.
///
/// Снимок не отдаёт наружу ничего, кроме числа потомков и статуса, в журнал:
/// pid и команд в журнале клиента быть не должно (D8).
final class ProcessTreeSnapshot {
  const ProcessTreeSnapshot({
    required this.rootPid,
    required this.status,
    this.descendants = const [],
  });

  /// Корень, с которого снят снимок: [ProcessTree.terminate] принимает снимок
  /// только своего корня.
  final int rootPid;

  final ProcessTreeStatus status;

  /// Потомки корня (без него самого) в порядке обхода в ширину; пусто при
  /// [ProcessTreeStatus.failed] и [ProcessTreeStatus.unsupported].
  final List<ProcessIdentity> descendants;
}

/// Итог завершения дерева (D8).
///
/// Только числа и статус: pid, команд и аргументов в нём нет, поэтому
/// вызывающий может писать итог в журнал как есть. Пакет сам журнал не пишет.
final class ProcessTreeTermination {
  const ProcessTreeTermination({
    required this.descendants,
    required this.killed,
    required this.snapshot,
  });

  /// Потомков в составе, получившем `SIGTERM` (без корня).
  final int descendants;

  /// Процессов, получивших `SIGKILL`, включая корень, если его пришлось
  /// добивать.
  final int killed;

  /// Статус чтения таблицы; [ProcessTreeStatus.failed] значит, что часть
  /// потомков могла остаться без сигнала (D5).
  final ProcessTreeStatus snapshot;
}

/// Шов чтения таблицы процессов: вывод `ps -A -o pid=,ppid=,lstart=`.
///
/// Контракт: вызов укладывается в `limit` или бросает [TimeoutException]
/// (по превышению процесс утилиты убивается); любой отказ — исключение.
typedef ProcessTableReader = Future<String> Function(Duration limit);

/// Шов отправки сигнала потомку по pid (`Process.killPid`).
typedef PidSignaler = bool Function(int pid, ProcessSignal signal);

/// Шов запуска `taskkill`: код выхода; по превышению `limit` —
/// [TimeoutException].
typedef TaskkillRunner =
    Future<int> Function(
      String executable,
      List<String> arguments,
      Duration limit,
    );

/// Завершение дерева дочернего процесса.
///
/// Почему: Dart не умеет запустить процесс в новой группе процессов, поэтому
/// потомки находятся по снимку таблицы процессов; сигнал одному корню потомков
/// не останавливает (design.md change `add-client-process-tree-termination`,
/// D1, D2).
///
/// Для чего: единая реализация для `StdioAcpTransport`, `terminal/*` клиента,
/// `exec` и MCP stdio агента. Журнала нет: итог возвращается значением (D8).
///
/// Как использовать: `const ProcessTree()`. Если корень может выйти раньше,
/// чем дерево понадобится завершить (stdio-транспорт ждёт EOF), снимок берётся
/// заранее — [snapshot] — и передаётся в [terminate]. Иначе — [terminate] без
/// снимка. Исключение наружу не выходит (D5): отказ таблицы — статус
/// [ProcessTreeStatus.failed] в итоге.
final class ProcessTree {
  /// Системная таблица процессов (`ps` по абсолютному пути) и `dart:io`.
  const ProcessTree()
    : _readTable = null,
      _killPid = null,
      _runTaskkill = null,
      _ownPid = null,
      _isWindows = null,
      _environment = null,
      _fileExists = null,
      _psPaths = null;

  /// Шов тестов (D1): чтение таблицы, сигналы, `taskkill`, свой pid, признак
  /// платформы, окружение, проверка файла и пути `ps`. Отказы `ps`, чужой pid в
  /// таблице, цикл и ветку Windows на настоящей таблице не проверить.
  @visibleForTesting
  const ProcessTree.withSeams({
    ProcessTableReader? readTable,
    PidSignaler? killPid,
    TaskkillRunner? runTaskkill,
    int? ownPid,
    bool? isWindows,
    Map<String, String>? environment,
    bool Function(String path)? fileExists,
    List<String>? psPaths,
  }) : _readTable = readTable,
       _killPid = killPid,
       _runTaskkill = runTaskkill,
       _ownPid = ownPid,
       _isWindows = isWindows,
       _environment = environment,
       _fileExists = fileExists,
       _psPaths = psPaths;

  final ProcessTableReader? _readTable;
  final PidSignaler? _killPid;
  final TaskkillRunner? _runTaskkill;
  final int? _ownPid;
  final bool? _isWindows;
  final Map<String, String>? _environment;
  final bool Function(String path)? _fileExists;
  final List<String>? _psPaths;

  bool get _windows => _isWindows ?? Platform.isWindows;

  /// Потомки [root] на сейчас, каждый — парой (pid, время старта).
  ///
  /// Почему отдельно от [terminate]: связь «родитель → потомок» есть в таблице,
  /// только пока родитель жив, поэтому снимок берётся до того, как корень
  /// может выйти (D3).
  ///
  /// Почему принимается [Process], а не pid: по одному pid нельзя отличить
  /// живой корень от чужого процесса, получившего его номер после выхода
  /// корня, а сверка пар (D7) защищает pid потомков, но не корня. Выход
  /// корня определяется по его handle (как `_RootExit` в [terminate]).
  ///
  /// Корень уже вышел до чтения — `ps` не вызывается, результат
  /// [ProcessTreeStatus.ok] без потомков (это не отказ: иначе каждое закрытие
  /// упавшего сервера давало бы ложное предупреждение). Корень вышел за время
  /// чтения — таблица отбрасывается, результат тот же: его pid в ней уже мог
  /// принадлежать чужому процессу.
  ///
  /// [limit] — срок одного вызова `ps`; значение больше 500 мс (D1, D4)
  /// усекается до 500 мс, транспорт передаёт остаток дедлайна EOF, если он
  /// меньше. Отказ — [ProcessTreeStatus.failed], а не исключение; на
  /// Windows — [ProcessTreeStatus.unsupported].
  Future<ProcessTreeSnapshot> snapshot(
    Process root, {
    Duration limit = _psLimit,
  }) async {
    final rootPid = root.pid;
    if (_windows) {
      return ProcessTreeSnapshot(
        rootPid: rootPid,
        status: ProcessTreeStatus.unsupported,
      );
    }
    final exit = _RootExit(root);
    // Флаг выхода выставляется в микрозадаче: дать ей отработать.
    await exit.settle();
    ProcessTreeSnapshot exited() =>
        ProcessTreeSnapshot(rootPid: rootPid, status: ProcessTreeStatus.ok);
    if (exit.exited) return exited();
    try {
      final table = await _read(limit > _psLimit ? _psLimit : limit);
      await exit.settle();
      if (exit.exited) return exited();
      if (!table.has(rootPid)) {
        throw const _TableUnavailable('root pid is not in the process table');
      }
      final members = _collectMembers(
        table,
        rootPid: rootPid,
        rootAlive: true,
        known: const [],
      );
      return ProcessTreeSnapshot(
        rootPid: rootPid,
        status: ProcessTreeStatus.ok,
        descendants: members,
      );
    } on Object {
      return ProcessTreeSnapshot(
        rootPid: rootPid,
        status: ProcessTreeStatus.failed,
      );
    }
  }

  /// Завершает [root] и его потомков: `SIGTERM`, общий срок [grace],
  /// `SIGKILL` выжившим (D2).
  ///
  /// Порядок (POSIX): состав собирается одним чтением таблицы, затем всем сразу
  /// уходит `SIGTERM` — иначе убитый родитель отдал бы детей init, и они
  /// выпали бы из обхода. Срок [grace] общий для дерева и считается от
  /// `SIGTERM`: потомок не теряет срок из-за того, что корень вышел раньше
  /// (сервер, запущенный `sh -c`, успевает записать состояние по своему
  /// `SIGTERM`). По сроку берётся повторный снимок (обработчик `SIGTERM` мог
  /// породить новых детей), и `SIGKILL` получают выжившие и корень, если он не
  /// вышел; кода выхода после `SIGKILL` не ждём.
  ///
  /// Сигнал потомку идёт только по удачному чтению таблицы того же прохода, в
  /// котором совпала его пара (pid, время старта), D7: так pid, перешедший
  /// чужому процессу, сигнала не получает. Корень — наш ребёнок и сигналится
  /// через handle, пока его код выхода не получен. pid ≤ 1, свой pid и предки
  /// (D2) сигналов не получают.
  ///
  /// [snapshot] — снимок, взятый заранее с этого же корня (иначе
  /// [ArgumentError]): `ok` — таблица читается заново и берутся члены снимка с
  /// совпавшей парой и потомки корня; `failed` — `ps` не вызывается, сигналы
  /// получает только корень (D3). Без снимка при вышедшем корне сигналов и
  /// вызовов `ps` нет.
  ///
  /// Отказ `ps` (D5) исключением не выходит: итог `snapshot: failed`,
  /// потомки сигналов не получают, корень завершается по handle. Время —
  /// не больше `grace` плюс остаток бюджета 500 мс на чтения вне срока (D4).
  ///
  /// Windows (D6): пока корень жив, `taskkill /T /F`; при отказе —
  /// `Process.kill` корню.
  Future<ProcessTreeTermination> terminate(
    Process root, {
    ProcessTreeSnapshot? snapshot,
    Duration grace = const Duration(seconds: 2),
  }) async {
    if (snapshot != null && snapshot.rootPid != root.pid) {
      throw ArgumentError.value(
        snapshot.rootPid,
        'snapshot',
        'snapshot is taken from another root (${root.pid})',
      );
    }
    final exit = _RootExit(root);
    // Флаг выхода выставляется в микрозадаче: дать ей отработать, иначе уже
    // вышедший корень выглядел бы живым.
    await exit.settle();
    if (_windows) return _terminateOnWindows(root, exit);
    return _PosixTermination(
      tree: this,
      root: root,
      exit: exit,
      snapshot: snapshot,
      grace: grace,
    ).run();
  }

  // --- чтение таблицы ---

  Future<_Table> _read(Duration limit) async {
    final text = await (_readTable ?? _readPs)(limit);
    final table = _Table.parse(text);
    // Без собственного pid цепочки предков не построить, и защита процесса
    // молча не сработала бы (D2, неполное чтение).
    if (!table.has(_ownPid ?? pid)) {
      throw const _TableUnavailable('process table has no own pid');
    }
    return table;
  }

  Future<String> _readPs(Duration limit) async {
    final paths = _psPaths ?? _psSearchPaths;
    final ps = paths.cast<String?>().firstWhere(
      (path) => File(path!).existsSync(),
      orElse: () => null,
    );
    if (ps == null) {
      throw ProcessException('ps', const [], 'ps not found in $paths');
    }
    // `LC_ALL=C`: английские имена месяцев в `lstart`.
    final result = await _runWithLimit(
      ps,
      const ['-A', '-o', 'pid=,ppid=,lstart='],
      limit,
      environment: const {'LC_ALL': 'C'},
    );
    if (result.exitCode != 0) {
      throw ProcessException(ps, const [], 'ps exited with ${result.exitCode}');
    }
    return result.stdout;
  }

  bool _signal(int pid, ProcessSignal signal) =>
      (_killPid ?? Process.killPid)(pid, signal);

  // --- состав дерева ---

  /// Потомки по [table] (D2): обход в ширину с множеством посещённых pid.
  ///
  /// Семена — корень, если он жив, и члены [known], чья пара совпала с таблицей
  /// (D7). Корень в состав не входит; защищённые pid не получают сигнала и
  /// обход через них не идёт.
  List<ProcessIdentity> _collectMembers(
    _Table table, {
    required int rootPid,
    required bool rootAlive,
    required Iterable<ProcessIdentity> known,
  }) {
    final protected = table.protectedPids(_ownPid ?? pid);
    bool isProtected(int pid) => pid <= 1 || protected.contains(pid);
    final visited = {rootPid};
    final members = <ProcessIdentity>[];
    final queue = <int>[if (rootAlive) rootPid];
    for (final member in known) {
      if (table.startOf(member.pid) != member.startTime) continue;
      if (isProtected(member.pid) || !visited.add(member.pid)) continue;
      members.add(member);
      queue.add(member.pid);
    }
    for (var i = 0; i < queue.length; i++) {
      for (final child in table.childrenOf(queue[i])) {
        if (isProtected(child) || !visited.add(child)) continue;
        members.add(ProcessIdentity(child, table.startOf(child)!));
        queue.add(child);
      }
    }
    return members;
  }

  // --- Windows ---

  /// `%SystemRoot%\System32\taskkill.exe` или `null`, если путь недопустим
  /// (D6).
  ///
  /// Почему не поиск по имени: `Process.run('taskkill', …)` идёт через порядок
  /// поиска `CreateProcessW`, где есть текущий каталог процесса и `PATH`;
  /// подложенный в рабочую папку проекта `taskkill.exe` запустился бы с правами
  /// клиента или агента — то же, от чего `ps` защищён абсолютным путём.
  ///
  /// `SystemRoot` принимается, только если это абсолютный путь с буквой диска
  /// без `..`, а файл по полному пути существует.
  ///
  /// Правило `SystemRoot` продублировано в `_taskkillPath` пробы процессов
  /// агента (`codelab_agent_io/lib/src/env/process_probe.dart`): менять обе
  /// копии вместе (решение D9, Q4).
  ///
  /// Открыто: как `dart:io` передаёт абсолютный путь в `CreateProcessW`
  /// (`lpApplicationName` или командная строка, кавычки при пробелах в пути)
  /// без Windows-среды не проверялось; ветку закрепляет тест шва, а форму
  /// вызова нужно проверить на Windows (tasks.md 1.4).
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

  Future<ProcessTreeTermination> _terminateOnWindows(
    Process root,
    _RootExit exit,
  ) async {
    const unsupported = ProcessTreeTermination(
      descendants: 0,
      killed: 0,
      snapshot: ProcessTreeStatus.unsupported,
    );
    // Вышедший корень: `/T` строится от живого корня, делать нечего.
    if (exit.exited) return unsupported;
    var refused = true;
    final path = _taskkillPath();
    if (path != null) {
      try {
        final code = await (_runTaskkill ?? _runTaskkillProcess)(path, [
          '/T',
          '/F',
          '/PID',
          '${root.pid}',
        ], _taskkillLimit);
        await exit.settle();
        // Ненулевой код при вышедшем корне — гонка «процесс не найден», не
        // отказ (D6).
        refused = code != 0 && !exit.exited;
      } on Object {
        refused = true;
      }
    }
    if (!refused) return unsupported;
    // Отказ: корень завершается средствами `dart:io`.
    await exit.settle();
    if (!exit.exited) root.kill();
    return const ProcessTreeTermination(
      descendants: 0,
      killed: 0,
      snapshot: ProcessTreeStatus.failed,
    );
  }

  Future<int> _runTaskkillProcess(
    String executable,
    List<String> arguments,
    Duration limit,
  ) async => (await _runWithLimit(executable, arguments, limit)).exitCode;
}

/// Корень и признак «код выхода получен».
///
/// Почему флаг: после получения кода выхода pid корня может уйти другому
/// процессу, и сигнал по handle больше не безопасен; `dart:io` сам забирает
/// код своего ребёнка (D7).
final class _RootExit {
  _RootExit(Process root) {
    unawaited(root.exitCode.then((_) => exited = true, onError: (_) {}));
  }

  bool exited = false;

  Future<void> settle() => Future<void>.delayed(Duration.zero);
}

/// Отказ чтения таблицы (D5): неполная таблица.
final class _TableUnavailable implements Exception {
  const _TableUnavailable(this.reason);

  final String reason;

  @override
  String toString() => '_TableUnavailable: $reason';
}

/// Таблица процессов `pid → (ppid, время старта)`.
final class _Table {
  _Table._(this._rows) {
    _rows.forEach((pid, row) => (_children[row.ppid] ??= []).add(pid));
  }

  /// Разбор вывода `ps -A -o pid=,ppid=,lstart=` (D2): строка с нечисловым или
  /// отрицательным pid или ppid, нераспознанным временем старта или лишними
  /// полями отбрасывается.
  factory _Table.parse(String text) {
    final rows = <int, _Row>{};
    for (final line in text.split('\n')) {
      final parts = line.trim().split(RegExp(r'\s+'));
      if (parts.length != 7) continue;
      final pid = int.tryParse(parts[0]);
      final ppid = int.tryParse(parts[1]);
      if (pid == null || ppid == null || pid < 0 || ppid < 0) continue;
      final start = parts.sublist(2);
      if (!_validStart(start)) continue;
      rows[pid] = _Row(ppid, start.join(' '));
    }
    return _Table._(rows);
  }

  final Map<int, _Row> _rows;
  final Map<int, List<int>> _children = {};

  bool has(int pid) => _rows.containsKey(pid);

  String? startOf(int pid) => _rows[pid]?.start;

  List<int> childrenOf(int pid) => _children[pid] ?? const [];

  /// Свой pid и его предки по цепочке ppid до init (D2); цепочка с циклом
  /// обрывается.
  Set<int> protectedPids(int own) {
    final out = <int>{own};
    var current = _rows[own]?.ppid;
    while (current != null && current > 1 && out.add(current)) {
      current = _rows[current]?.ppid;
    }
    return out;
  }

  static const _months = [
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

  /// `lstart`: «день недели месяц число чч:мм:сс год»; правило разбора — как у
  /// `parseLstart` пробы процессов агента (`codelab_agent_io`).
  static bool _validStart(List<String> parts) {
    if (!RegExp(r'^[A-Za-z]{3,}$').hasMatch(parts[0])) return false;
    if (!_months.contains(parts[1])) return false;
    if (int.tryParse(parts[2]) == null || int.tryParse(parts[4]) == null) {
      return false;
    }
    final time = parts[3].split(':');
    return time.length == 3 && time.every((p) => int.tryParse(p) != null);
  }
}

final class _Row {
  const _Row(this.ppid, this.start);

  final int ppid;
  final String start;
}

/// Один вызов [ProcessTree.terminate] на POSIX: состояние операции (бюджет
/// чтений, отказ `ps`, счётчики) живёт в этом объекте и не переживает вызов
/// (D7, владение таймерами).
final class _PosixTermination {
  _PosixTermination({
    required this.tree,
    required this.root,
    required this.exit,
    required this.snapshot,
    required this.grace,
  });

  final ProcessTree tree;
  final Process root;
  final _RootExit exit;
  final ProcessTreeSnapshot? snapshot;
  final Duration grace;

  Future<ProcessTreeTermination> run() async {
    final given = snapshot;
    // Переданный `failed`: `ps` не вызывается вовсе (D3).
    if (given != null && given.status == ProcessTreeStatus.failed) {
      return _rootOnly(ProcessTreeStatus.failed);
    }
    final known = given?.status == ProcessTreeStatus.ok
        ? given!.descendants
        : const <ProcessIdentity>[];
    if (given == null && exit.exited) {
      return const ProcessTreeTermination(
        descendants: 0,
        killed: 0,
        snapshot: ProcessTreeStatus.ok,
      );
    }

    // Чтение до `SIGTERM` (D2, шаги 1–2) и повторный снимок делят один бюджет
    // 500 мс (D4): первое чтение расходует его часть.
    final firstRead = Stopwatch()..start();
    final _Table table;
    try {
      table = await tree._read(_psLimit);
    } on Object {
      return _rootOnly(ProcessTreeStatus.failed);
    }
    final spent = firstRead.elapsed;
    await exit.settle();
    // Корень жив, а его строки нет: потерянная строка могла быть звеном
    // дерева (D2, неполное чтение).
    if (!exit.exited && !table.has(root.pid)) {
      return _rootOnly(ProcessTreeStatus.failed);
    }
    final members = tree._collectMembers(
      table,
      rootPid: root.pid,
      rootAlive: !exit.exited,
      known: known,
    );

    // Один проход `SIGTERM` после сбора всего состава (D2, шаг 2).
    final deadline = Stopwatch()..start();
    if (!exit.exited) root.kill(ProcessSignal.sigterm);
    for (final member in members) {
      tree._signal(member.pid, ProcessSignal.sigterm);
    }

    Duration remaining() => grace - deadline.elapsed;

    // Сначала ждём корень до срока (D2, шаг 3).
    if (!exit.exited) {
      await root.exitCode
          .then((_) => true)
          .timeout(
            remaining().isNegative ? Duration.zero : remaining(),
            onTimeout: () => false,
          );
      await exit.settle();
    }

    // Затем опрашиваем потомков, пока они есть, но не дольше срока: если всё
    // дерево вышло раньше, завершаемся сразу. Корень, не вышедший к сроку,
    // опроса не оставляет.
    if (exit.exited) {
      var pending = members;
      while (pending.isNotEmpty && remaining() > Duration.zero) {
        final limit = remaining() < _psLimit ? remaining() : _psLimit;
        try {
          final polled = await tree._read(limit);
          pending = [
            for (final m in pending)
              if (polled.startOf(m.pid) == m.startTime) m,
          ];
        } on TimeoutException {
          // Вызов упёрся в остаток срока: это не отказ утилиты, результат
          // отбрасывается (D4).
          if (limit < _psLimit) break;
          return _done(members.length, 0, ProcessTreeStatus.failed);
        } on Object {
          // Первый отказ: `ps` больше не вызывается, повторного снимка нет
          // (D4, D5).
          return _done(members.length, 0, ProcessTreeStatus.failed);
        }
        if (pending.isEmpty) break;
        final pause = remaining() < _pollInterval ? remaining() : _pollInterval;
        if (pause > Duration.zero) await Future<void>.delayed(pause);
      }
      if (pending.isEmpty) {
        return _done(members.length, 0, ProcessTreeStatus.ok);
      }
    }

    // По сроку: повторный снимок и `SIGKILL` (D2, шаг 4).
    final budget = _psLimit - spent;
    if (budget <= Duration.zero) {
      return _killRoot(members.length, ProcessTreeStatus.failed);
    }
    final _Table again;
    try {
      again = await tree._read(budget);
    } on Object {
      return _killRoot(members.length, ProcessTreeStatus.failed);
    }
    await exit.settle();
    if (!exit.exited && !again.has(root.pid)) {
      return _killRoot(members.length, ProcessTreeStatus.failed);
    }
    final survivors = tree._collectMembers(
      again,
      rootPid: root.pid,
      rootAlive: !exit.exited,
      known: members,
    );
    var killed = 0;
    if (!exit.exited) {
      root.kill(ProcessSignal.sigkill);
      killed++;
    }
    for (final member in survivors) {
      tree._signal(member.pid, ProcessSignal.sigkill);
      killed++;
    }
    return _done(members.length, killed, ProcessTreeStatus.ok);
  }

  ProcessTreeTermination _done(
    int descendants,
    int killed,
    ProcessTreeStatus status,
  ) => ProcessTreeTermination(
    descendants: descendants,
    killed: killed,
    snapshot: status,
  );

  /// Без дерева (D5): `SIGTERM` корню, ожидание до срока, `SIGKILL`, если не
  /// вышел. Потомки сигналов не получают.
  Future<ProcessTreeTermination> _rootOnly(ProcessTreeStatus status) async {
    if (exit.exited) return _done(0, 0, status);
    root.kill(ProcessSignal.sigterm);
    await root.exitCode
        .then((_) => true)
        .timeout(grace, onTimeout: () => false);
    await exit.settle();
    return _killRoot(0, status);
  }

  /// `SIGKILL` только корню, если он не вышел (потомки без сверки не
  /// сигналятся, D5).
  ProcessTreeTermination _killRoot(int descendants, ProcessTreeStatus status) {
    if (exit.exited) return _done(descendants, 0, status);
    root.kill(ProcessSignal.sigkill);
    return _done(descendants, 1, status);
  }
}

/// Запускает [executable] со сроком [limit]: по превышению — `SIGKILL` и
/// [TimeoutException] (D4).
///
/// Почему не `Process.run`: у него нет срока, и зависший `ps` остался бы жить.
/// Каналы убитого процесса не ждутся: потомок мог унаследовать их и держать
/// открытыми.
Future<({int exitCode, String stdout})> _runWithLimit(
  String executable,
  List<String> arguments,
  Duration limit, {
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
    code = await process.exitCode.timeout(limit);
  } on TimeoutException {
    process.kill(ProcessSignal.sigkill);
    // Ошибки чтения каналов убитого процесса не должны стать необработанными.
    unawaited(stdout.then<void>((_) {}, onError: (Object _) {}));
    unawaited(stderr.then<void>((_) {}, onError: (Object _) {}));
    rethrow;
  }
  unawaited(stderr.then<void>((_) {}, onError: (Object _) {}));
  return (exitCode: code, stdout: await stdout);
}
