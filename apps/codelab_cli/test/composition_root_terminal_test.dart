// Composition root CLI: команды встроенного агента через `terminal/*` клиента
// (change `show-embedded-exec-output`, задачи 3.1, 3.4; design.md D3, D4, D8,
// D9; spec codelab-cli «Команды встроенного агента в CLI», acp-terminal-client
// «Раннер хоста встроенного агента завершает дерево»).
//
// Что проверяется на настоящем `buildCliRuntime`:
// * открыватель вызывается с `execThroughClient: true` — сервер агента пишет
//   `acp.session.execution exec=client`;
// * раннер встроенного профиля запускает процесс по правилам моста: окружение
//   берётся из `environment`, переданного composition root, а не из процесса
//   (ENV-6, один источник с открывателем);
// * `terminal/kill` останавливает дерево: потомок `sleep 600` не переживает
//   корень, а `terminal/wait_for_exit` отдаёт `exitCode: null` и сигнал.
//
// Синхронизация — по изменению буфера вывода и выходу процесса, без
// `Future.delayed`. Только POSIX: на Windows команды встроенного агента
// исполняются локально (D13), а запуск через оболочку `/bin/sh` недоступен.

import 'dart:async';
import 'dart:io';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_acp_testing/codelab_acp_testing.dart';
import 'package:codelab_cli/codelab_cli.dart';
import 'package:codelab_cli/src/composition_root.dart';
import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:test/test.dart';

const _posixOnly = 'исполнение через оболочку /bin/sh — только POSIX (D13)';

void main() {
  late Directory tmp;
  late String home;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('codelab_cli_terminal_');
    home = '${tmp.path}/home';
    Directory(home).createSync();
    File('$home/config.yaml').writeAsStringSync('''
providers:
  p:
    kind: openai-compatible
    base_url: http://127.0.0.1:1/v1
    models:
      m: {}
agent:
  default_model: p/m
''');
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  Map<String, String> environment({String? homeVar}) => {
    'CODELAB_HOME': home,
    'PATH': Platform.environment['PATH'] ?? '',
    'HOME': ?homeVar,
  };

  test('the real opener is called with execThroughClient: the server logs '
      'exec=client for a new session', () async {
    final stderr = StringBuffer();
    final runtime = buildCliRuntime(
      environment: environment(),
      stderr: stderr,
      verbose: true,
    );
    addTearDown(runtime.dispose);
    await runtime.workspace.connect(
      embeddedCliProfile,
      projectDirectory: tmp.path,
    );

    await runtime.workspace.newSession(cwd: tmp.path);

    expect(stderr.toString(), contains('acp.session.execution'));
    expect(stderr.toString(), contains('exec=client'));
  }, skip: Platform.isWindows ? _posixOnly : false);

  test('the runner of the embedded profile takes the environment of the '
      'composition root, not of the CLI process (ENV-6, one source with the '
      'opener)', () async {
    final runtime = buildCliRuntime(
      environment: environment(homeVar: '/marker/home'),
      stderr: StringBuffer(),
      verbose: false,
    );
    addTearDown(runtime.dispose);
    final runner = runtime.terminalRunners.terminalRunnerFor(
      embeddedCliProfile,
    )!;

    final handle = await runner.start(
      command: '/bin/sh',
      args: const ['-c', r'echo "$HOME"'],
      env: const {},
      cwd: tmp.path,
    );
    await handle.waitForExit();

    expect(handle.output.trim(), '/marker/home');
  }, skip: Platform.isWindows ? _posixOnly : false);

  test('terminal/kill stops the whole tree: the child sleep is gone and '
      'wait_for_exit reports no exit code and a signal', () async {
    final runtime = buildCliRuntime(
      environment: environment(),
      stderr: StringBuffer(),
      verbose: false,
    );
    addTearDown(runtime.dispose);
    final spy = _SpyRunner(
      runtime.terminalRunners.terminalRunnerFor(embeddedCliProfile)!,
    );
    final transport = FakeAcpTransport();
    final client = AcpClientApplication(
      transport: FakeAcpTransport(),
      logger: CliLogger.silent(),
    );
    addTearDown(client.dispose);
    await client.connect(transport, terminal: ConnectionTerminalRunner(spy));
    transport.drainSentMessages();
    final sessionId = await _newSession(client, transport, tmp.path);
    transport.drainSentMessages();
    final rpc = _Rpc(transport);

    final created = await rpc.call(
      terminalCreateMethod,
      CreateTerminalRequest(
        sessionId: sessionId,
        command: '/bin/sh',
        // Оболочка порождает потомка и ждёт его: корень и потомок — дерево.
        args: const ['-c', r'sleep 600 & echo $!; wait'],
        cwd: tmp.path,
      ).toJson(),
    );
    expect(created.error, isNull);
    final terminalId = CreateTerminalResponse.fromJson(
      created.result,
    ).terminalId;
    // Первая строка вывода — pid потомка; ждём её по изменению буфера.
    final handle = spy.handle!;
    while (!handle.output.contains('\n')) {
      await handle.changes.first;
    }
    final childPid = int.parse(handle.output.trim());

    final killed = await rpc.call(
      terminalKillMethod,
      KillTerminalCommandRequest(
        sessionId: sessionId,
        terminalId: terminalId,
      ).toJson(),
    );
    final exited = await rpc.call(
      terminalWaitForExitMethod,
      WaitForTerminalExitRequest(
        sessionId: sessionId,
        terminalId: terminalId,
      ).toJson(),
    );

    expect(killed.error, isNull);
    final status = WaitForTerminalExitResponse.fromJson(exited.result);
    expect(status.exitCode, isNull);
    expect(status.signal, anyOf('SIGTERM', 'SIGKILL'));
    // `kill -0` проверяет существование процесса: потомок не пережил корень.
    addTearDown(() => Process.killPid(childPid, ProcessSignal.sigkill));
    expect(
      await _diesSoon(childPid),
      isTrue,
      reason: 'потомок $childPid ещё жив',
    );
  }, skip: Platform.isWindows ? _posixOnly : false);

  test('the client runner of the CLI gets the CLI logger: with --verbose the '
      'tree stop is in stderr without pid, command and cwd (D8)', () async {
    final stderr = StringBuffer();
    final runtime = buildCliRuntime(
      environment: environment(),
      stderr: stderr,
      verbose: true,
    );
    addTearDown(runtime.dispose);
    final transport = FakeAcpTransport();
    // Раннер без `terminal:` — тот, что composition root передал приложению.
    await runtime.application.connect(transport);
    transport.drainSentMessages();
    final sessionId = await _newSession(
      runtime.application,
      transport,
      tmp.path,
    );
    transport.drainSentMessages();
    final rpc = _Rpc(transport);

    final created = await rpc.call(
      terminalCreateMethod,
      CreateTerminalRequest(
        sessionId: sessionId,
        command: '/bin/sh',
        // Без `exec`: `sh -c 'sleep 600'` заменил бы корень на `sleep`, потомков
        // не было бы, и событие остановки дерева не пишется (нет сигналов).
        args: const ['-c', 'sleep 600 & wait'],
        cwd: tmp.path,
      ).toJson(),
    );
    final terminalId = CreateTerminalResponse.fromJson(
      created.result,
    ).terminalId;
    await rpc.call(
      terminalKillMethod,
      KillTerminalCommandRequest(
        sessionId: sessionId,
        terminalId: terminalId,
      ).toJson(),
    );
    await rpc.call(
      terminalWaitForExitMethod,
      WaitForTerminalExitRequest(
        sessionId: sessionId,
        terminalId: terminalId,
      ).toJson(),
    );

    // Само приложение логирует `command` и `cwd` в других событиях; проверяем
    // только строку события остановки дерева.
    final line = stderr
        .toString()
        .split('\n')
        .singleWhere((l) => l.contains('terminal_process_tree_terminated'));
    expect(line, isNot(contains('sleep')));
    expect(line, isNot(contains(tmp.path)));
    expect(line, isNot(contains('/bin/sh')));
  }, skip: Platform.isWindows ? _posixOnly : false);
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

/// Раннер-шпион: запоминает последний запущенный процесс, чтобы тест ждал
/// его вывод по `changes`, а не паузой.
final class _SpyRunner implements TerminalProcessRunner {
  _SpyRunner(this._inner);

  final TerminalProcessRunner _inner;
  TerminalProcessHandle? handle;

  @override
  Future<TerminalProcessHandle> start({
    required String command,
    required List<String> args,
    required Map<String, String> env,
    required String cwd,
    int? outputByteLimit,
  }) async => handle = await _inner.start(
    command: command,
    args: args,
    env: env,
    cwd: cwd,
    outputByteLimit: outputByteLimit,
  );
}

/// Входящие запросы агента → клиенту с ожиданием ответа по `id`.
final class _Rpc {
  _Rpc(this._transport);

  final FakeAcpTransport _transport;
  var _next = 100;

  Future<JsonRpcResponse> call(String method, Object? params) {
    final id = JsonRpcId.integer(_next++);
    final response = _transport.sent
        .where((m) => m is JsonRpcResponse && m.id == id)
        .cast<JsonRpcResponse>()
        .first;
    _transport.emitInbound(
      JsonRpcMessage.request(id: id, method: method, params: params),
    );
    return response;
  }
}

Future<SessionId> _newSession(
  AcpClientApplication client,
  FakeAcpTransport transport,
  String cwd,
) async {
  const sessionId = SessionId('session-1');
  final requestSent = transport.sent
      .where((m) => m is JsonRpcRequest && m.method == sessionNewMethod)
      .cast<JsonRpcRequest>()
      .first;
  final future = CreateSession(client)(CreateSessionCommand(cwd: cwd)).run();
  final request = await requestSent;
  transport.emitInbound(
    JsonRpcMessage.response(
      id: request.id,
      result: const NewSessionResponse(sessionId: sessionId).toJson(),
    ),
  );
  await future;
  return sessionId;
}
