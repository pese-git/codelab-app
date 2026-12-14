// Красный тест (tasks 3.10 change `show-terminal-output-in-tool-call`):
// проекция вывода терминала на фикстуре `acp/tool-exec-background-terminal`.
// Spec acp-client-kit «Завершённый и освобождённый терминал»,
// agent-workbench-ui «Фоновая команда после завершения вызова», design.md D10.
//
// `conformance:client` живёт в `codelab_client_acp`, который не зависит от
// kit, поэтому проекция проверяется здесь на том же драйвере
// `runClientFixture` (как `usage_fixture_test.dart`). Отдельный файл, а не
// `terminal_output_view_test.dart`: тест коммитится независимо от 3.1.
//
// Красный до 3.2: нет `ToolCallView.terminals` (ошибка компиляции).

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_acp_testing/codelab_acp_testing.dart';
import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:codelab_client_core/codelab_client_core.dart';
import 'package:test/test.dart';

const _fixtureId = 'acp/tool-exec-background-terminal';

/// Прогоняет фикстуру с рабочим пространством kit поверх клиента фикстуры и
/// возвращает вид сессии после сценария и id терминала из снимка ядра клиента
/// (его назначает клиент по `terminal/create`, в фикстуре он не зафиксирован).
Future<({SessionView view, String terminalId})> _play() async {
  final fixture = loadFixtureCorpus().singleWhere((f) => f.id == _fixtureId);
  late ClientFixtureUser user;
  late ClientWorkspace workspace;
  final result = await runClientFixture<AcpClientApplication>(fixture, (env) {
    user = ClientFixtureUser(env);
    workspace = ClientWorkspace(
      backend: AcpClientBackend(user.app),
      resolvers: const [],
    );
    return user.app;
  }, onBeforeExpect: (step) => user.act(step));
  addTearDown(() async {
    await workspace.dispose();
    await user.app.dispose();
  });
  expect(result.skipped, isFalse, reason: result.skipReason);
  return (
    view: workspace.session(const SessionId(standardFixtureSessionId))!.current,
    terminalId: user.app.sessions.single.terminals.keys.single.value,
  );
}

void main() {
  test('call_1 shows one available terminal with the text and the exit '
      'signal of the killed job', () async {
    final (:view, :terminalId) = await _play();

    final calls = view.transcript.whereType<ToolCallItem>().where(
      (item) => item.toolCallId == const ToolCallId('call_1'),
    );
    expect(calls, hasLength(1), reason: 'no duplicate row for call_1');
    final details = calls.single.details!;
    expect(details.status, ToolCallStatusView.succeeded);
    expect(details.terminals, hasLength(1));
    expect(
      details.terminals.single,
      TerminalOutputView.available(
        terminalId: terminalId,
        text: 'ready\n',
        truncated: false,
        status: const TerminalStatusView.exited(signal: 'SIGTERM'),
      ),
    );
  });
}
