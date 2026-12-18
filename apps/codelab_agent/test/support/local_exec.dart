import 'dart:convert';
import 'dart:io';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_acp_transports/codelab_acp_transports.dart';
import 'package:codelab_acp_transports/io.dart';
import 'package:test/test.dart';

import 'agent_process.dart';
import 'skills_rig.dart';

const permission = 'session/request_permission';
const testToken = 'local-exec-test-token-0123456789abcdef';

/// LocalExecutionEnv использует cmd.exe на Windows и /bin/sh на POSIX.
final readMarkerCommand = Platform.isWindows ? 'type a.txt' : 'cat a.txt';

Map<String, Object?> choose(JsonRpcRequest request, String kind) {
  final options = (request.params! as Map)['options']! as List;
  final option = options.cast<Map>().singleWhere((o) => o['kind'] == kind);
  return {
    'outcome': {'outcome': 'selected', 'optionId': option['optionId']},
  };
}

/// Отдельный каталог проекта позволяет проверить отказ для родительской папки.
Future<Directory> workspace() async {
  final temp = await Directory.systemTemp.createTemp('local_exec_');
  addTearDown(() => temp.delete(recursive: true));
  return Directory('${temp.resolveSymbolicLinksSync()}/project')..createSync();
}

/// Бинарь запускается за пределами корня. Все инструменты должны работать
/// именно в папке сессии, независимо от текущего каталога процесса.
Future<AgentProcess> startLocal(
  Directory root,
  List<Map<String, Object?>> calls, {
  bool ws = true,
  String mode = 'bypass',
  String? config,
}) async {
  final script = File('${root.parent.path}/script.json')
    ..writeAsStringSync(
      jsonEncode({
        'llm': {
          'steps': [...calls, textJson('done')],
        },
      }),
    );
  final agent = await AgentProcess.start(
    [
      'serve',
      if (ws) ...['--ws', '--port', '0'] else '--stdio',
      '--local-exec',
      '--workspace-root',
      root.path,
      '--llm-script',
      script.path,
      '--permission-mode',
      mode,
      if (config != null) ...['--config', config],
    ],
    workingDirectory: root.parent.path,
    environment: {
      'CODELAB_HOME': '${root.parent.path}/home',
      if (ws) 'CODELAB_AGENT_TOKEN': testToken,
    },
  );
  addTearDown(agent.kill9);
  return agent;
}

Future<WebSocketAcpTransport> connectLocal(AgentProcess agent) async {
  await Future.any([
    agent.stderrContains('serve.ws.listening'),
    agent.exitCode.then<void>(
      (code) => throw StateError('exit $code: ${agent.stderrText}'),
    ),
  ]);
  final port = RegExp(
    r'serve\.ws\.listening .*port: (\d+)',
  ).firstMatch(agent.stderrText)!.group(1);
  final transport = WebSocketAcpTransport(
    WebSocketAcpTransportConfig(
      uri: Uri.parse('ws://127.0.0.1:$port/acp'),
      token: testToken,
    ),
  );
  await transport.start();
  addTearDown(transport.close);
  return transport;
}

/// Записываем PID оболочки и потомка до ожидания, чтобы отличить остановку
/// всей группы от закрытия только родительского процесса.
const longCommand =
    r'echo $$ > parent.pid; sleep 60 & echo $! > child.pid; wait';

Future<bool> alive(int pid) async =>
    (await Process.run('ps', ['-p', '$pid'])).exitCode == 0;

Future<int> runningPid(File file) async {
  final timer = Stopwatch()..start();
  while (timer.elapsed < const Duration(seconds: 5)) {
    final pid = file.existsSync()
        ? int.tryParse(file.readAsStringSync().trim())
        : null;
    if (pid != null && pid > 1) {
      addTearDown(() async {
        if (await alive(pid)) Process.killPid(pid, ProcessSignal.sigkill);
      });
      expect(await alive(pid), isTrue);
      return pid;
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  fail('no pid in ${file.path}');
}

Future<void> expectGone(
  List<int> pids,
  Stopwatch elapsed, {
  int seconds = 5,
}) async {
  for (final pid in pids) {
    while (await alive(pid)) {
      expect(
        elapsed.elapsed,
        lessThan(Duration(seconds: seconds)),
        reason: 'pid $pid still running',
      );
      await Future<void>.delayed(const Duration(milliseconds: 40));
    }
    expect(elapsed.elapsed, lessThanOrEqualTo(Duration(seconds: seconds)));
  }
}
