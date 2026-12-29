@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:codelab_agent_io/codelab_agent_io.dart' show localHostPaths;
import 'package:codelab_embedded/codelab_embedded.dart';
import 'package:codelab_embedded/io.dart';
import 'package:test/test.dart';

/// Запуск процесса хоста для клиента через мост (change
/// `show-embedded-exec-output`, задача 1.7; embedded-agent «Запуск процесса
/// хоста для клиента»; design.md D4, D5; ENV-5, ENV-6).
///
/// Почему: клиент не импортирует `codelab_agent_io` (`AGENTS.md` §5), поэтому
/// правила окружения и остановки дерева доходят до него только через
/// `hostProcessLauncher` моста. Тест повторяет поведение `startHostProcess`
/// (задача 1.1) на уровне моста и проверяет, что `environment` и `hostPaths`
/// открывателя действительно используются.
///
/// Красный до реализации 1.8: `EmbeddedProcessLauncher`, `EmbeddedProcess` и
/// `hostProcessLauncher` ещё нет (компиляция падает на недостающем символе).
///
/// Как использовать: настоящие процессы на Dart VM; `sh`, `cat`, `sleep`
/// недоступны на Windows, тесты там пропускаются.
void main() {
  final skip = Platform.isWindows ? 'sh недоступен на Windows' : null;

  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('embedded_launch_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  /// Тот же тип, что получает composition root: интерфейс основного бареля.
  EmbeddedProcessLauncher launcher() => hostProcessLauncher(
    environment: {...Platform.environment, 'CODELAB_TEST_SECRET_VAR': 'x'},
    hostPaths: localHostPaths,
  );

  Future<EmbeddedProcess> start(
    String command,
    List<String> args, {
    Map<String, String> env = const {},
  }) async {
    final process = await launcher().start(
      command: command,
      args: args,
      env: env,
      cwd: tmp.path,
    );
    addTearDown(process.kill);
    return process;
  }

  test('the host environment is not inherited, the env of the request is '
      'passed (ENV-6)', () async {
    final process = await start(
      'sh',
      ['-c', r'echo ${CODELAB_TEST_SECRET_VAR:-none}; echo $FOO'],
      env: {'FOO': 'bar'},
    );

    final out = await utf8.decodeStream(process.stdout);

    expect(out.trim().split('\n'), ['none', 'bar']);
    expect(await process.exitCode, 0);
  }, skip: skip);

  test('stdin is closed: cat exits', () async {
    final process = await start('cat', const []);

    final exitCode = await process.exitCode.timeout(
      const Duration(seconds: 10),
    );

    expect(exitCode, 0);
  }, skip: skip);

  test(
    'kill() stops the tree, exitCode is the raw negative code (ENV-5)',
    () async {
      final pidFile = File('${tmp.path}/child.pid');
      final process = await start('sh', [
        '-c',
        'sleep 600 & echo \$! > "${pidFile.path}"; wait',
      ]);
      final childPid = await _waitForPid(pidFile);

      await process.kill().timeout(const Duration(seconds: 10));
      final exitCode = await process.exitCode.timeout(
        const Duration(seconds: 10),
      );

      // Сырой код `Process.exitCode`: на POSIX отрицательный — сигнал (D4).
      expect(exitCode, lessThan(0));
      expect(await _diesSoon(childPid), isTrue);
    },
    skip: skip,
  );

  test('command and args run with no extra shell', () async {
    final process = await start('sh', ['-c', r'echo "$0"', 'zero-arg']);

    expect((await utf8.decodeStream(process.stdout)).trim(), 'zero-arg');
    expect(await process.exitCode, 0);
  }, skip: skip);

  test('cwd of the request is the working directory of the process', () async {
    final process = await start('sh', ['-c', 'pwd -P']);

    final out = (await utf8.decodeStream(process.stdout)).trim();

    expect(out, tmp.resolveSymbolicLinksSync());
  }, skip: skip);

  // Задача 3.6, design.md D4 «hostPaths по умолчанию»: без hostPaths берётся
  // localHostPaths, а не стиль, вычисленный клиентом. При чужом стиле
  // абсолютный путь ОС текущей машины непредставим и запуск упал бы.
  test('without hostPaths the launcher uses the OS path style of this '
      'machine', () async {
    final process = await hostProcessLauncher(
      environment: {...Platform.environment},
    ).start(command: 'sh', args: ['-c', 'pwd -P'], cwd: tmp.path);
    addTearDown(process.kill);

    final out = (await utf8.decodeStream(process.stdout)).trim();

    expect(out, tmp.resolveSymbolicLinksSync());
    expect(await process.exitCode, 0);
  }, skip: skip);
}

/// Читает pid из файла, как только он появится (цикл событий, без таймера).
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
    await file.parent.stat();
  }
}

/// Ждёт исчезновения [pid] не дольше срока ENV-5.
Future<bool> _diesSoon(int pid) async {
  final watch = Stopwatch()..start();
  while (Process.runSync('kill', ['-0', '$pid']).exitCode == 0) {
    if (watch.elapsed > const Duration(seconds: 5)) return false;
    await Directory.systemTemp.stat();
  }
  return true;
}
