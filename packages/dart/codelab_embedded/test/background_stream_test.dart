@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_agent_core/testing.dart';
import 'package:codelab_embedded/codelab_embedded.dart';
import 'package:codelab_embedded/testing.dart';
import 'package:test/test.dart';

import 'support/acp_client.dart';

/// Вывод, остановка и закрытие конца фоновой задачи встроенного агента (change
/// `stream-background-job-output`, итерация 1, задача 1.9; embedded-agent
/// «Вывод фоновых задач встроенного агента клиенту»; design.md D3, D13, D14,
/// D16).
///
/// Почему в `codelab_embedded`: проверяется сквозное поведение встроенного
/// агента — настоящий `LocalExecutionEnv` (так собирает сценарный открыватель,
/// как `lib/io.dart`) и настоящие процессы `sh -c …` — поверх пары
/// `InProcessAcpLink`. Код пакета не меняется: `background` реализуют
/// `codelab_agent_acp` и ядро (задачи 1.6, 1.8), тесты закрепляют его сквозное
/// поведение.
///
/// Как устроены тесты: клиент объявляет `terminal` и
/// `_meta.codelab.background`; модель — сценарий `embedded-cli` в режиме
/// `bypass`. Оболочка пишет pid себя и потомка `sleep` в файлы (как
/// `background_job_dispose_test.dart`), живость проверяется `kill -0`.
/// Ожидание — опросом событий с общим сроком, без пауз «на удачу».
void main() {
  late Directory temp;
  late Directory project;
  late RecordingLogger logger;
  EmbeddedAgent? agent;
  TestAcpClient? client;
  final pids = <int>[];

  setUp(() {
    temp = Directory.systemTemp.createTempSync('codelab_bgstream_');
    project = Directory('${temp.path}/project')..createSync();
    logger = RecordingLogger();
  });

  tearDown(() async {
    // Страховка: тест не оставляет `sleep 300`, даже если он красный.
    for (final pid in pids) {
      Process.killPid(pid, ProcessSignal.sigkill);
    }
    pids.clear();
    await client?.close();
    await agent?.dispose();
    agent = client = null;
    temp.deleteSync(recursive: true);
  });

  const outputMethod = '_codelab/background/output';
  const exitMethod = '_codelab/background/exit';

  bool alive(int pid) => Process.runSync('kill', ['-0', '$pid']).exitCode == 0;

  /// Ждёт [condition] опросом, не дольше [timeout].
  Future<void> waitFor(
    bool Function() condition, {
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (!condition()) {
      if (DateTime.now().isAfter(deadline)) {
        fail('условие не наступило за $timeout');
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  List<Map<String, Object?>> notifications(String method) => [
    for (final frame in client!.received)
      if (frame case JsonRpcNotification(
        method: final m,
        :final params,
      ) when m == method)
        params! as Map<String, Object?>,
  ];

  /// Запускает фоновую задачу, печатающую `hello`, и ждёт запись pid.
  Future<({String sessionId, String jobId, int shell, int child})>
  startJob() async {
    final opener = scriptedEmbeddedAgentOpener(
      llm: {
        'steps': [
          {
            'reply': [
              {
                'toolCall': {
                  'id': 'call_bg',
                  'name': 'exec',
                  'arguments': {
                    'command':
                        "sh -c 'echo hello; sleep 300 & echo \$! > c.tmp; "
                        "mv c.tmp child.pid; echo \$\$ > s.tmp; "
                        "mv s.tmp shell.pid; wait'",
                    'run_in_background': true,
                  },
                },
              },
            ],
          },
          {
            'reply': [
              {'text': 'started'},
            ],
          },
        ],
      },
      codelabHome: '${temp.path}/home',
      sessionsDir: '${temp.path}/home/sessions',
      permissionMode: 'bypass',
      logger: logger,
    );
    agent = await opener(cwd: project.path, hostProfile: 'embedded-cli');
    client = TestAcpClient(agent!.clientTransport);
    await client!.start();
    await client!.call('initialize', {
      'protocolVersion': 1,
      'clientCapabilities': {
        'fs': {'readTextFile': true, 'writeTextFile': true},
        'terminal': true,
        '_meta': {
          'codelab': {
            'background': {'version': 1},
          },
        },
      },
    });
    final sessionId = await client!.newSession(project.path);
    expect(await client!.prompt(sessionId, 'start'), 'end_turn');
    final done = client!.lastUpdateOf('call_bg');
    expect(done['status'], 'completed');
    final jobId = RegExp(
      r'job_[0-9a-z]{8}',
    ).firstMatch(jsonEncode(done['content']))!.group(0)!;
    await waitFor(
      () =>
          File('${project.path}/shell.pid').existsSync() &&
          File('${project.path}/child.pid').existsSync(),
    );
    int read(String name) {
      final pid = int.parse(
        File('${project.path}/$name').readAsStringSync().trim(),
      );
      pids.add(pid);
      return pid;
    }

    return (
      sessionId: sessionId,
      jobId: jobId,
      shell: read('shell.pid'),
      child: read('child.pid'),
    );
  }

  group('вывод фоновой задачи встроенного агента', () {
    test(
      'локальный процесс, запись job kind local, метка в финальном '
      'tool_call_update и output со строкой; ни одного terminal/* и fs/*',
      () async {
        final job = await startJob();

        await waitFor(() => notifications(outputMethod).isNotEmpty);

        final meta = client!.lastUpdateOf('call_bg')['_meta'];
        expect(meta, isA<Map>());
        expect(((meta! as Map)['codelab']! as Map)['background'], {
          'jobId': job.jobId,
          'kind': 'local',
        });
        final output = notifications(outputMethod).first;
        expect(output['offset'], 0);
        expect(output['jobId'], job.jobId);
        expect(output['toolCallId'], 'call_bg');
        expect(output['text'], contains('hello'));
        // Встроенный агент не пользуется `fs/*` и `terminal/*` клиента (D3).
        expect(
          client!.agentRequests.where(
            (m) => m.startsWith('terminal/') || m.startsWith('fs/'),
          ),
          isEmpty,
        );
        // Итоговая запись пишется при остановке, но запись `running` — сразу
        // и несёт kind local (agent-sessions «Записи job фоновых команд»).
        final journals = Directory('${temp.path}/home/sessions')
            .listSync(recursive: true)
            .whereType<File>()
            .where((f) => f.path.endsWith('.jsonl'));
        final jobLines = [
          for (final file in journals)
            for (final line in file.readAsLinesSync())
              if (line.contains('"type":"job"') ||
                  line.contains('"type": "job"'))
                jsonDecode(line) as Map<String, Object?>,
        ];
        expect(jobLines, isNotEmpty);
        expect(jobLines.first['kind'], 'local');
      },
      skip: Platform.isWindows ? 'POSIX processes only' : false,
    );
  });

  group('остановка из клиента встроенного агента', () {
    test('процесс и потомок не живы, ответ {state: killed}, затем exit с '
        'killedBy: user', () async {
      final job = await startJob();
      await waitFor(() => notifications(outputMethod).isNotEmpty);
      expect(alive(job.shell), isTrue);
      expect(alive(job.child), isTrue);

      final answer = await client!.call('_codelab/background/kill', {
        'sessionId': job.sessionId,
        'jobId': job.jobId,
      });

      expect(answer, {'state': 'killed'});
      expect(alive(job.shell), isFalse);
      expect(alive(job.child), isFalse);
      await waitFor(() => notifications(exitMethod).isNotEmpty);
      final exits = notifications(exitMethod);
      expect(exits, hasLength(1));
      expect(exits.single['state'], 'killed');
      expect(exits.single['killedBy'], 'user');
      expect(exits.single['jobId'], job.jobId);
    }, skip: Platform.isWindows ? 'POSIX processes only' : false);
  });

  group('закрытие клиентского конца', () {
    test('задача остановлена, после закрытия конца ни одного '
        '_codelab/background/*, ошибок отправки в лог не попало', () async {
      final job = await startJob();
      await waitFor(() => notifications(outputMethod).isNotEmpty);
      final before =
          notifications(outputMethod).length + notifications(exitMethod).length;

      await agent!.clientTransport.close();
      await agent!.closed;

      expect(alive(job.shell), isFalse);
      expect(alive(job.child), isFalse);
      final after =
          notifications(outputMethod).length + notifications(exitMethod).length;
      expect(after, before, reason: 'после закрытия конца кадров нет');
      expect(
        logger.records.where((r) => r.level == LogLevel.error),
        isEmpty,
        reason: 'ошибок отправки в лог не попало',
      );
    }, skip: Platform.isWindows ? 'POSIX processes only' : false);
  });
}
