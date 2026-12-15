// E2E команд встроенного агента через `terminal/*` клиента CLI (change
// `show-embedded-exec-output`, задачи 3.3, 3.4; spec codelab-cli «Команды
// встроенного агента в CLI», acp-terminal-client «Принудительное завершение
// terminal-процесса»; design.md D3, D4, D8, D9).
//
// Тесты идут в любом варианте прогона: встроенный агент — часть самого CLI.
// Сценарий модели подставляет тестовая точка входа `embedded_cli_main.dart`
// (`CliEntry.scriptedEmbedded`) с `CODELAB_E2E_EXEC_THROUGH_CLIENT=1`: рабочий
// бинарь включает тот же флаг в composition root, сценарный открыватель —
// только по этой переменной.
//
// Доказательство пути «через клиента»: сервер агента пишет в лог (с
// `CODELAB_E2E_AGENT_LOG=1`) `acp.session.execution exec=client` (D10); побочный эффект
// команды (файл в проекте) показывает, что она выполнена. Без раннера
// терминалов у клиента сервер выбрал бы `exec=local reason=client_no_terminal`.
//
// Только POSIX: на Windows встроенный агент исполняет команды локально (D13).
@Timeout(Duration(seconds: 120))
library;

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../support/cli_process.dart';

const _model = {
  'provider': 'scripted',
  'modelId': 'scripted-1',
  'contextWindow': 32768,
};

Map<String, Object?> _exec(String id, String command, {bool? background}) => {
  'toolCall': {
    'id': id,
    'name': 'exec',
    'arguments': {'command': command, 'run_in_background': ?background},
  },
};

void main() {
  late Directory tmp;
  late String project;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('codelab_cli_exec_');
    project = '${tmp.path}/project';
    Directory(project).createSync();
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  Map<String, String> env(List<Map<String, Object?>> steps) {
    final script = File('${tmp.path}/script.json')
      ..writeAsStringSync(
        jsonEncode({
          'llm': {'model': _model, 'steps': steps},
        }),
      );
    return {
      'HOME': '${tmp.path}/no-home',
      'CODELAB_HOME': '${tmp.path}/home',
      'LANG': 'en_US.UTF-8',
      'CODELAB_E2E_LLM_SCRIPT': script.path,
      'CODELAB_E2E_PERMISSION_MODE': 'bypass',
      'CODELAB_E2E_EXEC_THROUGH_CLIENT': '1',
      'CODELAB_E2E_AGENT_LOG': '1',
    };
  }

  test('cli/embedded-exec-headless: the command runs through the terminal of '
      'the CLI client, the answer is printed, the exit code is 0', () async {
    final result = await CliProcess.run(
      ['-C', project, '-p', 'run it'],
      environment: env([
        {
          'reply': [
            _exec('exec_1', 'echo SEEO-OUT-MARKER; echo hi > via_terminal.txt'),
          ],
          'stopReason': 'toolUse',
        },
        {
          'expect': {
            'toolResult': {'toolCallId': 'exec_1'},
          },
          'reply': [
            {'text': 'finished'},
          ],
          'stopReason': 'stop',
        },
      ]),
      entry: CliEntry.scriptedEmbedded,
    );

    expect(result.exitCode, 0, reason: '$result');
    expect(result.stdout, contains('finished'), reason: '$result');
    // Вывод команды в CLI не печатается (требование «Вывод терминала вызова»):
    // маркер идёт в stdout самой команды, поэтому его отсутствие в выводе CLI
    // что-то доказывает. Итоговая строка вызова headless идёт в stderr
    // (`HeadlessRunner`: значок, заголовок, команда) — она содержит текст
    // команды, но не её вывод.
    expect(
      result.stdout,
      isNot(contains('SEEO-OUT-MARKER')),
      reason: '$result',
    );
    expect(
      result.stderr,
      contains('echo SEEO-OUT-MARKER'),
      reason: 'итоговая строка вызова: $result',
    );
    expect(
      File('$project/via_terminal.txt').readAsStringSync().trim(),
      'hi',
      reason: '$result',
    );
    expect(result.stderr, contains('acp.session.execution'));
    expect(result.stderr, contains('exec=client'), reason: '$result');
  }, skip: Platform.isWindows ? 'Windows: команды локально (D13)' : false);

  test('cli/embedded-exec-background: a background command stays alive '
      'after the agent started it and its whole tree is gone after the CLI '
      'exits', () async {
    final childPidFile = '$project/child.pid';
    final result = await CliProcess.run(
      ['-C', project, '-p', 'start it'],
      environment: env([
        {
          'reply': [
            // Корень (оболочка) порождает потомка и ждёт его: дерево из двух
            // процессов. Номер `7311` делает команду уникальной в `ps`.
            _exec(
              'bg_1',
              "sleep 7311 & echo \$! > '$childPidFile'; wait",
              background: true,
            ),
          ],
          'stopReason': 'toolUse',
        },
        {
          'expect': {
            'toolResult': {'toolCallId': 'bg_1'},
          },
          // Команда после ответа агента ещё жива: проверка идёт тем же
          // `terminal/*`, а не наблюдением снаружи.
          'reply': [
            // `child.pid` пишется фоновой оболочкой асинхронно: ждём файл
            // ограниченным циклом без пауз, иначе проба гонялась бы с записью.
            _exec(
              'probe_1',
              "i=0; while [ ! -s '$childPidFile' ] && [ \$i -lt 1000000 ]; "
                  'do i=\$((i+1)); done; '
                  "kill -0 \$(cat '$childPidFile') && echo alive > alive.txt",
            ),
          ],
          'stopReason': 'toolUse',
        },
        {
          'expect': {
            'toolResult': {'toolCallId': 'probe_1'},
          },
          'reply': [
            {'text': 'started'},
          ],
          'stopReason': 'stop',
        },
      ]),
      entry: CliEntry.scriptedEmbedded,
    );

    expect(result.exitCode, 0, reason: '$result');
    expect(result.stderr, contains('exec=client'), reason: '$result');
    expect(
      File('$project/alive.txt').existsSync(),
      isTrue,
      reason: 'фоновая команда должна жить после ответа агента: $result',
    );
    final childPid = int.parse(File(childPidFile).readAsStringSync().trim());
    // Страховка: потомок не должен пережить тест, даже если проверка упадёт.
    addTearDown(() => Process.killPid(childPid, ProcessSignal.sigkill));
    // К этому моменту CLI вышел: его выход завершает дерево раннером хоста.
    expect(
      await _diesSoon(childPid),
      isTrue,
      reason: 'потомок $childPid пережил выход CLI',
    );
  }, skip: Platform.isWindows ? 'Windows: команды локально (D13)' : false);
}

/// Ждёт исчезновения [pid] не дольше срока (ENV-5) без `Future.delayed`:
/// между опросами — реальный асинхронный ввод-вывод (`docs/architecture/
/// testing.md`, запрет пауз для синхронизации).
Future<bool> _diesSoon(int pid) async {
  final watch = Stopwatch()..start();
  while (Process.runSync('kill', ['-0', '$pid']).exitCode == 0) {
    if (watch.elapsed > const Duration(seconds: 5)) return false;
    await Directory.systemTemp.stat();
  }
  return true;
}
