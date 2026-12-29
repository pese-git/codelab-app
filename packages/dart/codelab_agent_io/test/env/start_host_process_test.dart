import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:codelab_agent_io/codelab_agent_io.dart';
import 'package:codelab_process/codelab_process.dart';
import 'package:test/test.dart';

/// Запуск процесса хоста по форме `terminal/create` (change
/// `show-embedded-exec-output`, задача 1.1; embedded-agent «Запуск процесса
/// хоста для клиента»: «Окружение приложения не наследуется», «Остановка
/// дерева»; design.md D4; ENV-5, ENV-6).
///
/// Почему: встроенный агент отдаёт клиенту запуск `terminal/create`, но
/// процесс обязан получить окружение по правилам `LocalExecutionEnv` (минимум
/// плюс явный `env`, без наследования секретов процесса агента) и
/// останавливаться деревом. Это проверка настоящих процессов, а не фейков.
///
/// Красный до реализации: `startHostProcess` и `HostProcess` в
/// `codelab_agent_io` ещё нет (компиляция падает на недостающем символе).
///
/// Как использовать: настоящие процессы на Dart VM; `sh`, `cat`, `sleep` и
/// `ps` недоступны на Windows, тесты там пропускаются.
void main() {
  final skip = Platform.isWindows ? 'sh и ps недоступны на Windows' : null;

  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('host_process_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  /// Окружение «процесса агента» для теста: настоящее плюс переменная вне
  /// минимального набора, которая не должна дойти до команды.
  Map<String, String> hostEnvironment() => {
    ...Platform.environment,
    'CODELAB_TEST_SECRET_VAR': 'x',
  };

  Future<String> readAll(Stream<List<int>> stream) => utf8.decodeStream(stream);

  Future<HostProcess> start(
    String command,
    List<String> args, {
    Map<String, String> env = const {},
  }) async {
    final process = await startHostProcess(
      command: command,
      args: args,
      env: env,
      cwd: tmp.path,
      hostPaths: localHostPaths,
      environment: hostEnvironment(),
    );
    addTearDown(process.kill);
    return process;
  }

  test('a variable of the host process outside the minimal set does not '
      'reach the child, the env of the request does', () async {
    final process = await start(
      'sh',
      ['-c', r'echo ${CODELAB_TEST_SECRET_VAR:-none}; echo $FOO'],
      env: {'FOO': 'bar'},
    );

    final out = await readAll(process.stdout);
    final exitCode = await process.exitCode;

    expect(out.trim().split('\n'), ['none', 'bar']);
    expect(exitCode, 0);
  }, skip: skip);

  test('stdin is closed: cat reads EOF and exits', () async {
    final process = await start('cat', const []);

    final exitCode = await process.exitCode.timeout(
      const Duration(seconds: 10),
    );

    expect(exitCode, 0);
  }, skip: skip);

  test('kill() stops the whole tree within the ENV-5 deadline, exit reports '
      'the raw negative code', () async {
    final pidFile = File('${tmp.path}/child.pid');
    // Дочерний `sleep 600` в фоне оболочки: его pid пишется в файл, сама
    // оболочка ждёт — дерево из двух процессов.
    final process = await start('sh', [
      '-c',
      'sleep 600 & echo \$! > "${pidFile.path}"; wait',
    ]);
    // Синхронизация по появлению pid дочернего процесса, не по таймеру.
    final childPid = await _waitForPid(pidFile);
    expect(_alive(childPid), isTrue);

    await process.kill().timeout(const Duration(seconds: 10));
    final exitCode = await process.exitCode.timeout(
      const Duration(seconds: 10),
    );

    // Сырой код `Process.exitCode` (design.md D4, «Форма выхода»): на POSIX
    // отрицательный — номер сигнала (-15 или -9); перевода в имя сигнала нет.
    expect(exitCode, lessThan(0), reason: 'завершён сигналом, не кодом');
    expect(
      await _diesSoon(childPid),
      isTrue,
      reason: 'потомок остановлен с деревом',
    );
  }, skip: skip);

  test(
    'ps висит: kill() останавливает корень и укладывается в ~2,5 с '
    '(предел 500 мс на чтение таблицы, затем SIGTERM и 2 с срока; '
    'show-embedded-exec-output D14, add-client-process-tree-termination D9)',
    () async {
      final process = await startHostProcess(
        command: 'sh',
        args: const ['-c', 'trap "" TERM; exec sleep 30'],
        cwd: tmp.path,
        hostPaths: localHostPaths,
        environment: hostEnvironment(),
        // Чтение таблицы не возвращается: по контракту шва оно бросает
        // TimeoutException по `limit`.
        processTree: ProcessTree.withSeams(
          readTable: (limit) => Completer<String>().future.timeout(limit),
        ),
      );
      final pid = process.pid;
      addTearDown(() => Process.killPid(pid, ProcessSignal.sigkill));
      process.stdout.listen((_) {});
      process.stderr.listen((_) {});
      final watch = Stopwatch()..start();

      await process.kill();

      expect(watch.elapsed, lessThan(const Duration(milliseconds: 3500)));
      expect(await _diesSoon(pid), isTrue);
    },
    skip: skip,
  );

  test('a relative cwd is refused with ProcessException and no process is '
      'started', () async {
    final marker = File('${tmp.path}/started');

    await expectLater(
      startHostProcess(
        command: 'sh',
        args: ['-c', 'touch "${marker.path}"'],
        cwd: 'relative/dir',
        hostPaths: localHostPaths,
        environment: hostEnvironment(),
      ),
      throwsA(isA<ProcessException>()),
    );

    expect(marker.existsSync(), isFalse, reason: 'процесс не создан');
  }, skip: skip);

  test('command and args run with no extra shell: args [-c, '
      r'echo "$0"] print the first positional argument', () async {
    final process = await start('sh', ['-c', r'echo "$0"', 'zero-arg']);

    final out = await readAll(process.stdout);

    expect(out.trim(), 'zero-arg');
    expect(await process.exitCode, 0);
  }, skip: skip);
}

/// Читает pid из файла, как только он появится: опрос через цикл событий,
/// без таймера (файл пишет дочерняя оболочка сразу после запуска).
Future<int> _waitForPid(File file) async {
  // Явный срок: без него потерянный pid-файл завис бы до таймаута раннера.
  final watch = Stopwatch()..start();
  while (true) {
    if (watch.elapsed > const Duration(seconds: 10)) {
      throw TimeoutException('pid file did not appear', watch.elapsed);
    }
    if (file.existsSync()) {
      final text = file.readAsStringSync().trim();
      if (text.isNotEmpty) return int.parse(text);
    }
    await Future<void>.value();
    // Отдаёт управление циклу событий ввода-вывода между проверками.
    await file.parent.stat();
  }
}

/// Жив ли процесс с [pid]: `kill -0` без сигнала.
bool _alive(int pid) => Process.runSync('kill', ['-0', '$pid']).exitCode == 0;

/// Ждёт исчезновения [pid] не дольше срока ENV-5 (SIGTERM, затем SIGKILL):
/// осиротевший потомок исчезает, когда init заберёт его статус, это может
/// случиться на несколько циклов позже самого `kill()`.
Future<bool> _diesSoon(int pid) async {
  final watch = Stopwatch()..start();
  while (_alive(pid)) {
    if (watch.elapsed > const Duration(seconds: 5)) return false;
    await Directory.systemTemp.stat();
  }
  return true;
}
