// Одновременные ответы клиента доходят до stdio-агента (agent-transports
// «Очередь записи клиентского stdio-транспорта»). Настоящий процесс: занятость
// stdin на фейке не воспроизводится. POSIX-only: агент написан на `sh`.
@TestOn('vm && !windows')
library;

import 'dart:io';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_acp_transports/codelab_acp_transports.dart';
import 'package:codelab_acp_transports/io.dart';
import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:test/test.dart';

void main() {
  test('пять чтений одним куском, затем решение и отмена в одном такте: '
      'агент получает всё по порядку', () async {
    final tmp = Directory.systemTemp.createTempSync('stdio_sends_test_');
    final received = File('${tmp.path}/received');
    final transport = StdioAcpTransport(
      StdioAcpTransportConfig(
        command: 'sh',
        args: ['-c', _agent, 'agent', received.path],
      ),
    );
    final client = AcpClientApplication(
      // Заглушка: `connect` на уже привязанном транспорте закрыл бы его.
      transport: InProcessAcpLink().client,
      textFileReader: _InstantReader(),
    );
    addTearDown(() async {
      await client.dispose();
      tmp.deleteSync(recursive: true);
    });

    /// Ждёт [count] строк, полученных агентом после `session/prompt`.
    Future<List<String>> lines(int count) async {
      final clock = Stopwatch()..start();
      while (clock.elapsed < const Duration(seconds: 5)) {
        if (received.existsSync()) {
          final all = received.readAsLinesSync();
          if (all.length >= count) return all;
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      fail('Агент получил меньше $count сообщений');
    }

    await client.connect(transport);
    final session = await client.createSession(
      const CreateSessionCommand(cwd: '/workspace'),
    );
    client
        .sendPrompt(
          SendPromptCommand(
            sessionId: session.id,
            prompt: const [ContentBlock.text(text: 'go')],
          ),
        )
        .ignore();

    final reads = await lines(5);
    expect(reads, everyElement(contains('"content":"text"')));
    expect([
      for (final line in reads) RegExp(r'"id":(\d+)').firstMatch(line)![1],
    ], unorderedEquals(['100', '101', '102', '103', '104']));

    final decision = client.respondToPermission(
      RespondToPermissionCommand.selected(
        sessionId: session.id,
        approvalId: const ApprovalRequestId('permission-1-n-7'),
        optionId: const PermissionOptionId('allow-once'),
      ),
    );
    final cancelled = client.cancelTurn(
      CancelTurnCommand(sessionId: session.id),
    );
    expect((await decision).status, ApprovalStatus.selected);
    expect((await cancelled).status, PromptTurnStatus.cancelling);
    final all = await lines(7);
    expect(all, hasLength(7));
    expect(all[5], contains('"outcome":"selected"'));
    expect(all[6], contains('"method":"session/cancel"'));
  });
}

final class _InstantReader implements TextFileReader {
  @override
  Future<String> readText({
    required String path,
    int? line,
    int? limit,
  }) async => 'text';
}

/// Агент: на `session/prompt` одним куском шлёт пять чтений и вопрос, а всё
/// полученное после этого пишет в файл `$1`.
const _agent = r'''
while read -r line; do
  id=$(printf '%s' "$line" | sed -n 's/.*"id":\([^,}]*\).*/\1/p')
  case "$line" in
    *'"method":"initialize"'*)
      echo '{"jsonrpc":"2.0","id":'$id',"result":{"protocolVersion":1,"agentCapabilities":{}}}' ;;
    *'"method":"session/new"'*)
      echo '{"jsonrpc":"2.0","id":'$id',"result":{"sessionId":"s1"}}' ;;
    *'"method":"session/prompt"'*)
      out=''
      for i in 100 101 102 103 104; do
        out="$out"'{"jsonrpc":"2.0","id":'$i',"method":"fs/read_text_file","params":{"sessionId":"s1","path":"/workspace/f"}}
'
      done
      printf '%s' "$out"'{"jsonrpc":"2.0","id":7,"method":"session/request_permission","params":{"sessionId":"s1","toolCall":{"toolCallId":"c1","title":"Run"},"options":[{"optionId":"allow-once","name":"Allow","kind":"allow_once"}]}}
' ;;
    *) printf '%s\n' "$line" >> "$1" ;;
  esac
done
''';
