import 'package:codelab_acp_protocol/codelab_acp_protocol.dart' hide SessionId;
import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:test/test.dart';

import 'support/client_channel.dart';

/// Процесс фоновой задачи с потоком `terminalEvents` на уровне env клиента
/// (change `stream-background-job-output`, задача 2.10e; agent-acp-server
/// «Неуспех terminal/create», «snapshot процесса с потоком»; design.md D4
/// «Снятие с реестра при неуспехе», D6 «`snapshot()` потокового процесса»).
///
/// Почему отдельный файл: оба сценария наблюдают то, чего нет на проводе, —
/// реестр потоков соединения (`ClientChannel.requests.streams`) и `snapshot()`
/// порта `BackgroundProcess`, которого `JobManager` при потоке не вызывает.
///
/// Как устроены тесты: `ClientChannel` (агентский конец без сервера) с
/// клиентом, согласовавшим `terminalEvents`; env — `AcpClientBackgroundEnv`.
/// Красные тесты падают по отсутствию поведения, а не по компиляции.
void main() {
  late ClientChannel ch;

  setUp(() async {
    ch = await ClientChannel.open(
      capabilities: const ClientCapabilities(
        fs: FileSystemCapabilities(readTextFile: true, writeTextFile: true),
        terminal: true,
        meta: {
          'codelab': {
            'terminalEvents': {'version': 1},
          },
        },
      ),
    );
  });

  /// `stream` из `_meta.codelab.terminalEvents` последнего `terminal/create`.
  String createdStream() {
    final meta = ch.client.paramsOf('terminal/create')['_meta']! as Map;
    return ((meta['codelab']! as Map)['terminalEvents']! as Map)['stream']!
        as String;
  }

  Future<Result<BackgroundProcess, ExecError>> spawn() =>
      ch.backgroundEnv().spawn(
        'sleep 600',
        BackgroundExecOptions(cwd: '/work', outputByteLimit: 65536),
      );

  test('snapshot(): ответ terminal/output неверной формы — Err, а не '
      'исключение', () async {
    ch.client.handlers['terminal/create'] = (_) => {'terminalId': 'term_1'};
    ch.client.handlers['terminal/output'] = (_) => {'output': 'no flag'};
    final process = switch (await spawn()) {
      Ok(:final value) => value,
      Err(:final error) => fail('spawn failed: $error'),
    };

    expect(
      await process.snapshot(),
      isA<Err<TerminalSnapshot, ExecError>>().having(
        (r) => r.error.message,
        'message',
        startsWith('malformed terminal/output response: '),
      ),
    );
  });

  group('неуспех terminal/create снимает поток с реестра', () {
    test('ошибка JSON-RPC: spawnFailed, реестр пуст, уведомление с выданным '
        'stream — unknown_stream', () async {
      ch.client.handlers['terminal/create'] = (_) =>
          throw const ClientFailure(-32603, 'no terminals');

      final result = await spawn();

      expect(result, isA<Err<BackgroundProcess, ExecError>>());
      expect(
        (result as Err<BackgroundProcess, ExecError>).error.code,
        ExecErrorCode.spawnFailed,
      );
      expect(ch.requests.streams.length, 0);
      ch.requests.streams.deliver({
        'sessionId': 'sess_1',
        'terminalId': 'term_1',
        'stream': createdStream(),
        'offset': 0,
        'text': 'late\n',
      }, isExit: false);
      expect(ch.logger.eventsOf('acp.terminal.event_dropped').single.fields, {
        'reason': 'unknown_stream',
      });
    });

    test('ответ без terminalId (неверная форма): spawnFailed, реестр пуст, '
        'исключение decodeResult не уходит наружу', () async {
      ch.client.handlers['terminal/create'] = (_) => <String, Object?>{};

      final result = await spawn();

      expect(result, isA<Err<BackgroundProcess, ExecError>>());
      expect(
        (result as Err<BackgroundProcess, ExecError>).error.code,
        ExecErrorCode.spawnFailed,
      );
      expect(ch.requests.streams.length, 0);
    });
  });

  test('лишнее поле в ответе terminal/create не теряет терминал: процесс '
      'запущен, поток привязан', () async {
    ch.client.handlers['terminal/create'] = (_) => {
      'terminalId': 'term_1',
      'pid': 42,
    };

    final result = await spawn();

    expect(
      result,
      isA<Ok<BackgroundProcess, ExecError>>().having(
        (r) => r.value.terminalId,
        'terminalId',
        'term_1',
      ),
    );
    expect(ch.requests.streams.length, 1);
  });

  group('snapshot() процесса с потоком', () {
    test('идёт обычным terminal/output по terminalId и возвращает его '
        'результат, а не ошибку', () async {
      ch.client.handlers['terminal/create'] = (_) => {'terminalId': 'term_1'};
      ch.client.handlers['terminal/output'] = (_) => {
        'output': 'tail\n',
        'truncated': false,
      };
      final process = switch (await spawn()) {
        Ok(:final value) => value,
        Err(:final error) => fail('spawn failed: $error'),
      };
      expect(process.outputSource, BackgroundOutputSource.stream);

      final snapshot = await process.snapshot();

      expect(ch.client.methods, contains('terminal/output'));
      expect(ch.client.paramsOf('terminal/output')['terminalId'], 'term_1');
      expect(snapshot, isA<Ok<TerminalSnapshot, ExecError>>());
      expect(
        (snapshot as Ok<TerminalSnapshot, ExecError>).value.output,
        'tail\n',
      );
    });
  });
}
