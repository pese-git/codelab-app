// D5 add-client-remote-workspace. Сервер принимает заведомо несуществующую
// на клиенте папку. Настоящий агент с корнями — в connect_profiles_test.
@Timeout(Duration(seconds: 120))
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:test/test.dart';

import '../support/cli_process.dart';
import 'support/pty_process.dart';

typedef _Json = Map<String, Object?>;

void main() async {
  final skip = await PtyProcess.unavailableReason();
  late Directory temp;
  late String cwd;
  late String address;
  late Map<String, String> env;
  late List<_Json> requests;
  late File profiles;
  late File recent;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('cli_remote_process_');
    final home = await Directory('${temp.path}/home').create();
    profiles = File('${home.path}/profiles.json');
    recent = File('${home.path}/recent_projects.json');
    cwd = '${temp.path}/only at agent';
    final random = Random.secure();
    final token = base64Url.encode(
      List.generate(32, (_) => random.nextInt(256)),
    );
    env = {'CODELAB_HOME': home.path, 'CODELAB_AGENT_TOKEN': token};
    requests = [];
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    address = 'ws://127.0.0.1:${server.port}/acp';
    addTearDown(() async {
      await server.close(force: true);
      await temp.delete(recursive: true);
    });
    server.listen((request) async {
      if (request.headers.value(HttpHeaders.authorizationHeader) !=
          'Bearer $token') {
        request.response.statusCode = HttpStatus.unauthorized;
        await request.response.close();
        return;
      }
      final socket = await WebSocketTransformer.upgrade(request);
      addTearDown(socket.close);
      void send(_Json message) =>
          socket.add(jsonEncode({'jsonrpc': '2.0', ...message}));
      await for (final frame in socket) {
        final message = jsonDecode(frame as String) as _Json;
        if (!message.containsKey('id')) continue;
        requests.add(message);
        final params = message['params']! as _Json;
        final id = message['id'];
        void reply(_Json result) => send({'id': id, 'result': result});
        switch (message['method']) {
          case 'initialize':
            reply({
              'protocolVersion': 1,
              'agentCapabilities': {
                'loadSession': true,
                'sessionCapabilities': {'list': {}},
              },
              'authMethods': <Object?>[],
            });
          case 'session/list':
            final first = params['cursor'] == null;
            reply({
              'sessions': [
                if (first)
                  {'sessionId': 'foreign', 'cwd': '/elsewhere'}
                else
                  {'sessionId': 'saved', 'cwd': '$cwd/'},
              ],
              if (first) 'nextCursor': 'next',
            });
          case 'session/new':
            reply({'sessionId': 'fresh'});
          case 'session/load':
            reply({});
          case 'session/prompt':
            send({
              'method': 'session/update',
              'params': {
                'sessionId': params['sessionId'],
                'update': {
                  'sessionUpdate': 'agent_message_chunk',
                  'content': {'type': 'text', 'text': 'remote answer'},
                },
              },
            });
            reply({'stopReason': 'end_turn'});
          default:
            send({
              'id': id,
              'error': {'code': -32601, 'message': 'unknown method'},
            });
        }
      }
    });
  });

  Iterable<_Json> paramsOf(String method) => requests
      .where((message) => message['method'] == method)
      .map((message) => message['params']! as _Json);

  void verifyRemote() {
    final caps = paramsOf('initialize').single['clientCapabilities']! as _Json;
    expect(caps['terminal'], isNot(true));
    final fs = caps['fs'] as _Json?;
    expect(fs?['readTextFile'], isNot(true));
    expect(fs?['writeTextFile'], isNot(true));
    expect(paramsOf('session/list'), isNotEmpty);
    for (final params in paramsOf('session/list')) {
      expect(params['cwd'], cwd);
    }
    expect(Directory(cwd).existsSync(), isFalse);
    expect(recent.existsSync(), isFalse);
  }

  test('remote WebSocket sends the agent path and reads local -f', () async {
    await File('${temp.path}/prompt').writeAsString('local prompt');
    final result = await CliProcess.run(
      ['-a', address, '--remote-cwd', cwd, '-f', 'prompt'],
      environment: env,
      workingDirectory: temp.path,
      entry: CliEntry.production,
    );
    expect(result.exitCode, 0);
    expect(result.stdout, 'remote answer\n');
    verifyRemote();
    expect(paramsOf('session/new').single['cwd'], cwd);
    expect(paramsOf('session/prompt').single['prompt'], [
      {'type': 'text', 'text': 'local prompt'},
    ]);
    expect(profiles.existsSync(), isFalse);
  });

  test(
    'temporary remote override pages before resume and preserves the profile',
    () async {
      final added = await CliProcess.run(
        ['profiles', 'add', 'dev', address],
        environment: env,
        entry: CliEntry.production,
      );
      expect(added.exitCode, 0);
      final before = await profiles.readAsString();
      final result = await CliProcess.run(
        ['-a', 'dev', '--remote-cwd', cwd, '--resume', 'saved', '-p', 'hi'],
        environment: env,
        entry: CliEntry.production,
      );
      expect(result.exitCode, 0);
      expect(result.stdout, 'remote answer\n');
      verifyRemote();
      expect(
        paramsOf('session/load').single,
        containsPair('sessionId', 'saved'),
      );
      expect(paramsOf('session/load').single['cwd'], cwd);
      expect(await profiles.readAsString(), before);
    },
  );

  for (final tui in [false, true]) {
    test(
      'saved remote stdio --continue in ${tui ? "TUI" : "REPL"} leaves recents alone',
      () async {
        final relay = '$appDirectory/test/e2e/support/remote_stdio.dart';
        final added = await CliProcess.run(
          [
            'profiles',
            'add',
            'build',
            'stdio:"${dartExecutable()}" "$relay" ${Uri.parse(address).port}',
            '--remote-cwd',
            cwd,
          ],
          environment: env,
          entry: CliEntry.production,
        );
        expect(added.exitCode, 0);
        final process = await PtyProcess.start(dartExecutable(), [
          await CliProcess.kernelOf(CliEntry.production),
          '-a',
          'build',
          '--continue',
          if (tui) ...['--ui', 'tui'],
        ], environment: env);
        await process.waitFor(tui ? '\x1b[?1049h' : '> ');
        if (!tui) {
          process.write('hello remote\r');
          await process.waitFor('remote answer');
        }
        process.write('\x04');
        expect(await process.exitCode, 0);
        verifyRemote();
        expect(paramsOf('session/load').single['sessionId'], 'saved');
        expect(paramsOf('session/load').single['cwd'], cwd);
        if (!tui) {
          final history = await File(
            '${env['CODELAB_HOME']}/cli_history',
          ).readAsString();
          expect(history, contains('hello remote'));
          expect(history, isNot(contains(cwd)));
        }
      },
      skip: skip,
    );
  }
}
