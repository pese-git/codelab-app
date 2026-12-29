// Диагностика запуска terminal-процесса без аргументов команды (change
// `show-embedded-exec-output`, задача 2.9; spec `acp-terminal-client`
// «Диагностика запуска terminal-процесса без аргументов команды», D10).
//
// Почему: в `args` оболочки агент передаёт всю команду (`-c 'TOKEN=… ./deploy'`),
// а `env` может нести секреты. Запись диагностики уходит в поток
// `diagnostics`, буфер клиента и журнал, поэтому значения оттуда не
// маскируются, а не попадают вовсе. Порядок событий задают `transport.sent`
// и ответы теста, без `Future.delayed`.

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_acp_testing/codelab_acp_testing.dart';
import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:test/test.dart';

const _session = SessionId('session-1');

void main() {
  test(
    'команда оболочки и env не попадают в диагностику terminal/create',
    () async {
      final transport = FakeAcpTransport();
      final initial = FakeAcpTransport();
      final runner = FakeTerminalProcessRunner();
      final client = AcpClientApplication(
        transport: initial,
        terminalProcessRunner: runner,
      );
      addTearDown(client.dispose);
      await client.connect(transport);
      transport.drainSentMessages();

      final requestSent = transport.sent
          .where((m) => m is JsonRpcRequest && m.method == sessionNewMethod)
          .cast<JsonRpcRequest>()
          .first;
      final created = CreateSession(client)(
        const CreateSessionCommand(cwd: '/workspace'),
      ).run();
      transport.emitInbound(
        JsonRpcMessage.response(
          id: (await requestSent).id,
          result: const NewSessionResponse(sessionId: _session).toJson(),
        ),
      );
      await created;

      final response = transport.sent
          .where((m) => m is JsonRpcResponse)
          .cast<JsonRpcResponse>()
          .first;
      transport.emitInbound(
        JsonRpcMessage.request(
          id: const JsonRpcId.integer(1),
          method: terminalCreateMethod,
          params: const CreateTerminalRequest(
            sessionId: _session,
            command: 'sh',
            args: ['-c', 'TOKEN=abc123 ./deploy'],
            env: [EnvVariable(name: 'API_KEY', value: 'abc123')],
          ).toJson(),
        ),
      );
      expect((await response).error, isNull);

      final entry = client.diagnostics.singleWhere(
        (d) => d.message == 'Started terminal process via terminal/create.',
      );
      expect(entry.source, 'application.terminal');
      expect(entry.context.containsKey('args'), isFalse);
      expect(entry.context.containsKey('env'), isFalse);
      for (final d in client.diagnostics) {
        expect(d.context.toString(), isNot(contains('abc123')));
        expect(d.message, isNot(contains('abc123')));
      }
    },
  );
}
