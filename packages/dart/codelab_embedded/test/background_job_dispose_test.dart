@TestOn('vm')
library;

import 'dart:io';

import 'package:codelab_agent_core/testing.dart';
import 'package:codelab_embedded/codelab_embedded.dart';
import 'package:codelab_embedded/testing.dart';
import 'package:test/test.dart';

import 'support/acp_client.dart';

/// Фоновая задача и остановка встроенного агента (embedded-agent «dispose при
/// работающей задаче»; design.md change `add-background-jobs`, D5, задача
/// 1.27): настоящий процесс `sh -c 'sleep 300'` над `LocalExecutionEnv`
/// (так собирает сценарный открыватель, как `lib/io.dart`) не переживает ни
/// `dispose()`, ни закрытие клиентского конца (Reconnect клиента).
///
/// Живость — `kill -0`. Оболочка пишет свой pid и pid потомка `sleep` в файлы,
/// чтобы проверить и процесс задачи, и его потомка. Синхронизация — событиями
/// (ожидание файла pid не нужно: `exec` возвращает управление после запуска, а
/// pid пишется до него синхронно командой `sh`).
void main() {
  late Directory temp;
  late Directory project;
  EmbeddedAgent? agent;
  TestAcpClient? client;
  final pids = <int>[];

  setUp(() {
    temp = Directory.systemTemp.createTempSync('codelab_bgjob_');
    project = Directory('${temp.path}/project')..createSync();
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

  bool alive(int pid) => Process.runSync('kill', ['-0', '$pid']).exitCode == 0;

  /// Запускает фоновую задачу и возвращает pid оболочки и её потомка.
  Future<({int shell, int child})> startJob() async {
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
                        "sh -c 'sleep 300 & echo \$! > c.tmp; "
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
      permissionMode: 'bypass',
      logger: RecordingLogger(),
    );
    agent = await opener(cwd: project.path, hostProfile: 'embedded-cli');
    client = TestAcpClient(agent!.clientTransport);
    await client!.start();
    await client!.initialize();
    final sessionId = await client!.newSession(project.path);
    // `exec` в фоне возвращается до записи pid: ждём файл событием ФС.
    final ready = project
        .watch(events: FileSystemEvent.move | FileSystemEvent.create)
        .firstWhere((_) => File('${project.path}/shell.pid').existsSync());
    expect(await client!.prompt(sessionId, 'start'), 'end_turn');
    expect(client!.lastUpdateOf('call_bg')['status'], 'completed');
    await ready.timeout(const Duration(seconds: 10));
    int read(String name) {
      final file = File('${project.path}/$name');
      expect(file.existsSync(), isTrue, reason: name);
      final pid = int.parse(file.readAsStringSync().trim());
      pids.add(pid);
      return pid;
    }

    final started = (shell: read('shell.pid'), child: read('child.pid'));
    expect(alive(started.shell), isTrue);
    expect(alive(started.child), isTrue);
    return started;
  }

  test(
    'dispose() stops the background job process and its descendants',
    () async {
      final job = await startJob();

      await agent!.dispose();

      expect(alive(job.shell), isFalse);
      expect(alive(job.child), isFalse);
    },
    skip: Platform.isWindows ? 'POSIX processes only' : false,
  );

  test(
    'closing the client end stops the background job like Reconnect does',
    () async {
      final job = await startJob();

      await agent!.clientTransport.close();
      await agent!.closed;

      expect(alive(job.shell), isFalse);
      expect(alive(job.child), isFalse);
    },
    skip: Platform.isWindows ? 'POSIX processes only' : false,
  );
}
