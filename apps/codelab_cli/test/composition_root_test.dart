// Composition root CLI (spec codelab-cli «Встроенный агент в CLI», «Выход»,
// «Отладка секретов»; design.md change `add-embedded-agent-mode`, D6;
// AGENTS.md §9, §12).

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart' show SessionId;
import 'package:codelab_acp_transports/codelab_acp_transports.dart'
    show AcpTransport;
import 'package:codelab_cli/src/composition_root.dart';
import 'package:codelab_cli/codelab_cli.dart';
import 'package:codelab_client_core/codelab_client_core.dart';
import 'package:codelab_embedded/codelab_embedded.dart' as embedded;
import 'package:codelab_embedded/testing.dart';
import 'package:test/test.dart';

import 'support/fake_cli_io.dart';

const _script = {
  'model': {
    'provider': 'scripted',
    'modelId': 'scripted-1',
    'contextWindow': 32768,
  },
  'steps': <Object?>[],
};

/// Агент, чей `dispose` не возвращается, пока тест не отпустит его: повисший
/// агент не должен держать выход CLI вечно.
final class _HangingDispose implements embedded.EmbeddedAgent {
  // Статус MCP в этом тесте не нужен: фейк сессий не открывает.
  @override
  embedded.McpStatusPort? mcpStatus(String sessionId) => null;

  _HangingDispose(this._inner);

  final embedded.EmbeddedAgent _inner;
  final release = Completer<void>();

  @override
  AcpTransport get clientTransport => _inner.clientTransport;

  @override
  Future<void> get closed => _inner.closed;

  @override
  bool get secretsInConfig => _inner.secretsInConfig;

  @override
  Future<void> dispose() => release.future;

  Future<void> disposeInner() => _inner.dispose();
}

void main() {
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('codelab_root_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  test('dispose of the runtime does not wait forever for a hanging embedded '
      'agent: it logs embedded.close_timeout and finishes', () async {
    final scripted = scriptedEmbeddedAgentOpener(
      llm: _script,
      codelabHome: '${tmp.path}/home',
      logger: const CliEmbeddedLogger.silent(),
    );
    _HangingDispose? hanging;
    final stderr = StringBuffer();
    final runtime = buildCliRuntime(
      environment: {'CODELAB_HOME': '${tmp.path}/home'},
      stderr: stderr,
      verbose: true,
      embeddedCloseTimeout: const Duration(milliseconds: 50),
      embeddedOpener: ({required cwd, required hostProfile}) async => hanging =
          _HangingDispose(await scripted(cwd: cwd, hostProfile: hostProfile)),
    );
    await runtime.workspace.connect(
      embeddedCliProfile,
      projectDirectory: tmp.path,
    );

    await runtime.dispose().timeout(const Duration(seconds: 20));

    expect(stderr.toString(), contains('embedded.close_timeout'));
    hanging!.release.complete();
    await hanging!.disposeInner();
  });

  // Организация сессий (change `add-session-management-actions`, D19,
  // задача 1.8): CLI интерфейса закрепления не показывает, но хранилище
  // подключено, чтобы ядро клиента владело состоянием. Идентичность записей —
  // `ConnectionProfile.id`.
  test('sessionOrganization reaches the workspace: a pinned session of the '
      'profile identity is listed from its snapshot', () async {
    final store = InMemorySessionOrganizationStore();
    await store.put(
      SessionOrganizationEntry(
        identity: embeddedCliProfile.id,
        sessionId: const SessionId('pinned-1'),
        pinned: true,
        snapshot: SessionRowSnapshot(title: 'Pinned', cwd: tmp.path),
      ),
    );
    final runtime = buildCliRuntime(
      environment: {'CODELAB_HOME': '${tmp.path}/home'},
      stderr: StringBuffer(),
      verbose: false,
      sessionOrganization: store,
      embeddedOpener: scriptedEmbeddedAgentOpener(
        llm: _script,
        codelabHome: '${tmp.path}/home',
        logger: const CliEmbeddedLogger.silent(),
      ),
    );
    addTearDown(runtime.dispose);

    await runtime.workspace.connect(
      embeddedCliProfile,
      projectDirectory: tmp.path,
    );

    final row = runtime.workspace.current.sessions.singleWhere(
      (session) => session.id.value == 'pinned-1',
    );
    expect(row.isPinned, isTrue);
    expect(row.title, 'Pinned');
  });

  test('a hanging embedded agent is announced by one stderr line even '
      'without --verbose (spec «Выход»)', () async {
    final scripted = scriptedEmbeddedAgentOpener(
      llm: _script,
      codelabHome: '${tmp.path}/home',
      logger: const CliEmbeddedLogger.silent(),
    );
    _HangingDispose? hanging;
    final stderr = StringBuffer();
    final runtime = buildCliRuntime(
      environment: {'CODELAB_HOME': '${tmp.path}/home'},
      stderr: stderr,
      verbose: false,
      embeddedCloseTimeout: const Duration(seconds: 1),
      embeddedOpener: ({required cwd, required hostProfile}) async => hanging =
          _HangingDispose(await scripted(cwd: cwd, hostProfile: hostProfile)),
    );
    await runtime.workspace.connect(
      embeddedCliProfile,
      projectDirectory: tmp.path,
    );

    await runtime.dispose().timeout(const Duration(seconds: 20));

    expect(
      stderr.toString(),
      'codelab: the embedded agent did not stop in 1 s\n',
    );
    hanging!.release.complete();
    await hanging!.disposeInner();
  });

  test('--debug-secrets without --verbose reaches the real opener as a '
      'secret-lookups-only logger: the lookup is on stderr, other agent '
      'events are not', () async {
    // Настоящий открыватель с конфигом, где провайдер просит ключ: запрос
    // уходит на закрытый порт, сети нет.
    Directory('${tmp.path}/home').createSync();
    File('${tmp.path}/home/config.yaml').writeAsStringSync('''
providers:
  p:
    kind: openai-compatible
    base_url: http://127.0.0.1:1/v1
    api_key_secret: codelab/p
    models:
      m: {}
agent:
  default_model: p/m
''');
    const value = 'sk-unit-secret-value';
    final io = FakeCliIo();
    final run = runCodelab(
      [
        '-a',
        'embedded',
        '--debug-secrets',
        '-p',
        'hi',
        '--timeout',
        '5s',
        '-C',
        tmp.path,
      ],
      environment: {
        'CODELAB_HOME': '${tmp.path}/home',
        'CODELAB_SECRET_CODELAB_P': value,
      },
      io: io,
    );
    // Ход упадёт на недоступном провайдере; нужен лишь след поиска ключа.
    await run.timeout(const Duration(seconds: 90));

    final text = io.stderrText;
    expect(text, contains('secrets.lookup'));
    expect(text, contains('name=codelab/p'));
    expect(text, isNot(contains(value)));
    expect(text, isNot(contains('host.plan')));
  });

  test('CODELAB_DEBUG_SECRETS=1 works like --debug-secrets', () async {
    Directory('${tmp.path}/home').createSync();
    File('${tmp.path}/home/config.yaml').writeAsStringSync('''
providers:
  p:
    kind: openai-compatible
    base_url: http://127.0.0.1:1/v1
    api_key_secret: codelab/p
    models:
      m: {}
agent:
  default_model: p/m
''');
    final io = FakeCliIo();

    await runCodelab(
      ['-a', 'embedded', '-p', 'hi', '--timeout', '5s', '-C', tmp.path],
      environment: {
        'CODELAB_HOME': '${tmp.path}/home',
        'CODELAB_SECRET_CODELAB_P': 'sk-unit-secret-value',
        'CODELAB_DEBUG_SECRETS': '1',
      },
      io: io,
    ).timeout(const Duration(seconds: 90));

    expect(io.stderrText, contains('secrets.lookup'));
    expect(io.stderrText, isNot(contains('sk-unit-secret-value')));
  });

  group('--debug-llm-errors (design.md change log-provider-error-body, D11)', () {
    // Настоящий открыватель: запись `llm.provider_error.body_enabled` пишется
    // при открытии агента, до хода, поэтому сеть не нужна.
    void writeConfig() {
      Directory('${tmp.path}/home').createSync();
      File('${tmp.path}/home/config.yaml').writeAsStringSync('''
providers:
  p:
    kind: openai-compatible
    base_url: http://127.0.0.1:1/v1
    api_key_secret: codelab/p
    models:
      m: {}
agent:
  default_model: p/m
''');
    }

    Future<FakeCliIo> run(
      List<String> flags, {
      Map<String, String> extraEnv = const {},
    }) async {
      writeConfig();
      final io = FakeCliIo();
      await runCodelab(
        [
          '-a',
          'embedded',
          ...flags,
          '-p',
          'hi',
          '--timeout',
          '5s',
          '-C',
          tmp.path,
        ],
        environment: {
          'CODELAB_HOME': '${tmp.path}/home',
          'CODELAB_SECRET_CODELAB_P': 'sk-unit-secret-value',
          ...extraEnv,
        },
        io: io,
      ).timeout(const Duration(seconds: 90));
      return io;
    }

    test('the flag without --verbose reaches the opener: only '
        'llm.provider_error* events are on stderr, stdout has none', () async {
      final io = await run(['--debug-llm-errors']);

      expect(io.stderrText, contains('llm.provider_error.body_enabled'));
      expect(io.stderrText, isNot(contains('host.plan')));
      expect(io.stderrText, isNot(contains('secrets.lookup')));
      expect(io.stdoutText, isNot(contains('llm.provider_error')));
    });

    test('without the flag the agent log stays silent', () async {
      final io = await run(const []);

      expect(io.stderrText, isNot(contains('llm.provider_error')));
      expect(io.stdoutText, isNot(contains('llm.provider_error')));
    });

    test('CODELAB_DEBUG_LLM_ERRORS=1 works like the flag', () async {
      final io = await run(
        const [],
        extraEnv: {'CODELAB_DEBUG_LLM_ERRORS': '1'},
      );

      expect(io.stderrText, contains('llm.provider_error.body_enabled'));
      expect(io.stderrText, isNot(contains('host.plan')));
    });

    test('with --debug-secrets the lookups join the allowed events', () async {
      final io = await run(['--debug-llm-errors', '--debug-secrets']);

      expect(io.stderrText, contains('llm.provider_error.body_enabled'));
      expect(io.stderrText, contains('secrets.lookup'));
      expect(io.stderrText, isNot(contains('host.plan')));
    });

    // Сквозной сценарий spec codelab-cli «Флаг без --verbose»: локальный
    // HTTP-сервер отвечает 400 в форме OpenRouter; `package:http` в
    // зависимостях CLI нет, поэтому шов `httpClient` не нужен.
    Future<({FakeCliIo io, int code})> runAgainst400(List<String> flags) async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      const raw =
          r'{"error":{"message":"Invalid value: REASON-TEXT",'
          r'"param":"MARKER-IN-PARAM Bearer sk-body-secret-0123456789abcdef"}}';
      server.listen((request) async {
        await request.drain<void>();
        request.response
          ..statusCode = 400
          ..headers.contentType = ContentType.json
          ..write(
            jsonEncode({
              'error': {
                'message': 'Provider returned error',
                'code': 400,
                'metadata': {'provider_name': 'Google', 'raw': raw},
              },
            }),
          );
        await request.response.close();
      });
      Directory('${tmp.path}/home').createSync();
      File('${tmp.path}/home/config.yaml').writeAsStringSync('''
providers:
  p:
    kind: openai-compatible
    base_url: http://127.0.0.1:${server.port}/v1
    api_key_secret: codelab/p
    models:
      m: {}
agent:
  default_model: p/m
''');
      final io = FakeCliIo();
      final code = await runCodelab(
        [
          '-a',
          'embedded',
          ...flags,
          '-p',
          'hi',
          '--timeout',
          '30s',
          '-C',
          tmp.path,
        ],
        environment: {
          'CODELAB_HOME': '${tmp.path}/home',
          'CODELAB_SECRET_CODELAB_P': 'sk-unit-secret-value',
        },
        io: io,
      ).timeout(const Duration(seconds: 90));
      return (io: io, code: code);
    }

    test('end to end: a 400 with the flag logs the three records, the marker '
        'only in the body record, secrets masked; the turn error has the '
        'reason without the marker', () async {
      final (:io, :code) = await runAgainst400(['--debug-llm-errors']);

      final lines = io.stderrText.split('\n');
      final body = lines.where((l) => l.contains('llm.provider_error.body '));
      expect(io.stderrText, contains('llm.provider_error.body_enabled'));
      expect(
        lines.where((l) => l.contains('] llm.provider_error ')),
        hasLength(1),
      );
      expect(body, hasLength(1));
      expect(body.single, contains('MARKER-IN-PARAM'));
      expect(body.single, isNot(contains('sk-body-secret-0123456789abcdef')));
      expect(lines.where((l) => l.contains('MARKER-IN-PARAM')), hasLength(1));
      expect(io.stderrText, isNot(contains('sk-unit-secret-value')));
      expect(io.stderrText, contains('REASON-TEXT'));
      expect(io.stderrText, isNot(contains('host.plan')));
      expect(io.stdoutText, isNot(contains('MARKER-IN-PARAM')));
      expect(code, isNot(0));
    });

    test('end to end without the flag: the marker is nowhere, the reason is '
        'still in the turn error', () async {
      final (:io, :code) = await runAgainst400(const []);

      expect(io.stderrText, isNot(contains('MARKER-IN-PARAM')));
      expect(io.stdoutText, isNot(contains('MARKER-IN-PARAM')));
      expect(io.stderrText, isNot(contains('llm.provider_error')));
      expect(io.stderrText, contains('REASON-TEXT'));
      expect(code, isNot(0));
    });
  });

  test('the workspace connects to the embedded profile', () async {
    final runtime = buildCliRuntime(
      environment: {'CODELAB_HOME': '${tmp.path}/home'},
      stderr: StringBuffer(),
      verbose: false,
      embeddedOpener: scriptedEmbeddedAgentOpener(
        llm: _script,
        codelabHome: '${tmp.path}/home',
        logger: const CliEmbeddedLogger.silent(),
      ),
    );
    addTearDown(runtime.dispose);

    await runtime.workspace.connect(
      embeddedCliProfile,
      projectDirectory: tmp.path,
    );

    expect(runtime.workspace.current.connection, isA<Connected>());
  });
}
