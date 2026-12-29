// E2E headless: коды выхода, политика одобрений и продолжение сессии
// (tasks 4.12; H-01, H-02; spec cli-headless «Коды выхода headless»,
// «Политика одобрений headless», «Источники промпта headless»; codelab-cli
// «Сигналы CLI»). Собранный CLI против агента `CODELAB_E2E_AGENT`
// (testing-quality «PTY-e2e терминального клиента»).

import 'dart:io';

import 'package:codelab_acp_testing/codelab_acp_testing.dart'
    show CodelabCompatibleStdioAgentMode;
import 'package:test/test.dart';

import '../support/cli_process.dart';
import 'support/e2e_agent.dart';

typedef _Mode = CodelabCompatibleStdioAgentMode;

void main() {
  late Directory tmp;
  late Map<String, String> environment;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('codelab_cli_e2e_');
    environment = {'CODELAB_HOME': '${tmp.path}/home'};
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  late E2eCliLaunch launch;

  Future<CliResult> run(_Mode mode, List<String> args, {String? stdin}) async {
    launch = await E2eCliAgent.current.launch(tmp, mode: mode);
    return CliProcess.run(
      [...args, '-a', launch.agent, '-C', tmp.path],
      environment: {...environment, ...launch.environment},
      stdin: stdin,
    );
  }

  /// CLI с ходом, который агент не завершит сам; сигнал — после старта
  /// агента и отправки промпта.
  Future<CliProcess> hangingTurn() async {
    final launch = await E2eCliAgent.current.launch(
      tmp,
      mode: _Mode.hangsUntilCancel,
    );
    final process = await CliProcess.start(
      ['-p', 'hello', '-a', launch.agent, '-C', tmp.path, '-v'],
      environment: {...environment, ...launch.environment},
    );
    // Строка `-v` клиента — общая для всех агентов: соединение готово.
    await process.waitFor('to=ClientConnectionReady');
    // Промпт уходит сразу после `session/new`; пауза с запасом на старт VM.
    await Future<void>.delayed(const Duration(seconds: 1));
    return process;
  }

  group('cli/headless-exit-codes', () {
    test('a provider error is 1 with the reason in stderr', () async {
      final result = await run(_Mode.promptError, ['-p', 'hi']);

      expect(result.exitCode, 1, reason: '$result');
      expect(result.stdout, isEmpty);
      expect(result.stderr, contains('Provider is unavailable'));
    });

    test('end_turn without an answer is 1', () async {
      final result = await run(_Mode.emptyResponse, ['-p', 'hi']);

      expect(result.exitCode, 1, reason: '$result');
      expect(result.stdout, isEmpty);
    });

    test('--timeout cancels the turn and is 130', () async {
      final result = await run(_Mode.hangsUntilCancel, [
        '-p',
        'hi',
        '--timeout',
        '1s',
      ]);

      expect(result.exitCode, 130, reason: '$result');
      expect(result.stderr, contains('timeout'));
    });

    test('SIGTERM during the turn is 143', () async {
      final process = await hangingTurn();

      process.kill(ProcessSignal.sigterm);

      expect((await process.result()).exitCode, 143);
    });

    test('SIGINT during the turn is 130', () async {
      final process = await hangingTurn();

      process.kill(ProcessSignal.sigint);

      expect((await process.result()).exitCode, 130);
    });

    test('a prompt from stdin and from -f works like -p', () async {
      final piped = await run(_Mode.normal, [], stdin: 'hello');
      File('${tmp.path}/task.md').writeAsStringSync('hello');
      final fromFile = await run(_Mode.normal, ['-f', '${tmp.path}/task.md']);

      for (final result in [piped, fromFile]) {
        expect(result.exitCode, 0, reason: '$result');
        expect(result.stdout, '${launch.answer}\n');
      }
    });

    test('an empty prompt is 64 and starts no agent', () async {
      final result = await run(_Mode.normal, ['-p', '  ']);

      expect(result.exitCode, 64, reason: '$result');
      expect(result.stderr, contains('No prompt.'));
    }, tags: scriptedOnly);
  });

  test('cli/headless-permission-denied: without --approve the request is '
      'rejected once and the decision is in stderr', () async {
    final result = await run(_Mode.withPermissionRequest, ['-p', 'go']);

    expect(result.exitCode, 0, reason: '$result');
    expect(result.stdout, '${launch.rejectedAnswer}\n');
    expect(
      result.stderr,
      contains('permission "${launch.permissionTitle}": reject_once (policy)'),
    );
  });

  group('cli/headless-bypass-flag', () {
    test('--approve allow-all allows a request once and warns', () async {
      final result = await run(_Mode.withPermissionRequest, [
        '-p',
        'go',
        '--approve',
        'allow-all',
      ]);

      expect(result.exitCode, 0, reason: '$result');
      expect(result.stdout, '${launch.allowedAnswer}\n');
      expect(result.stderr, contains('allow-all'));
    });

    // PERM-11: даже в bypass изменение конфигурации требует решения человека.
    test('--approve allow-all rejects an agent configuration write', () async {
      final result = await run(_Mode.withAgentConfigWrite, [
        '-p',
        'update config',
        '--approve',
        'allow-all',
      ]);

      expect(result.exitCode, 0, reason: '$result');
      expect(
        result.stderr,
        contains(
          'permission "${launch.agentConfigTitle}": reject_once (critical)',
        ),
      );
      expect(File('${tmp.path}/.codelab/config.yaml').existsSync(), isFalse);
      expect(result.stdout, '${launch.rejectedAnswer}\n');
    });

    test('--approve allow-all rejects a critical request', () async {
      final result = await run(_Mode.withCriticalPermission, [
        '-p',
        'clean up',
        '--approve',
        'allow-all',
      ]);

      expect(result.exitCode, 0, reason: '$result');
      expect(result.stdout, '${launch.rejectedAnswer}\n');
      expect(
        result.stderr,
        contains(
          'permission "${launch.criticalTitle}": reject_once (critical)',
        ),
      );
    });
  });

  test('cli/resume-last-session: -c continues the session of the '
      'folder', () async {
    final first = await run(_Mode.withSessionList, ['-p', 'first']);
    expect(first.exitCode, 0, reason: '$first');
    expect(first.stdout, '${launch.sessionAnswer('first')}\n');

    final second = await run(_Mode.withSessionList, ['-c', '-p', 'second']);

    expect(second.exitCode, 0, reason: '$second');
    // Реплей первого хода в stdout не попадает.
    expect(second.stdout, '${launch.sessionAnswer('second')}\n');
    // Вторая сессия не создана: `-c` продолжил первую.
    expect(launch.savedSessions(), 1);
  });
}
